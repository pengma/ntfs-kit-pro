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

    public var totalBytes: UInt64 {
        totalSectors * UInt64(bytesPerSector)
    }

    /// 将 64 位 NTFS 卷序列号转换为确定性 UUID，供 FSKit 的 FSContainerIdentifier 使用
    public var deterministicUUID: UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        // 固定命名空间前缀 "NTFS" + 版本标记
        bytes[0] = 0x4E; bytes[1] = 0x54; bytes[2] = 0x46; bytes[3] = 0x53
        bytes[4] = 0x00; bytes[5] = 0x01
        bytes[6] = 0x40 // UUID v4 variant bit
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
            }
        }
    }

    public static func parse(_ data: Data) throws -> NTFSBootSector {
        guard data.count >= minimumBootSectorSize else {
            throw ParseError.bufferTooShort(data.count)
        }

        // 检查引导扇区末尾 0x55 0xAA 签名
        guard data[510] == 0x55 && data[511] == 0xAA else {
            throw ParseError.invalidBootSignature
        }

        let oemBytes = data.subdata(in: 3..<11)
        let oemID = String(data: oemBytes, encoding: .ascii) ?? ""
        guard oemID == expectedOEMID else {
            throw ParseError.invalidOEMID(oemID)
        }

        let bytesPerSector = readUInt16LE(data, offset: 0x0B)
        let sectorsPerCluster = data[0x0D]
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

        let totalSectors = readUInt64LE(data, offset: 0x28)
        let mftClusterNumber = readUInt64LE(data, offset: 0x30)
        let mftMirrorClusterNumber = readUInt64LE(data, offset: 0x38)
        let volumeSerialNumber = readUInt64LE(data, offset: 0x48)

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

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt64LE(_ data: Data, offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[offset + i]) << (UInt64(i) * 8)
        }
        return value
    }

    private static func isPowerOfTwo(_ value: UInt64) -> Bool {
        value > 0 && (value & (value - 1)) == 0
    }
}
