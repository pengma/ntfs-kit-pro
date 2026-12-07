import AppKit
import Combine
import DiskArbitration
import FSKit
import Foundation

public struct NTFSVolumeInfo: Identifiable, Hashable, Sendable {
    public let id: String           // BSD name, e.g. "disk4s2" (or mountPath for detected FUSE-T mounts)
    public let bsdName: String?     // Real BSD identifier when known
    public let volumeName: String
    public let mountPath: URL?
    public let filesystemType: String
    public let isReadOnly: Bool
    public let isMounted: Bool
    public let isFuseTMount: Bool
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let busProtocol: String

    public var usedBytes: Int64 {
        max(0, totalBytes - freeBytes)
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        let ratio = Double(usedBytes) / Double(totalBytes)
        return min(1.0, max(0.0, ratio))
    }

    public var statusLabel: String {
        if !isMounted { return "未挂载" }
        if isFuseTMount { return "可读写（FUSE-T）" }
        return isReadOnly ? "只读（系统默认）" : "可读写"
    }
}

public enum FSKitExtensionState: Equatable, Sendable {
    case checking
    case enabled(bundleID: String)
    case disabled(bundleID: String)
    case notRegistered
    case error(String)
}

/// 封装 DiskArbitration 会话与弱引用上下文，确保生命周期结束时安全注销回调且符合 Swift 6 并发安全
private final class DiskArbitrationWatcher: @unchecked Sendable {
    private let session: DASession
    private let contextPtr: UnsafeMutableRawPointer
    private let queue = DispatchQueue(label: "com.local.ntfskitpro.diskarbitration")

    private final class WeakBox: @unchecked Sendable {
        weak var monitor: DiskMonitor?
        init(_ monitor: DiskMonitor) { self.monitor = monitor }
    }

    init?(monitor: DiskMonitor) {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return nil }
        self.session = session
        let box = WeakBox(monitor)
        let ptr = Unmanaged.passRetained(box).toOpaque()
        self.contextPtr = ptr

        let callback: DADiskAppearedCallback = { _, ctx in
            guard let ctx else { return }
            let box = Unmanaged<WeakBox>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                box.monitor?.scheduleDebouncedScan()
            }
        }
        let changedCallback: DADiskDescriptionChangedCallback = { _, _, ctx in
            guard let ctx else { return }
            let box = Unmanaged<WeakBox>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                box.monitor?.scheduleDebouncedScan()
            }
        }

        DARegisterDiskAppearedCallback(session, nil, callback, ptr)
        DARegisterDiskDisappearedCallback(session, nil, callback, ptr)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, changedCallback, ptr)
        DASessionSetDispatchQueue(session, queue)
    }

    deinit {
        DASessionSetDispatchQueue(session, nil)
        Unmanaged<WeakBox>.fromOpaque(contextPtr).release()
    }
}

@MainActor
public final class DiskMonitor: ObservableObject {
    @Published public private(set) var volumes: [NTFSVolumeInfo] = []
    @Published public private(set) var extensionState: FSKitExtensionState = .checking
    @Published public private(set) var fuseStatus: FuseTEnvironmentStatus = FuseTEnvironmentStatus(
        hasFuseTLib: false,
        ntfs3gPath: nil,
        ntfs3gLinkedToFuseT: false,
        fuseTAppInstalled: false
    )
    @Published public var selectedTransport: FuseTTransport = .smb
    @Published public var isBusy: Bool = false
    @Published public var lastActionMessage: String?

    private var daWatcher: DiskArbitrationWatcher?
    private let extensionBundleSuffix = ".fskit"

    private var scanTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?

    /// 记录本次会话中通过 FUSE-T 挂载的 mountPath -> bsdName 映射
    private var mountedFuseTBSDMap: [String: String] = [:]

    public init() {
        daWatcher = DiskArbitrationWatcher(monitor: self)
        refresh()
    }

    deinit {
        scanTask?.cancel()
        debounceTask?.cancel()
    }

