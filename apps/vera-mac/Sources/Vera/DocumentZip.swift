import Foundation

enum DocumentZip {
    static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buffer in
            for byte in buffer { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func append16(_ value: Int, to data: inout Data) {
        let raw = UInt16(truncatingIfNeeded: value)
        data.append(UInt8(raw & 0xFF))
        data.append(UInt8(raw >> 8))
    }

    private static func append32(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }

    static func make(_ entries: [(name: String, data: Data)]) -> Data? {
        var archive = Data()
        var directory = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            var stored = entry.data
            var method = 0
            if let packed = try? (entry.data as NSData).compressed(using: .zlib) as Data, packed.count < entry.data.count {
                stored = packed
                method = 8
            }
            guard archive.count < Int(UInt32.max), stored.count < Int(UInt32.max), entry.data.count < Int(UInt32.max) else { return nil }
            let offset = UInt32(archive.count)
            append32(0x0403_4B50, to: &archive)
            append16(20, to: &archive)
            append16(0x0800, to: &archive)
            append16(method, to: &archive)
            append16(0, to: &archive)
            append16(0x21, to: &archive)
            append32(crc, to: &archive)
            append32(UInt32(stored.count), to: &archive)
            append32(UInt32(entry.data.count), to: &archive)
            append16(name.count, to: &archive)
            append16(0, to: &archive)
            archive.append(name)
            archive.append(stored)

            append32(0x0201_4B50, to: &directory)
            append16(20, to: &directory)
            append16(20, to: &directory)
            append16(0x0800, to: &directory)
            append16(method, to: &directory)
            append16(0, to: &directory)
            append16(0x21, to: &directory)
            append32(crc, to: &directory)
            append32(UInt32(stored.count), to: &directory)
            append32(UInt32(entry.data.count), to: &directory)
            append16(name.count, to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append16(0, to: &directory)
            append32(0, to: &directory)
            append32(offset, to: &directory)
            directory.append(name)
        }
        guard entries.count < 0xFFFF, archive.count + directory.count < Int(UInt32.max) else { return nil }
        let start = UInt32(archive.count)
        archive.append(directory)
        append32(0x0605_4B50, to: &archive)
        append16(0, to: &archive)
        append16(0, to: &archive)
        append16(entries.count, to: &archive)
        append16(entries.count, to: &archive)
        append32(UInt32(directory.count), to: &archive)
        append32(start, to: &archive)
        append16(0, to: &archive)
        return archive
    }
}
