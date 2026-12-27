import Foundation

/// Writes a zip in pieces, so its files are never in memory together. Entries
/// are stored, not compressed: images are compressed already (ADR 0101).
struct StoredZip {
    /// The bytes given out so far.
    private var offset = 0
    private var central = Data()
    private var count = 0

    /// Without zip64, a zip holds 4 GB and 65,535 entries.
    func fits(_ data: Data) -> Bool {
        offset + central.count + data.count < Int(UInt32.max) - (1 << 20) && count < Int(UInt16.max)
    }

    /// The entry's header, which goes before `data`. `data` must fit.
    mutating func header(path: String, data: Data, modified: Date? = nil) -> Data {
        let name = Data(path.utf8)
        let (time, day) = Self.dosTime(modified)
        // The same fields in both headers: UTF-8 names, stored.
        var fields = Data()
        fields.le(UInt16(20)); fields.le(UInt16(0x0800)); fields.le(UInt16(0)); fields.le(time); fields.le(day)
        fields.le(Self.crc32(data)); fields.le(UInt32(data.count)); fields.le(UInt32(data.count))
        fields.le(UInt16(name.count)); fields.le(UInt16(0))
        var local = Data()
        local.le(UInt32(0x0403_4B50))
        local.append(fields)
        local.append(name)
        central.le(UInt32(0x0201_4B50)); central.le(UInt16(20))
        central.append(fields)
        central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt32(0)); central.le(UInt32(offset))
        central.append(name)
        offset += local.count + data.count
        count += 1
        return local
    }

    /// What ends the zip, after the last entry.
    func end() -> Data {
        var out = central
        out.le(UInt32(0x0605_4B50)); out.le(UInt16(0)); out.le(UInt16(0))
        out.le(UInt16(count)); out.le(UInt16(count))
        out.le(UInt32(central.count)); out.le(UInt32(offset)); out.le(UInt16(0))
        return out
    }

    /// Local time in two-second steps, from 1980 to 2107; 1980 without a date.
    private static func dosTime(_ date: Date?) -> (time: UInt16, day: UInt16) {
        guard let date else { return (0, 0x21) }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = c.year, (1980...2107).contains(year) else { return (0, 0x21) }
        let time = (c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2
        return (UInt16(time), UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1)))
    }

    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                var c = ~UInt32(0)
                for byte in bytes { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
                return ~c
            }
        }
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
