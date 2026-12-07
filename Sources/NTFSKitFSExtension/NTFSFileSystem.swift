import FSKit
import Foundation
import NTFSBootParser
import os

@available(macOS 15.4, *)
final class NTFSFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.local.ntfskitproto.fskit", category: "NTFSFileSystem")

    func probeResource(
        resource: FSResource,
        replyHandler: @escaping (FSProbeResult?, (any Error)?) -> Void
    ) {
        guard let blockDevice = resource as? FSBlockDeviceResource else {
            replyHandler(.notRecognized, nil)
            return
        }

        let readSize = max(Int(blockDevice.physicalBlockSize), NTFSBootSector.minimumBootSectorSize)
        var rawBytes = Data(count: readSize)

        do {
            let actuallyRead = try rawBytes.withUnsafeMutableBytes { ptr in
                try blockDevice.read(into: ptr, startingAt: 0, length: readSize)
            }
            guard actuallyRead >= NTFSBootSector.minimumBootSectorSize else {
                replyHandler(.notRecognized, nil)
                return
            }

            let bootSector = try NTFSBootSector.parse(rawBytes)
            let containerID = FSContainerIdentifier(uuid: bootSector.deterministicUUID)
            let volumeName = "NTFS_\(blockDevice.bsdName)"
            logger.info("识别到 NTFS 分区: \(blockDevice.bsdName, privacy: .public), cluster=\(bootSector.bytesPerCluster)")
            replyHandler(.recognized(name: volumeName, containerID: containerID), nil)
        } catch {
            logger.debug("非 NTFS 分区 (\(blockDevice.bsdName, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            replyHandler(.notRecognized, nil)
        }
    }

    func loadResource(
        resource: FSResource,
        options: FSTaskOptions,
        replyHandler: @escaping (FSVolume?, (any Error)?) -> Void
    ) {
        guard let blockDevice = resource as? FSBlockDeviceResource else {
            replyHandler(nil, POSIXError(.EINVAL))
            return
        }

        let readSize = max(Int(blockDevice.physicalBlockSize), NTFSBootSector.minimumBootSectorSize)
        var rawBytes = Data(count: readSize)

        do {
            _ = try rawBytes.withUnsafeMutableBytes { ptr in
                try blockDevice.read(into: ptr, startingAt: 0, length: readSize)
            }
            let bootSector = try NTFSBootSector.parse(rawBytes)
            let volumeID = FSVolume.Identifier(uuid: bootSector.deterministicUUID)
            let volumeName = FSFileName(string: "NTFS_\(blockDevice.bsdName)")
            let isReadOnly = options.taskOptions.contains("--rdonly") || !blockDevice.isWritable

            let volume = NTFSVolume(
                volumeID: volumeID,
                volumeName: volumeName,
                blockDevice: blockDevice,
                bootSector: bootSector,
                isReadOnly: isReadOnly
            )
            containerStatus = .ready
            logger.info("已加载 NTFS 卷: \(blockDevice.bsdName, privacy: .public), readOnly=\(isReadOnly)")
            replyHandler(volume, nil)
        } catch {
            containerStatus = .blocked(status: error)
            replyHandler(nil, error)
        }
    }

    func unloadResource(
        resource: FSResource,
        options: FSTaskOptions,
        replyHandler: @escaping ((any Error)?) -> Void
    ) {
        containerStatus = .notReady(status: POSIXError(.ENXIO))
        replyHandler(nil)
    }

    func didFinishLoading() {
        logger.info("NTFSKitFS 扩展已加载")
    }
}
