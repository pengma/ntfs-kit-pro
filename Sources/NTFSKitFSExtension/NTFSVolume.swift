import FSKit
import Foundation
import NTFSBootParser
import os

/// FSKit 卷最小原型骨架
///
/// 当前实现了根目录激活、卷容量统计与生命周期回调；
/// 后续在此处接入 `libntfs-3g`（通过 C 桥接）或纯 Swift MFT 解析/写入引擎即可实现完整文件读写。
@available(macOS 15.4, *)
final class NTFSVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.local.ntfskitproto.fskit", category: "NTFSVolume")
    private let blockDevice: FSBlockDeviceResource
    private let bootSector: NTFSBootSector
    private let isReadOnly: Bool
    private let rootItem = FSItem()

    init(
        volumeID: FSVolume.Identifier,
        volumeName: FSFileName,
        blockDevice: FSBlockDeviceResource,
        bootSector: NTFSBootSector,
        isReadOnly: Bool
    ) {
        self.blockDevice = blockDevice
        self.bootSector = bootSector
        self.isReadOnly = isReadOnly
        super.init(volumeID: volumeID, volumeName: volumeName)
    }

    // MARK: - FSVolume.PathConfOperations

    var maximumLinkCount: Int { 1023 }
    var maximumNameLength: Int { 255 }
    var restrictsOwnershipChanges: Bool { false }
    var truncatesLongNames: Bool { false }

    // MARK: - FSVolume.CommonOperations

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let caps = FSVolume.SupportedCapabilities()
        caps.supportsPersistentObjectIDs = true
        caps.supportsSymbolicLinks = true
        caps.supportsHardLinks = true
        caps.supportsZeroRuns = true
        caps.supportsFastStatFS = true
        caps.supports2TBFiles = true
        caps.supports64BitObjectIDs = true
        caps.caseFormat = .insensitiveCasePreserving
        return caps
    }

    var volumeStatistics: FSStatFSResult {
        let stat = FSStatFSResult(fileSystemTypeName: "ntfskitproto")
        stat.blockSize = Int(bootSector.bytesPerCluster)
        stat.ioSize = Int(bootSector.bytesPerCluster)
        stat.totalBlocks = bootSector.totalSectors / UInt64(bootSector.sectorsPerCluster)
        stat.availableBlocks = 0
        stat.freeBlocks = 0
        stat.totalFiles = 0
        stat.freeFiles = 0
        return stat
    }

    func mount(options: FSTaskOptions, replyHandler: @escaping ((any Error)?) -> Void) {
        logger.info("挂载 NTFS 卷: \(self.blockDevice.bsdName, privacy: .public)")
        replyHandler(nil)
    }

    func unmount(replyHandler: @escaping () -> Void) {
        logger.info("卸载 NTFS 卷: \(self.blockDevice.bsdName, privacy: .public)")
        replyHandler()
    }

    func synchronize(flags: FSSyncFlags, replyHandler: @escaping ((any Error)?) -> Void) {
        // TODO: 刷新 MFT / 脏缓存至 blockDevice
        replyHandler(nil)
    }

    func reclaimItem(_ item: FSItem, replyHandler: @escaping ((any Error)?) -> Void) {
        replyHandler(nil)
    }

    // MARK: - FSVolume.Operations

    func activate(options: FSTaskOptions, replyHandler: @escaping (FSItem?, (any Error)?) -> Void) {
        replyHandler(rootItem, nil)
    }

    func deactivate(options: FSDeactivateOptions, replyHandler: @escaping ((any Error)?) -> Void) {
        replyHandler(nil)
    }

    func getAttributes(
        _ desiredAttributes: FSItem.GetAttributesRequest,
        of item: FSItem,
        replyHandler: @escaping (FSItem.Attributes?, (any Error)?) -> Void
    ) {
        let attrs = FSItem.Attributes()
        attrs.fileID = .rootDirectory
        attrs.parentID = .parentOfRoot
        attrs.type = .directory
        attrs.mode = 0o755
        attrs.linkCount = 2
        attrs.size = 0
        attrs.allocSize = 0
        replyHandler(attrs, nil)
    }

    func setAttributes(
        _ newAttributes: FSItem.SetAttributesRequest,
        on item: FSItem,
        replyHandler: @escaping (FSItem.Attributes?, (any Error)?) -> Void
    ) {
        if isReadOnly {
            replyHandler(nil, POSIXError(.EROFS))
            return
        }
        // TODO: 接入 NTFS 属性写入（时间戳、文件大小截断等）
        replyHandler(nil, POSIXError(.ENOTSUP))
    }

    func lookupItem(
        named name: FSFileName,
        inDirectory directory: FSItem,
        replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void
    ) {
        // TODO: 通过 MFT / $INDEX_ROOT / $INDEX_ALLOCATION 查找文件
        replyHandler(nil, nil, POSIXError(.ENOENT))
    }

    func enumerateDirectory(
        _ directory: FSItem,
        startingAt cookie: FSDirectoryCookie,
        verifier: FSDirectoryVerifier,
        attributes: FSItem.GetAttributesRequest?,
        packer: FSDirectoryEntryPacker,
        replyHandler: @escaping (FSDirectoryVerifier, (any Error)?) -> Void
    ) {
        // TODO: 遍历 NTFS 目录项并调用 packer.packEntry(...)
        replyHandler(verifier, nil)
    }

    func createItem(
        named name: FSFileName,
        type: FSItem.ItemType,
        inDirectory directory: FSItem,
        attributes newAttributes: FSItem.SetAttributesRequest,
        replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void
    ) {
        guard !isReadOnly else {
            replyHandler(nil, nil, POSIXError(.EROFS))
            return
        }
        // TODO: 接入 NTFS 新建文件/目录（或桥接 libntfs-3g）
        replyHandler(nil, nil, POSIXError(.ENOTSUP))
    }

    func createSymbolicLink(
        named name: FSFileName,
        inDirectory directory: FSItem,
        attributes newAttributes: FSItem.SetAttributesRequest,
        linkContents contents: FSFileName,
        replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void
    ) {
        replyHandler(nil, nil, POSIXError(isReadOnly ? .EROFS : .ENOTSUP))
    }

    func createLink(
        to item: FSItem,
        named name: FSFileName,
        inDirectory directory: FSItem,
        replyHandler: @escaping (FSFileName?, (any Error)?) -> Void
    ) {
        replyHandler(nil, POSIXError(isReadOnly ? .EROFS : .ENOTSUP))
    }

    func removeItem(
        _ item: FSItem,
        named name: FSFileName,
        fromDirectory directory: FSItem,
        replyHandler: @escaping ((any Error)?) -> Void
    ) {
        replyHandler(POSIXError(isReadOnly ? .EROFS : .ENOTSUP))
    }

    func renameItem(
        _ item: FSItem,
        inDirectory sourceDirectory: FSItem,
        named sourceName: FSFileName,
        to destinationName: FSFileName,
        inDirectory destinationDirectory: FSItem,
        overItem: FSItem?,
        replyHandler: @escaping (FSFileName?, (any Error)?) -> Void
    ) {
        replyHandler(nil, POSIXError(isReadOnly ? .EROFS : .ENOTSUP))
    }

    func readSymbolicLink(
        _ item: FSItem,
        replyHandler: @escaping (FSFileName?, (any Error)?) -> Void
    ) {
        replyHandler(nil, POSIXError(.ENOTSUP))
    }

    // MARK: - FSVolume.ReadWriteOperations

    func read(
        from item: FSItem,
        at offset: off_t,
        length: Int,
        into buffer: FSMutableFileDataBuffer,
        replyHandler: @escaping (Int, (any Error)?) -> Void
    ) {
        // TODO: 按 MFT Data Runs 从 blockDevice 读取簇数据写入 buffer
        replyHandler(0, POSIXError(.ENOTSUP))
    }

    func write(
        contents: Data,
        to item: FSItem,
        at offset: off_t,
        replyHandler: @escaping (Int, (any Error)?) -> Void
    ) {
        guard !isReadOnly else {
            replyHandler(0, POSIXError(.EROFS))
            return
        }
        // TODO: 分配 NTFS 簇、写入 blockDevice 并更新 MFT 属性与 $Bitmap
        replyHandler(0, POSIXError(.ENOTSUP))
    }
}
