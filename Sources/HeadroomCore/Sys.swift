import Darwin
import Foundation
import IOKit

/// Thin wrappers over the Darwin APIs Activity Monitor and `top` use.
/// Everything here is synchronous and cheap enough to call every few seconds.
enum Sys {
    static let host: mach_port_t = mach_host_self()
    static let pageSize = UInt64(getpagesize())
    static let cores = ProcessInfo.processInfo.activeProcessorCount
    static let physicalMemory = ProcessInfo.processInfo.physicalMemory
    static let currentUID = getuid()

    /// `rusage_info` and `mach_absolute_time` count in Mach ticks, which are not nanoseconds on Apple Silicon.
    static let nanosPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    static func sysctl<T>(_ name: String, default value: T) -> T {
        var result = value
        var size = MemoryLayout<T>.size
        let rc = withUnsafeMutablePointer(to: &result) { sysctlbyname(name, $0, &size, nil, 0) }
        return rc == 0 ? result : value
    }

    static func string<T>(fromTuple tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    // MARK: Memory

    static func vmStatistics() -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? stats : nil
    }

    static func swapUsage() -> xsw_usage {
        sysctl("vm.swapusage", default: xsw_usage())
    }

    /// 1 = normal, 2 = warning, 4 = critical.
    static func pressureLevel() -> Int32 {
        sysctl("kern.memorystatus_vm_pressure_level", default: Int32(1))
    }

    /// The "System-wide memory free percentage" that `memory_pressure` prints.
    static func memoryFreePercent() -> Int32 {
        sysctl("kern.memorystatus_level", default: Int32(100))
    }

    // MARK: CPU

    /// Raw tick counters (user, system, idle, nice). They wrap, so diff them with `&-`.
    static func cpuTicks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return [t.0, t.1, t.2, t.3]
    }

    static func loadAverage() -> Double {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) > 0 ? loads[0] : 0
    }

    static func bootTime() -> Date {
        let tv = sysctl("kern.boottime", default: timeval())
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    // MARK: Disk

    /// Cumulative bytes read and written by every block storage driver since boot.
    static func diskBytes() -> (read: UInt64, written: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0
        var written: UInt64 = 0
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            guard let property = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0),
                  let stats = property.takeRetainedValue() as? [String: Any] else { continue }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, written)
    }

    /// Free space as Finder reports it (includes purgeable space) on the data volume.
    static func diskSpace() -> (free: UInt64, total: UInt64) {
        let url = URL(fileURLWithPath: "/System/Volumes/Data")
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return (0, 0) }
        let free = UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0))
        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        return (free, total)
    }

    // MARK: Processes

    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 128)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    struct BSDInfo {
        var ppid: pid_t
        var uid: uid_t
        var name: String
    }

    static func bsdInfo(_ pid: pid_t) -> BSDInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            var name = string(fromTuple: info.pbi_name)
            if name.isEmpty { name = string(fromTuple: info.pbi_comm) }
            return BSDInfo(ppid: pid_t(info.pbi_ppid), uid: info.pbi_uid, name: name)
        }
        // Processes owned by other users only expose the short form.
        var short = proc_bsdshortinfo()
        let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize else { return nil }
        return BSDInfo(ppid: pid_t(short.pbsi_ppid), uid: short.pbsi_uid, name: string(fromTuple: short.pbsi_comm))
    }

    static func path(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func rusage(_ pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let rc = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return rc == 0 ? info : nil
    }

    static func cwd(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = string(fromTuple: info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    /// argv of a process, read the same way `ps -o command` does.
    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard Darwin.sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard Darwin.sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 } // executable path
        while index < size, buffer[index] == 0 { index += 1 } // padding
        var arguments: [String] = []
        while arguments.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t

    /// The process macOS holds responsible for `pid`, e.g. the app that owns a WebKit XPC service.
    /// This is the private call Activity Monitor uses; fall back to the pid itself if it disappears.
    private static let responsibleFn: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    static func responsiblePID(_ pid: pid_t) -> pid_t {
        guard let responsibleFn else { return pid }
        let result = responsibleFn(pid)
        return result > 0 ? result : pid
    }

    /// The TCP ports a process listens on, and the local port of each connection it has open.
    /// A connection on a port the process listens on is one it accepted: a client of its server.
    static func tcpSockets(_ pid: pid_t) -> (listening: Set<Int>, connected: [Int]) {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return ([], []) }
        // Room for a few more, in case it opens some between the two calls.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let filled = descriptors.withUnsafeMutableBufferPointer {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count * stride))
        }
        guard filled > 0 else { return ([], []) }
        var listening: Set<Int> = []
        var connected: [Int] = []
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            // The port is kept in network byte order in the low half of an int.
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if tcp.tcpsi_state == TSI_S_LISTEN {
                listening.insert(port)
            } else if tcp.tcpsi_state == TSI_S_ESTABLISHED {
                connected.append(port)
            }
        }
        return (listening, connected)
    }

    @discardableResult
    static func signal(_ signal: Int32, pids: [pid_t]) -> [pid_t] {
        pids.filter { kill($0, signal) != 0 }
    }
}
