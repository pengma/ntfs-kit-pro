import Foundation

/// 解析 NTFS 分区首个 512 字节引导扇区（BIOS Parameter Block / BPB）
public struct NTFSBootSector: Sendable, Equatable {
    public static let expectedOEMID = "NTFS    "
    public static let minimumBootSectorSize = 512

    public let oemID: String
    public let bytesPerSector: UInt16
    public let sectorsPerCluster: UInt8
    public let totalSectors: UInt64
    public let mftClusterNumber: UInt64
    public let mftMirrorClusterNumber: UInt64
    public let volumeSerialNumber: UInt64

    public var bytesPerCluster: UInt64 {
        UInt64(bytesPerSector) * UInt64(sectorsPerCluster)
    }

    /// 使用防溢出乘法计算总字节数，避免损坏的引导扇区触发算术溢出崩溃
    public var totalBytes: UInt64 {
        let (product, overflow) = totalSectors.multipliedReportingOverflow(by: UInt64(bytesPerSector))
        return overflow ? UInt64.max : product
    }

    /// 将 64 位 NTFS 卷序列号转换为确定性 UUID，供 FSKit 的 FSContainerIdentifier 使用
    public var deterministicUUID: UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 0x4E; bytes[1] = 0x54; bytes[2] = 0x46; bytes[3] = 0x53
        bytes[4] = 0x00; bytes[5] = 0x01
        bytes[6] = 0x40
        bytes[7] = 0x00
        var serial = volumeSerialNumber.bigEndian
        withUnsafeBytes(of: &serial) { raw in
            for i in 0..<8 {
                bytes[8 + i] = raw[i]
            }
        }
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    public enum ParseError: Error, LocalizedError, Equatable {
        case bufferTooShort(Int)
        case invalidBootSignature
        case invalidOEMID(String)
        case invalidGeometry(bytesPerSector: UInt16, sectorsPerCluster: UInt8)
        case invalidTotalSectors

        public var errorDescription: String? {
            switch self {
            case .bufferTooShort(let count):
                return "引导扇区长度不足：仅读取到 \(count) 字节（需要至少 512 字节）"
            case .invalidBootSignature:
                return "缺少有效的引导扇区签名 (0x55AA)"
            case .invalidOEMID(let id):
                return "OEM ID 不匹配：'\(id)'，非 NTFS 分区"
            case .invalidGeometry(let bps, let spc):
                return "无效的扇区/簇几何参数：bytesPerSector=\(bps), sectorsPerCluster=\(spc)"
            case .invalidTotalSectors:
                return "引导扇区总扇区数为 0，分区结构无效"
            }
        }
    }

    public static func parse(_ data: Data) throws -> NTFSBootSector {
        guard data.count >= minimumBootSectorSize else {
            throw ParseError.bufferTooShort(data.count)
        }

        // 拷贝为 0 起始索引的字节数组，防止 Data Slice（startIndex != 0）引发越界崩溃
        let bytes = Array(data.prefix(minimumBootSectorSize))

        guard bytes[510] == 0x55 && bytes[511] == 0xAA else {
            throw ParseError.invalidBootSignature
        }

        let oemID = String(bytes: bytes[3..<11], encoding: .ascii) ?? ""
        guard oemID == expectedOEMID else {
            throw ParseError.invalidOEMID(oemID)
        }

        let bytesPerSector = readUInt16LE(bytes, offset: 0x0B)
        let sectorsPerCluster = bytes[0x0D]
        guard isPowerOfTwo(UInt64(bytesPerSector)),
              bytesPerSector >= 512,
              bytesPerSector <= 4096,
              sectorsPerCluster > 0,
              isPowerOfTwo(UInt64(sectorsPerCluster)) else {
            throw ParseError.invalidGeometry(
                bytesPerSector: bytesPerSector,
                sectorsPerCluster: sectorsPerCluster
            )
        }

        let totalSectors = readUInt64LE(bytes, offset: 0x28)
        guard totalSectors > 0 else {
            throw ParseError.invalidTotalSectors
        }

        let mftClusterNumber = readUInt64LE(bytes, offset: 0x30)
        let mftMirrorClusterNumber = readUInt64LE(bytes, offset: 0x38)
        let volumeSerialNumber = readUInt64LE(bytes, offset: 0x48)

        return NTFSBootSector(
            oemID: oemID,
            bytesPerSector: bytesPerSector,
            sectorsPerCluster: sectorsPerCluster,
            totalSectors: totalSectors,
            mftClusterNumber: mftClusterNumber,
            mftMirrorClusterNumber: mftMirrorClusterNumber,
            volumeSerialNumber: volumeSerialNumber
        )
    }

    private static func readUInt16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt64LE(_ bytes: [UInt8], offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (UInt64(i) * 8)
        }
        return value
    }

    private static func isPowerOfTwo(_ value: UInt64) -> Bool {
        value > 0 && (value & (value - 1)) == 0
    }
}