    public func refresh() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let status = FuseTBackend.inspectEnvironment()
            await MainActor.run {
                self?.fuseStatus = status
            }
        }
        scanDisks()
        Task {
            await checkFSKitExtensionStatus()
        }
    }

    /// 合并短时间内连续触发的插拔事件，避免多分区硬盘引发扫描风暴
    fileprivate func scheduleDebouncedScan() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.scanDisks()
        }
    }

    /// 在后台线程综合扫描外接 NTFS 卷，避免 diskutil/mount 阻塞主线程 UI
    public func scanDisks() {
        let knownMap = mountedFuseTBSDMap
        scanTask?.cancel()
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let discovered = Self.performBackgroundScan(knownFuseTBSDMap: knownMap)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.volumes = discovered
            }
        }
    }

    private nonisolated static func performBackgroundScan(
        knownFuseTBSDMap: [String: String]
    ) -> [NTFSVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsReadOnlyKey,
            .volumeLocalizedFormatDescriptionKey,
        ]

        var byID: [String: NTFSVolumeInfo] = [:]
        var seenMountPaths = Set<String>()
        var seenBSDs = Set<String>()

        // 1. 检测 FUSE-T 挂载的读写 NTFS 卷
        let activeFuseMounts = FuseTBackend.detectActiveFuseTMounts()
        for mount in activeFuseMounts {
            let url = URL(fileURLWithPath: mount.mountPoint)
            let values = try? url.resourceValues(forKeys: Set(keys))
            let knownBSD = knownFuseTBSDMap[mount.mountPoint]
            let id = knownBSD ?? mount.mountPoint
            seenMountPaths.insert(mount.mountPoint)
            if let knownBSD { seenBSDs.insert(knownBSD) }

            byID[id] = NTFSVolumeInfo(
                id: id,
                bsdName: knownBSD,
                volumeName: values?.volumeName ?? mount.volumeName,
                mountPath: url,
                filesystemType: mount.backendType,
                isReadOnly: false,
                isMounted: true,
                isFuseTMount: true,
                totalBytes: Int64(values?.volumeTotalCapacity ?? 0),
                freeBytes: Int64(values?.volumeAvailableCapacity ?? 0),
                busProtocol: "FUSE-T 用户态"
            )
        }

        // 2. 检测 macOS 默认挂载（或 FSKit 挂载）的 NTFS 卷
        let session = DASessionCreate(kCFAllocatorDefault)
        if let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) {
            for url in urls {
                guard !seenMountPaths.contains(url.path) else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }

                var bsdName: String?
                var fsKind = values.volumeLocalizedFormatDescription ?? ""
                var bus = "外部存储"

                if let session,
                   let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
                    if let rawBSD = DADiskGetBSDName(disk) {
                        bsdName = String(cString: rawBSD)
                    }
                    if let desc = DADiskCopyDescription(disk) as? [String: Any] {
                        if let kind = desc[kDADiskDescriptionVolumeKindKey as String] as? String {
                            fsKind = kind
                        }
                        if let proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String {
                            bus = proto
                        }
                    }
                }

                let lowered = fsKind.lowercased()
                guard lowered.contains("ntfs") || lowered.contains("ntfskitpro") else { continue }

                let id = bsdName ?? url.path
                seenMountPaths.insert(url.path)
                if let bsdName { seenBSDs.insert(bsdName) }

                byID[id] = NTFSVolumeInfo(
                    id: id,
                    bsdName: bsdName,
                    volumeName: values.volumeName ?? bsdName ?? url.lastPathComponent,
                    mountPath: url,
                    filesystemType: fsKind,
                    isReadOnly: values.volumeIsReadOnly ?? true,
                    isMounted: true,
                    isFuseTMount: false,
                    totalBytes: Int64(values.volumeTotalCapacity ?? 0),
                    freeBytes: Int64(values.volumeAvailableCapacity ?? 0),
                    busProtocol: bus
                )
            }
        }

        // 3. 检测 diskutil 发现但尚未挂载的外接 NTFS 分区
        let diskutilParts = FuseTBackend.discoverNTFSPartitions()
        for part in diskutilParts {
            if seenBSDs.contains(part.bsdName) { continue }
            if let mp = part.mountPoint, seenMountPaths.contains(mp) { continue }

            byID[part.bsdName] = NTFSVolumeInfo(
                id: part.bsdName,
                bsdName: part.bsdName,
                volumeName: part.volumeName,
                mountPath: part.mountPoint.map { URL(fileURLWithPath: $0) },
                filesystemType: "NTFS",
                isReadOnly: true,
                isMounted: part.mountPoint != nil,
                isFuseTMount: false,
                totalBytes: part.sizeBytes,
                freeBytes: 0,
                busProtocol: "外部存储"
            )
        }

        return Array(byID.values).sorted {
            $0.volumeName.localizedStandardCompare($1.volumeName) == .orderedAscending
        }
    }

    public func checkFSKitExtensionStatus() async {
        if #available(macOS 15.4, *) {
            do {
                let installed = try await FSClient.shared.installedExtensions
                if let match = installed.first(where: { $0.bundleIdentifier.hasSuffix(extensionBundleSuffix) }) {
                    extensionState = match.isEnabled
                        ? .enabled(bundleID: match.bundleIdentifier)
                        : .disabled(bundleID: match.bundleIdentifier)
                } else {
                    extensionState = .notRegistered
                }
            } catch {
                extensionState = .error(error.localizedDescription)
            }
        } else {
            extensionState = .error("需要 macOS 15.4 或更高版本")
        }
    }

    /// 通过 FUSE-T + ntfs-3g 将目标 NTFS 卷挂载为可读写模式
    public func mountReadWrite(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let bsdName = volume.bsdName else {
            lastActionMessage = "未能获取「\(volume.volumeName)」的块设备名称（/dev/disk*），请刷新后重试。"
            return
        }

        isBusy = true
        lastActionMessage = "正在通过 FUSE-T (\(selectedTransport.rawValue)) 挂载「\(volume.volumeName)」为可读写…"
        let transport = selectedTransport
        let volName = volume.volumeName

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let mountedURL = try FuseTBackend.mountReadWrite(
                    bsdName: bsdName,
                    volumeName: volName,
                    transport: transport
                )
                await MainActor.run {
                    self?.mountedFuseTBSDMap[mountedURL.path] = bsdName
                    self?.isBusy = false
                    self?.lastActionMessage = "「\(volName)」已挂载为可读写：\(mountedURL.path)"
                    self?.scanDisks()
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = "读写挂载失败：\(error.localizedDescription)"
                    self?.scanDisks()
                }
            }
        }
    }

    public func openInFinder(_ volume: NTFSVolumeInfo) {
        guard let url = volume.mountPath else { return }
        NSWorkspace.shared.open(url)
    }

    public func eject(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let url = volume.mountPath else { return }

        if volume.isFuseTMount {
            isBusy = true
            let path = url.path
            let volName = volume.volumeName
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try FuseTBackend.unmountFuseT(mountPoint: path)
                    await MainActor.run {
                        self?.mountedFuseTBSDMap.removeValue(forKey: path)
                        self?.isBusy = false
                        self?.lastActionMessage = "已安全卸载 FUSE-T 卷：\(volName)"
                        self?.scanDisks()
                    }
                } catch {
                    await MainActor.run {
                        self?.isBusy = false
                        self?.lastActionMessage = "卸载失败：\(error.localizedDescription)"
                        self?.scanDisks()
                    }
                }
            }
            return
        }

        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            lastActionMessage = "已安全推出 \(volume.volumeName)"
            scanDisks()
        } catch {
            lastActionMessage = "推出失败：\(error.localizedDescription)"
        }
    }

    public func openFileSystemExtensionsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func copyInstallCommand() {
        let scriptPath = Bundle.main.url(forResource: "setup-fuset-ntfs3g", withExtension: "sh")?.path
            ?? "/Applications/NTFS Kit Pro.app/Contents/Resources/setup-fuset-ntfs3g.sh"
        let cmd = "bash \"\(scriptPath)\""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        lastActionMessage = "已复制安装命令到剪贴板，粘贴到终端回车执行即可。"
    }

    /// 异步将 Mac 本地文件写入到目标 NTFS 卷，防止大文件拷贝阻塞主线程或误删源文件
    public func copyFileFromMacToVolume(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let mountURL = volume.mountPath else { return }
        guard !volume.isReadOnly else {
            lastActionMessage = "「\(volume.volumeName)」当前为只读，请先点击「挂载为可读写」。"
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择要写入到「\(volume.volumeName)」的文件或文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let srcURL = panel.url else { return }
        let dstURL = mountURL.appendingPathComponent(srcURL.lastPathComponent)
        guard srcURL.standardizedFileURL != dstURL.standardizedFileURL else {
            lastActionMessage = "源路径与目标路径相同，已跳过操作。"
            return
        }

        performAsyncCopy(from: srcURL, to: dstURL, actionLabel: "写入 NTFS 硬盘「\(volume.volumeName)」")
    }

    /// 异步从 NTFS 卷选择文件复制到 Mac 指定目录
    public func copyFileFromVolumeToMac(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let mountURL = volume.mountPath else { return }

        let openPanel = NSOpenPanel()
        openPanel.title = "选择要从「\(volume.volumeName)」复制到 Mac 的文件"
        openPanel.directoryURL = mountURL
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false

        guard openPanel.runModal() == .OK, let srcURL = openPanel.url else { return }

        let savePanel = NSOpenPanel()
        savePanel.title = "选择 Mac 上的保存目录"
        savePanel.canChooseFiles = false
        savePanel.canChooseDirectories = true
        savePanel.allowsMultipleSelection = false

        guard savePanel.runModal() == .OK, let destDir = savePanel.url else { return }
        let dstURL = destDir.appendingPathComponent(srcURL.lastPathComponent)
        guard srcURL.standardizedFileURL != dstURL.standardizedFileURL else {
            lastActionMessage = "源路径与目标路径相同，已跳过操作。"
            return
        }

        performAsyncCopy(from: srcURL, to: dstURL, actionLabel: "复制到 Mac")
    }

    private func performAsyncCopy(from srcURL: URL, to dstURL: URL, actionLabel: String) {
        isBusy = true
        let name = srcURL.lastPathComponent
        lastActionMessage = "正在\(actionLabel)：\(name)…"

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let fm = FileManager.default
                let finalDst = Self.nonConflictingDestination(for: dstURL, using: fm)
                try fm.copyItem(at: srcURL, to: finalDst)
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = "已\(actionLabel)：\(finalDst.path)"
                    self?.scanDisks()
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = "\(actionLabel)失败：\(error.localizedDescription)"
                    self?.scanDisks()
                }
            }
        }
    }

    /// 若目标路径已存在同名文件，自动生成不冲突的新文件名，避免无提示覆盖或删除用户已有数据
    private nonisolated static func nonConflictingDestination(for url: URL, using fm: FileManager) -> URL {
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        for idx in 2...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let fallbackName = ext.isEmpty ? "\(stem)_\(stamp)" : "\(stem)_\(stamp).\(ext)"
        return dir.appendingPathComponent(fallbackName)
    }
}
