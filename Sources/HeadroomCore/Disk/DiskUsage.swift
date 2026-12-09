import Darwin
import Foundation

/// Measures how much space a folder takes and how much deleting it would really give back.
///
/// `du` overstates the second number on APFS: pnpm's `node_modules` and `cp -c` copies are clones that
/// share blocks with files elsewhere, and hard links keep data alive under another name. This counts a
/// file's private (unshared) blocks, and a hard-linked file only when every one of its links is inside.
/// Clones of each other inside the same folder count as shared, so the result errs low, never high.
/// pnpm's `node_modules/.pnpm` is skipped outright: it is ~150k clones or hard links of pnpm's store, so
/// reading it costs seconds per checkout to learn that deleting it frees almost nothing.
public enum DiskUsage {
    public struct Size: Sendable, Equatable, Codable {
        /// Blocks the folder's files occupy, each hard-linked file once.
        public var allocated: UInt64 = 0
        /// What deleting the folder frees.
        public var reclaimable: UInt64 = 0
        public var files = 0

        public init(allocated: UInt64 = 0, reclaimable: UInt64 = 0, files: Int = 0) {
            self.allocated = allocated
            self.reclaimable = reclaimable
            self.files = files
        }

        public static func + (lhs: Size, rhs: Size) -> Size {
            Size(allocated: lhs.allocated + rhs.allocated, reclaimable: lhs.reclaimable + rhs.reclaimable,
                 files: lhs.files + rhs.files)
        }
    }

    // From <sys/attr.h>; spelled out because Swift imports some of these macros with mismatched types.
    private static let returnedAttributes: attrgroup_t = 0x8000_0000
    private static let commonName: attrgroup_t = 0x0000_0001
    private static let commonObjectType: attrgroup_t = 0x0000_0008
    private static let commonFileID: attrgroup_t = 0x0200_0000
    private static let fileLinkCount: attrgroup_t = 0x0000_0001
    private static let fileAllocatedSize: attrgroup_t = 0x0000_0004
    private static let extendedPrivateSize: attrgroup_t = 0x0000_0008
    private static let extendedFlags: attrgroup_t = 0x0000_0200
    private static let mayShareBlocks: UInt64 = 0x0000_0001 // EF_MAY_SHARE_BLOCKS, <sys/stat.h>
    private static let sharesAllBlocks: UInt64 = 0x0000_0040 // EF_SHARES_ALL_BLOCKS
    private static let optionExtendedCommon: UInt64 = 0x0000_0020
    private static let directoryType: UInt32 = 2 // VDIR

    /// Walks `path` with `getattrlistbulk`, which returns a whole directory's sizes per system call.
    /// Symlinks are not followed. Unreadable folders are skipped, and so are the absolute paths in `skipping`.
    public static func measure(_ path: String, skipping: Set<String> = []) -> Size {
        var size = Size()
        // Hard-linked files: links seen so far, total links, private bytes.
        var linked: [UInt64: (seen: UInt32, links: UInt32, bytes: UInt64)] = [:]
        var pending = [path]
        let capacity = 256 * 1_024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = returnedAttributes | commonName | commonObjectType | commonFileID
        request.fileattr = fileLinkCount | fileAllocatedSize
        // Asking APFS for every file's private size is slow (it walks the extents), so ask only whether a
        // file may share blocks, and get the private size just for those that partly do.
        request.forkattr = extendedFlags

        while let directory = pending.popLast() {
            let descriptor = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            while true {
                let count = getattrlistbulk(descriptor, &request, buffer, capacity, optionExtendedCommon)
                guard count > 0 else { break }
                var entry = buffer
                for _ in 0..<count {
                    let length = Int(entry.loadUnaligned(as: UInt32.self))
                    var field = entry + 4
                    let returned = field.loadUnaligned(as: attribute_set_t.self)
                    field += MemoryLayout<attribute_set_t>.size

                    // Only folder names are needed, so files skip building a String.
                    var name: UnsafeRawPointer?
                    if returned.commonattr & commonName != 0 {
                        name = UnsafeRawPointer(field + Int(field.loadUnaligned(as: Int32.self)))
                        field += MemoryLayout<attrreference_t>.size
                    }
                    var type: UInt32 = 0
                    if returned.commonattr & commonObjectType != 0 {
                        type = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    var fileID: UInt64 = 0
                    if returned.commonattr & commonFileID != 0 {
                        fileID = field.loadUnaligned(as: UInt64.self)
                        field += 8
                    }
                    var links: UInt32 = 1
                    if returned.fileattr & fileLinkCount != 0 {
                        links = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    var allocated: UInt64 = 0
                    if returned.fileattr & fileAllocatedSize != 0 {
                        allocated = UInt64(max(0, field.loadUnaligned(as: Int64.self)))
                        field += 8
                    }
                    var flags: UInt64 = 0
                    if returned.forkattr & extendedFlags != 0 {
                        flags = field.loadUnaligned(as: UInt64.self)
                    }
                    entry += length

                    if type == directoryType {
                        if let name {
                            let folder = String(cString: name.assumingMemoryBound(to: CChar.self))
                            let child = directory + "/" + folder
                            let isPnpmStoreLinks = folder == ".pnpm" && directory.hasSuffix("/node_modules")
                            if !skipping.contains(child), !isPnpmStoreLinks { pending.append(child) }
                        }
                        continue
                    }
                    size.files += 1
                    var unshared = allocated
                    if flags & sharesAllBlocks != 0 {
                        unshared = 0
                    } else if flags & mayShareBlocks != 0, let name {
                        unshared = min(allocated, privateSize(descriptor, name) ?? 0)
                    }
                    if links > 1 {
                        var record = linked[fileID] ?? (0, links, unshared)
                        if record.seen == 0 { size.allocated += allocated }
                        record.seen += 1
                        linked[fileID] = record
                    } else {
                        size.allocated += allocated
                        size.reclaimable += unshared
                    }
                }
            }
        }
        for record in linked.values where record.seen >= record.links {
            size.reclaimable += record.bytes
        }
        return size
    }

    /// One file's unshared bytes, read relative to its open folder.
    private static func privateSize(_ directory: Int32, _ name: UnsafeRawPointer) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = extendedPrivateSize
        var reply = (length: UInt32(0), size: Int64(0))
        let status = withUnsafeMutableBytes(of: &reply) { buffer in
            getattrlistat(directory, name.assumingMemoryBound(to: CChar.self), &request, buffer.baseAddress,
                          buffer.count, UInt(FSOPT_NOFOLLOW) | UInt(optionExtendedCommon))
        }
        // The reply is a 4-byte length followed by the off_t, packed without padding.
        guard status == 0 else { return nil }
        return withUnsafeBytes(of: &reply) { UInt64(max(0, $0.loadUnaligned(fromByteOffset: 4, as: Int64.self))) }
    }

    /// Lowers this thread's disk priority so a scan doesn't make an already slow Mac slower.
    /// Returns the previous policy for `restoreIOPolicy`.
    static func throttleIO() -> Int32 {
        let previous = getiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_UTILITY)
        return previous
    }

    static func restoreIOPolicy(_ previous: Int32) {
        if previous >= 0 { setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, previous) }
    }
}
