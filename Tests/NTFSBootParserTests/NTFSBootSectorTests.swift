import Foundation
import NTFSBootParser

private func writeUInt64LE(_ data: inout Data, offset: Int, value: UInt64) {
    for i in 0..<8 {
        data[offset + i] = UInt8((value >> (UInt64(i) * 8)) & 0xFF)
    }
}

private func makeValidBootSector(
    bytesPerSector: UInt16 = 512,
    sectorsPerCluster: UInt8 = 8,
    totalSectors: UInt64 = 2_097_152,
    mftCluster: UInt64 = 786_432,
    mftMirrorCluster: UInt64 = 2,
    serial: UInt64 = 0x1122_3344_5566_7788
) -> Data {
    var data = Data(repeating: 0, count: 512)
    data[0] = 0xEB; data[1] = 0x52; data[2] = 0x90
    let oem = Array("NTFS    ".utf8)
    for i in 0..<8 { data[3 + i] = oem[i] }
    data[0x0B] = UInt8(bytesPerSector & 0xFF)
    data[0x0C] = UInt8((bytesPerSector >> 8) & 0xFF)
    data[0x0D] = sectorsPerCluster
    writeUInt64LE(&data, offset: 0x28, value: totalSectors)
    writeUInt64LE(&data, offset: 0x30, value: mftCluster)
    writeUInt64LE(&data, offset: 0x38, value: mftMirrorCluster)
    writeUInt64LE(&data, offset: 0x48, value: serial)
    data[510] = 0x55; data[511] = 0xAA
    return data
}

@main
struct NTFSBootSelfTest {
    static func main() throws {
        // 1. 合法 NTFS BPB
        let sector = try NTFSBootSector.parse(makeValidBootSector())
        precondition(sector.oemID == "NTFS    ")
        precondition(sector.bytesPerSector == 512)
        precondition(sector.sectorsPerCluster == 8)
        precondition(sector.bytesPerCluster == 4096)
        precondition(sector.totalBytes == 1_073_741_824)
        precondition(sector.mftClusterNumber == 786_432)
        precondition(sector.volumeSerialNumber == 0x1122_3344_5566_7788)

        // 2. 拒绝非 NTFS 分区
        var exfat = makeValidBootSector()
        for (i, b) in Array("EXFAT   ".utf8).enumerated() { exfat[3 + i] = b }
        do {
            _ = try NTFSBootSector.parse(exfat)
            fatalError("应当拒绝 EXFAT 分区")
        } catch NTFSBootSector.ParseError.invalidOEMID("EXFAT   ") {
            // expected
        }

        // 3. 拒绝缺少 0x55AA 签名
        var badSig = makeValidBootSector()
        badSig[510] = 0x00
        do {
            _ = try NTFSBootSector.parse(badSig)
            fatalError("应当拒绝无效引导签名")
        } catch NTFSBootSector.ParseError.invalidBootSignature {
            // expected
        }

        // 4. Data 切片（非 0 起始索引）不应越界崩溃
        let padded = Data(repeating: 0xAA, count: 16) + makeValidBootSector()
        let slice = padded[16..<(16 + 512)]
        let slicedSector = try NTFSBootSector.parse(slice)
        precondition(slicedSector.oemID == "NTFS    ")

        // 5. 极大 totalSectors 不应触发算术溢出崩溃
        let hugeSector = try NTFSBootSector.parse(makeValidBootSector(totalSectors: UInt64.max))
        precondition(hugeSector.totalBytes == UInt64.max)

        print("ALL 5 NTFSBootSector self-tests PASSED.")
    }
}
