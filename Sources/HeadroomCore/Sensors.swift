import Foundation
import IOKit

/// What the Mac's own sensors say: watts drawn, how warm the chip is and how hard the fans work. They are read
/// from the system management controller, which answers any process and needs no password.
final class Sensors {
    struct Reading: Equatable {
        /// Watts the whole Mac draws: chip, memory, screen and the rest, but not what goes into the battery.
        var watts: Double?
        /// The hottest sensor on the chip, in °C.
        var temperature: Double?
        /// The fastest fan, as a share of its own top speed. Nil on a Mac without fans.
        var fan: Double?
    }

    private struct Key {
        var code: UInt32
        var size: UInt32
        var type: UInt32
    }

    /// Reading every temperature costs some 25 ms, so it is done this often and the last answer kept between.
    static let temperatureInterval: TimeInterval = 12
    /// Sensors on the processor and graphics cores; the rest are on the battery, the case and the like.
    static let chipPrefixes = ["TC", "Te", "Tg", "Tp"]
    /// Some sensors are asleep or not fitted and say 0, or something no working chip reaches.
    static let believable = 10.0...125.0

    private let connection: io_connect_t
    private let power: Key?
    private let fans: [(now: Key, top: Double)]
    private let temperatures: [Key]
    private var lastTemperature: (at: Date, value: Double?)?

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
        power = Self.key("PSTR", connection)
        let count = Self.key("FNum", connection).flatMap { Self.value($0, connection) } ?? 0
        fans = (0..<min(Int(count), 9)).compactMap { index in
            guard let now = Self.key("F\(index)Ac", connection),
                  let top = Self.key("F\(index)Mx", connection).flatMap({ Self.value($0, connection) }), top > 0 else { return nil }
            return (now, top)
        }
        temperatures = Self.chipPrefixes.flatMap { Self.keys(prefix: $0, connection) }.filter { key in
            Self.value(key, connection).map(Self.believable.contains) ?? false
        }
    }

    deinit { IOServiceClose(connection) }

    func read(at now: Date = Date()) -> Reading {
        if lastTemperature.map({ now.timeIntervalSince($0.at) >= Self.temperatureInterval || now < $0.at }) ?? true {
            lastTemperature = (now, temperatures.compactMap { Self.value($0, connection) }.filter(Self.believable.contains).max())
        }
        return Reading(watts: power.flatMap { Self.value($0, connection) }.flatMap { $0 > 0 ? $0 : nil },
                       temperature: lastTemperature?.value,
                       fan: fans.compactMap { fan in Self.value(fan.now, connection).map { min(max($0 / fan.top, 0), 1) } }.max())
    }

    // MARK: The controller's own protocol

    /// Every call passes the same 80 bytes both ways. The fields used, by offset: key 0, value size 28,
    /// value type 32, result 40, command 42, index 44, value 48.
    private enum Command: UInt8 { case value = 5, keyAt = 8, info = 9 }
    private static let length = 80

    private static func call(_ command: Command, key: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0,
                             _ connection: io_connect_t) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: length)
        input.withUnsafeMutableBytes {
            $0.storeBytes(of: key, toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
            $0.storeBytes(of: command.rawValue, toByteOffset: 42, as: UInt8.self)
            $0.storeBytes(of: index, toByteOffset: 44, as: UInt32.self)
        }
        var output = [UInt8](repeating: 0, count: length)
        var size = length
        guard IOConnectCallStructMethod(connection, 2, input, length, &output, &size) == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    static func code(_ name: String) -> UInt32 { name.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

    private static func info(_ code: UInt32, _ connection: io_connect_t) -> Key? {
        guard let output = call(.info, key: code, connection) else { return nil }
        return output.withUnsafeBytes {
            Key(code: code, size: $0.load(fromByteOffset: 28, as: UInt32.self), type: $0.load(fromByteOffset: 32, as: UInt32.self))
        }
    }

    private static func key(_ name: String, _ connection: io_connect_t) -> Key? { info(code(name), connection) }

    private static func value(_ key: Key, _ connection: io_connect_t) -> Double? {
        guard let output = call(.value, key: key.code, size: key.size, connection) else { return nil }
        return decode(Array(output[48...]), type: key.type)
    }

    /// The two kinds of value the keys above come in.
    static func decode(_ bytes: [UInt8], type: UInt32) -> Double? {
        switch type {
        case code("flt "):
            guard bytes.count >= 4 else { return nil }
            let value = bytes.withUnsafeBytes { Float($0.loadUnaligned(as: Float32.self)) }
            return value.isFinite ? Double(value) : nil
        case code("ui8 "):
            return bytes.first.map(Double.init)
        default:
            return nil
        }
    }

    /// The controller lists its few thousand keys in order, so the ones with a prefix are found by halving
    /// rather than by asking for them all, which takes most of a second.
    private static func keys(prefix: String, _ connection: io_connect_t) -> [Key] {
        guard let output = call(.value, key: code("#KEY"), size: 4, connection) else { return [] }
        let count = output[48..<52].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        func name(_ index: UInt32) -> UInt32? {
            call(.keyAt, index: index, connection).map { $0.withUnsafeBytes { $0.load(as: UInt32.self) } }
        }
        return codes(prefix: prefix, count: count, at: name).compactMap { info($0, connection) }.filter { $0.type == code("flt ") }
    }

    static func codes(prefix: String, count: UInt32, at name: (UInt32) -> UInt32?) -> [UInt32] {
        let shift = UInt32(32 - 8 * prefix.utf8.count)
        let first = code(prefix) << shift
        var low: UInt32 = 0, high = count
        while low < high {
            let middle = low + (high - low) / 2
            guard let code = name(middle) else { return [] }
            if code < first { low = middle + 1 } else { high = middle }
        }
        var codes: [UInt32] = []
        while low < count, let code = name(low), code >> shift == first >> shift {
            codes.append(code)
            low += 1
        }
        return codes
    }
}
