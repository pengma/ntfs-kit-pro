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
    public let isStale: Bool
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
        if isStale { return AppL10n.t(zh: "已断开（未安全卸载）", en: "Disconnected (Unsafe Eject)") }
        if !isMounted { return AppL10n.t(zh: "未挂载", en: "Unmounted") }
        if isFuseTMount { return AppL10n.t(zh: "可读写（FUSE-T）", en: "Read/Write (FUSE-T)") }
        return isReadOnly
            ? AppL10n.t(zh: "只读（系统默认）", en: "Read-Only (macOS)")
            : AppL10n.t(zh: "可读写", en: "Read/Write")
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

    private static let transportStorageKey = "NTFSKitPro.DefaultTransport.v2"

    @Published public var selectedTransport: FuseTTransport = {
        if let raw = UserDefaults.standard.string(forKey: "NTFSKitPro.DefaultTransport.v2"),
           let saved = FuseTTransport(rawValue: raw) {
            return saved
        }
        return .nfs
    }() {
        didSet {
            guard oldValue != selectedTransport else { return }
            UserDefaults.standard.set(selectedTransport.rawValue, forKey: Self.transportStorageKey)
        }
    }

    @Published public var appLanguage: AppLanguage = AppL10n.currentLanguage {
        didSet {
            guard oldValue != appLanguage else { return }
            AppL10n.currentLanguage = appLanguage
            lastActionMessage = nil
            lastReportedScanError = nil
            refresh(userInitiated: false)
        }
    }
    @Published public var isBusy: Bool = false
    @Published public var isSettingsPresented: Bool = false
    @Published public var lastActionMessage: String?
    @Published public var activeErrorAlert: AppErrorAlert?

    private var daWatcher: DiskArbitrationWatcher?
    private let extensionBundleSuffix = ".fskit"

    private var scanTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var lastReportedScanError: String?
    private var reportedStaleMounts = Set<String>()

    /// 记录本次会话中通过 FUSE-T 挂载的 mountPath -> bsdName 映射
    private var mountedFuseTBSDMap: [String: String] = [:]

    public init() {
        daWatcher = DiskArbitrationWatcher(monitor: self)
        refresh(userInitiated: false)
    }

    deinit {
        scanTask?.cancel()
        debounceTask?.cancel()
    }

    /// 统一错误弹窗入口：主窗口可见时使用 SwiftUI Alert，仅菜单栏模式下自动弹出原生 NSAlert，确保用户绝不遗漏任何错误
    public func presentError(
        title: String,
        message: String,
        suggestion: String? = nil,
        staleMountPointToCleanup: String? = nil
    ) {
        let resolvedSuggestion = suggestion ?? FuseTBackend.recoverySuggestion(for: message)
        let lower = message.lowercased()
        let needsFDA = staleMountPointToCleanup == nil && (
            lower.contains("operation not permitted")
                || lower.contains("permission denied")
                || lower.contains("full disk access")
                || lower.contains("完全磁盘访问")
        )
        lastActionMessage = "\(title)：\(message)"

        let hasVisibleWindow = NSApp.windows.contains { win in
            win.isVisible && win.canBecomeKey && !(win is NSPanel)
        }
        if hasVisibleWindow {
            activeErrorAlert = AppErrorAlert(
                title: title,
                message: message,
                suggestion: resolvedSuggestion,
                offerFullDiskAccessSettings: needsFDA,
                staleMountPointToCleanup: staleMountPointToCleanup
            )
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            if let resolvedSuggestion, !resolvedSuggestion.isEmpty {
                alert.informativeText = "\(message)\n\n\(resolvedSuggestion)"
            } else {
                alert.informativeText = message
            }
            if let stalePath = staleMountPointToCleanup {
                alert.addButton(withTitle: AppL10n.t(zh: "立即清理残留挂载", en: "Clean Up Now"))
                alert.addButton(withTitle: AppL10n.t(zh: "稍后", en: "Later"))
                if alert.runModal() == .alertFirstButtonReturn {
                    cleanupStaleMount(mountPoint: stalePath)
                }
            } else if needsFDA {
                alert.addButton(withTitle: AppL10n.t(zh: "打开完全磁盘访问权限", en: "Open Full Disk Access"))
                alert.addButton(withTitle: AppL10n.t(zh: "取消", en: "Cancel"))
                if alert.runModal() == .alertFirstButtonReturn {
                    openFullDiskAccessSettings()
                }
            } else {
                alert.addButton(withTitle: AppL10n.t(zh: "确定", en: "OK"))
                alert.runModal()
            }
        }
    }

    public func refresh(userInitiated: Bool = true) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let status = FuseTBackend.inspectEnvironment()
            await MainActor.run {
                self?.fuseStatus = status
            }
        }
        scanDisks(userInitiated: userInitiated)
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
            self?.scanDisks(userInitiated: false)
        }
    }

    /// 在后台线程综合扫描外接 NTFS 卷，检测热拔僵尸挂载与磁盘读取错误并弹窗提示
    public func scanDisks(userInitiated: Bool = false) {
        let knownMap = mountedFuseTBSDMap
        scanTask?.cancel()
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = Self.performBackgroundScan(knownFuseTBSDMap: knownMap)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.volumes = outcome.volumes

                let currentStalePaths = Set(outcome.volumes.filter(\.isStale).compactMap { $0.mountPath?.path })
                self.reportedStaleMounts.formIntersection(currentStalePaths)

                if let newlyStale = outcome.volumes.first(where: {
                    $0.isStale && ($0.mountPath.map { !self.reportedStaleMounts.contains($0.path) } ?? false)
                }), let stalePath = newlyStale.mountPath?.path {
                    self.reportedStaleMounts.insert(stalePath)
                    self.presentError(
                        title: AppL10n.t(zh: "检测到硬盘未安全卸载", en: "Drive Unplugged Without Safe Unmount"),
                        message: AppL10n.t(
                            zh: "「\(newlyStale.volumeName)」(\(stalePath)) 似乎在未点击「安全卸载」的情况下被直接拔出，系统仍残留失效的挂载点。",
                            en: "\"\(newlyStale.volumeName)\" (\(stalePath)) appears to have been unplugged without clicking Safe Unmount, leaving a stale mount point."
                        ),
                        suggestion: AppL10n.t(
                            zh: "建议立即清理残留挂载点。下次拔盘前请先点击「安全卸载」；若后续在 Windows 上提示检查磁盘，请允许执行 chkdsk 修复。",
                            en: "Clean up the stale mount point now. Always click Safe Unmount before unplugging; if Windows prompts to scan the drive later, allow chkdsk to repair it."
                        ),
                        staleMountPointToCleanup: stalePath
                    )
                } else if let firstError = outcome.errors.first {
                    let combined = outcome.errors.joined(separator: "\n")
                    if userInitiated || self.lastReportedScanError != combined {
                        self.lastReportedScanError = combined
                        self.presentError(
                            title: AppL10n.t(zh: "读取硬盘时发生错误", en: "Drive Read Error"),
                            message: firstError
                        )
                    }
                } else {
                    self.lastReportedScanError = nil
                }
            }
        }
    }

    private struct ScanOutcome: Sendable {
        let volumes: [NTFSVolumeInfo]
        let errors: [String]
    }

    private nonisolated static func performBackgroundScan(
        knownFuseTBSDMap: [String: String]
    ) -> ScanOutcome {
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
        var errors: [String] = []
        let fm = FileManager.default

        // 1. 检测 FUSE-T 挂载的读写 NTFS 卷（结合 ps 真实进程表反查对应 /dev/disk*，并检测热拔僵尸挂载）
        let liveNtfs3gMap = FuseTBackend.activeNtfs3gMountMap()
        var mergedBSDMap = knownFuseTBSDMap
        for (mp, bsd) in liveNtfs3gMap {
            mergedBSDMap[mp] = bsd
        }
        var activeFuseSignatures: [(name: String, totalBytes: Int64)] = []

        do {
            let activeFuseMounts = try FuseTBackend.detectActiveFuseTMounts()
            for mount in activeFuseMounts {
                let url = URL(fileURLWithPath: mount.mountPoint)
                let knownBSD = mergedBSDMap[mount.mountPoint]
                let deviceMissing = knownBSD.map { !fm.fileExists(atPath: "/dev/\($0)") } ?? false

                var values: URLResourceValues?
                var directoryReadable = false
                if !deviceMissing {
                    do {
                        values = try url.resourceValues(forKeys: Set(keys))
                        _ = try fm.contentsOfDirectory(atPath: mount.mountPoint)
                        directoryReadable = true
                    } catch {
                        directoryReadable = false
                    }
                }
                let isStale = deviceMissing || !directoryReadable

                let id = mount.mountPoint
                let resolvedName = values?.volumeName ?? mount.volumeName
                let totalBytes = Int64(values?.volumeTotalCapacity ?? 0)
                seenMountPaths.insert(mount.mountPoint)
                if let knownBSD { seenBSDs.insert(knownBSD) }
                if !isStale {
                    activeFuseSignatures.append((name: resolvedName, totalBytes: totalBytes))
                }

                byID[id] = NTFSVolumeInfo(
                    id: id,
                    bsdName: knownBSD,
                    volumeName: resolvedName,
                    mountPath: url,
                    filesystemType: mount.backendType,
                    isReadOnly: isStale,
                    isMounted: true,
                    isFuseTMount: true,
                    isStale: isStale,
                    totalBytes: totalBytes,
                    freeBytes: Int64(values?.volumeAvailableCapacity ?? 0),
                    busProtocol: AppL10n.t(zh: "FUSE-T 用户态", en: "FUSE-T User-Space")
                )
            }
        } catch {
            errors.append(error.localizedDescription)
        }

        // 2. 检测 macOS 默认挂载（或 FSKit 挂载）的 NTFS 卷
        let session = DASessionCreate(kCFAllocatorDefault)
        if let urls = fm.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) {
            for url in urls {
                guard !seenMountPaths.contains(url.path) else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }

                var bsdName: String?
                var fsKind = values.volumeLocalizedFormatDescription ?? ""
                var bus = AppL10n.t(zh: "外部存储", en: "External")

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

                do {
                    _ = try fm.contentsOfDirectory(atPath: url.path)
                } catch {
                    errors.append(
                        AppL10n.t(
                            zh: "读取 NTFS 卷「\(values.volumeName ?? url.lastPathComponent)」目录失败：\(error.localizedDescription)",
                            en: "Failed to read directory of NTFS volume \"\(values.volumeName ?? url.lastPathComponent)\": \(error.localizedDescription)"
                        )
                    )
                }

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
                    isStale: false,
                    totalBytes: Int64(values.volumeTotalCapacity ?? 0),
                    freeBytes: Int64(values.volumeAvailableCapacity ?? 0),
                    busProtocol: bus
                )
            }
        }

        // 3. 检测 diskutil 发现但尚未挂载的外接 NTFS 分区（去重已被 FUSE-T 挂载的同一分区）
        do {
            let diskutilParts = try FuseTBackend.discoverNTFSPartitions()
            for part in diskutilParts {
                if seenBSDs.contains(part.bsdName) { continue }
                if let mp = part.mountPoint, seenMountPaths.contains(mp) { continue }
                let isDuplicateOfFuseMount = activeFuseSignatures.contains { sig in
                    let nameMatches = sig.name.caseInsensitiveCompare(part.volumeName) == .orderedSame
                    let sizeClose = sig.totalBytes > 0 && part.sizeBytes > 0
                        && abs(sig.totalBytes - part.sizeBytes) <= max(part.sizeBytes / 100, 64 * 1024 * 1024)
                    return nameMatches && sizeClose
                }
                if isDuplicateOfFuseMount { continue }

                byID[part.bsdName] = NTFSVolumeInfo(
                    id: part.bsdName,
                    bsdName: part.bsdName,
                    volumeName: part.volumeName,
                    mountPath: part.mountPoint.map { URL(fileURLWithPath: $0) },
                    filesystemType: "NTFS",
                    isReadOnly: true,
                    isMounted: part.mountPoint != nil,
                    isFuseTMount: false,
                    isStale: false,
                    totalBytes: part.sizeBytes,
                    freeBytes: 0,
                    busProtocol: AppL10n.t(zh: "外部存储", en: "External")
                )
            }
        } catch {
            errors.append(error.localizedDescription)
        }

        let sorted = Array(byID.values).sorted {
            $0.volumeName.localizedStandardCompare($1.volumeName) == .orderedAscending
        }
        return ScanOutcome(volumes: sorted, errors: errors)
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
            extensionState = .error(AppL10n.t(zh: "需要 macOS 15.4 或更高版本", en: "Requires macOS 15.4 or later"))
        }
    }

    /// 通过 FUSE-T + ntfs-3g 将目标 NTFS 卷挂载为可读写模式
    public func mountReadWrite(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let bsdName = volume.bsdName else {
            presentError(
                title: AppL10n.t(zh: "无法挂载硬盘", en: "Cannot Mount Drive"),
                message: AppL10n.t(
                    zh: "未能获取「\(volume.volumeName)」的块设备名称（/dev/disk*），请刷新后重试。",
                    en: "Could not determine the block device name (/dev/disk*) for \"\(volume.volumeName)\". Please refresh and try again."
                )
            )
            return
        }

        isBusy = true
        lastActionMessage = AppL10n.t(
            zh: "正在通过 FUSE-T (\(selectedTransport.rawValue)) 挂载「\(volume.volumeName)」为可读写…",
            en: "Mounting \"\(volume.volumeName)\" read/write via FUSE-T (\(selectedTransport.rawValue))…"
        )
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
                    self?.lastActionMessage = AppL10n.t(
                        zh: "「\(volName)」已挂载为可读写：\(mountedURL.path)",
                        en: "\"\(volName)\" mounted read/write at \(mountedURL.path)"
                    )
                    self?.scanDisks(userInitiated: false)
                }
            } catch FuseTError.userCanceled {
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = FuseTError.userCanceled.localizedDescription
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.presentError(
                        title: AppL10n.t(zh: "读写挂载失败", en: "Read/Write Mount Failed"),
                        message: error.localizedDescription
                    )
                    self?.scanDisks(userInitiated: false)
                }
            }
        }
    }

    public func openInFinder(_ volume: NTFSVolumeInfo) {
        guard let url = volume.mountPath else { return }
        if !NSWorkspace.shared.open(url) {
            presentError(
                title: AppL10n.t(zh: "无法在访达中打开", en: "Failed to Open in Finder"),
                message: AppL10n.t(
                    zh: "无法打开路径 \(url.path)，硬盘可能已断开连接或无访问权限。",
                    en: "Unable to open \(url.path). The drive may have been disconnected or access is denied."
                )
            )
        }
    }

    public func eject(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let url = volume.mountPath else { return }

        if volume.isFuseTMount {
            isBusy = true
            let path = url.path
            let volName = volume.volumeName
            lastActionMessage = AppL10n.t(
                zh: "正在同步缓存并安全卸载「\(volName)」…",
                en: "Flushing caches and safely unmounting \"\(volName)\"…"
            )
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try FuseTBackend.unmountFuseT(mountPoint: path)
                    await MainActor.run {
                        self?.mountedFuseTBSDMap.removeValue(forKey: path)
                        self?.isBusy = false
                        self?.lastActionMessage = AppL10n.t(
                            zh: "已安全卸载 FUSE-T 卷：\(volName)",
                            en: "Safely unmounted FUSE-T volume: \(volName)"
                        )
                        self?.scanDisks(userInitiated: false)
                    }
                } catch FuseTError.userCanceled {
                    await MainActor.run {
                        self?.isBusy = false
                        self?.lastActionMessage = FuseTError.userCanceled.localizedDescription
                    }
                } catch {
                    await MainActor.run {
                        self?.isBusy = false
                        self?.presentError(
                            title: AppL10n.t(zh: "安全卸载失败", en: "Safe Unmount Failed"),
                            message: error.localizedDescription
                        )
                        self?.scanDisks(userInitiated: false)
                    }
                }
            }
            return
        }

        isBusy = true
        let volName = volume.volumeName
        lastActionMessage = AppL10n.t(
            zh: "正在安全推出「\(volName)」…",
            en: "Safely ejecting \"\(volName)\"…"
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = AppL10n.t(
                        zh: "已安全推出 \(volName)",
                        en: "Safely ejected \(volName)"
                    )
                    self?.scanDisks(userInitiated: false)
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.presentError(
                        title: AppL10n.t(zh: "推出硬盘失败", en: "Eject Failed"),
                        message: error.localizedDescription
                    )
                    self?.scanDisks(userInitiated: false)
                }
            }
        }
    }

    /// 清理热拔后残留的失效挂载点
    public func cleanupStaleMount(_ volume: NTFSVolumeInfo) {
        guard let path = volume.mountPath?.path else { return }
        cleanupStaleMount(mountPoint: path, bsdName: volume.bsdName, volumeName: volume.volumeName)
    }

    public func cleanupStaleMount(mountPoint: String, bsdName: String? = nil, volumeName: String? = nil) {
        guard !isBusy else { return }
        isBusy = true
        let resolvedBSD = bsdName ?? mountedFuseTBSDMap[mountPoint]
        let displayName = volumeName ?? URL(fileURLWithPath: mountPoint).lastPathComponent
        lastActionMessage = AppL10n.t(
            zh: "正在清理残留挂载点「\(displayName)」…",
            en: "Cleaning up stale mount point \"\(displayName)\"…"
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try FuseTBackend.cleanupStaleFuseTMount(mountPoint: mountPoint, bsdName: resolvedBSD)
                await MainActor.run {
                    self?.mountedFuseTBSDMap.removeValue(forKey: mountPoint)
                    self?.reportedStaleMounts.remove(mountPoint)
                    self?.isBusy = false
                    self?.lastActionMessage = AppL10n.t(
                        zh: "已清理残留挂载点：\(mountPoint)",
                        en: "Cleaned up stale mount point: \(mountPoint)"
                    )
                    self?.scanDisks(userInitiated: false)
                }
            } catch FuseTError.userCanceled {
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = FuseTError.userCanceled.localizedDescription
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.presentError(
                        title: AppL10n.t(zh: "清理残留挂载失败", en: "Stale Mount Cleanup Failed"),
                        message: error.localizedDescription
                    )
                    self?.scanDisks(userInitiated: false)
                }
            }
        }
    }

    public func openFileSystemExtensionsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    public func copyInstallCommand() {
        let scriptPath = Bundle.main.url(forResource: "setup-fuset-ntfs3g", withExtension: "sh")?.path
            ?? "/Applications/NTFS Kit Pro.app/Contents/Resources/setup-fuset-ntfs3g.sh"
        let cmd = "bash \"\(scriptPath)\""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        lastActionMessage = AppL10n.t(
            zh: "已复制安装命令到剪贴板，粘贴到终端回车执行即可。",
            en: "Setup command copied to clipboard. Paste it into Terminal and press Return."
        )
    }

    /// 高速直传模式：绕过访达与 FUSE-T/NFSv4，先安全卸载再通过 ntfscp 直写原始分区，完成后自动恢复挂载
    public func fastDirectWriteToVolume(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let bsdName = volume.bsdName else {
            presentError(
                title: AppL10n.t(zh: "无法启动高速直传", en: "Cannot Start Fast Direct Write"),
                message: AppL10n.t(
                    zh: "未能获取「\(volume.volumeName)」的块设备名称（/dev/disk*），请刷新后重试。",
                    en: "Could not determine the block device name (/dev/disk*) for \"\(volume.volumeName)\". Please refresh and try again."
                )
            )
            return
        }
        guard fuseStatus.hasFastDirectWrite else {
            presentError(
                title: AppL10n.t(zh: "未检测到 ntfscp", en: "ntfscp Not Found"),
                message: AppL10n.t(
                    zh: "未检测到 ntfscp 工具，请先运行一键安装脚本安装 FUSE-T + ntfs-3g 套件。",
                    en: "ntfscp was not found. Please run the one-click setup script first."
                )
            )
            return
        }

        let panel = NSOpenPanel()
        panel.title = AppL10n.t(
            zh: "选择要高速直传写入「\(volume.volumeName)」的文件",
            en: "Choose Files for Fast Direct Write to \"\(volume.volumeName)\""
        )
        panel.message = AppL10n.t(
            zh: "将绕过访达与 NFSv4 直写硬盘根目录（支持多选大文件；传输期间会短暂卸载硬盘，完成后自动恢复挂载）。",
            en: "Bypasses Finder and NFSv4 to write directly to the drive root (multiple files supported; drive temporarily unmounts and remounts automatically)."
        )
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let selectedURLs = panel.urls
        let volName = volume.volumeName
        let currentMP = volume.mountPath?.path
        let wasFuse = volume.isFuseTMount
        let transport = selectedTransport

        isBusy = true
        lastActionMessage = AppL10n.t(
            zh: "正在高速直传写入 \(selectedURLs.count) 个文件到「\(volName)」…（传输期间请勿拔出硬盘）",
            en: "Fast direct writing \(selectedURLs.count) file(s) to \"\(volName)\"… (Do not unplug the drive)"
        )

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try FuseTBackend.fastDirectWrite(
                    bsdName: bsdName,
                    volumeName: volName,
                    sourceFiles: selectedURLs,
                    currentMountPath: currentMP,
                    wasFuseTMount: wasFuse,
                    remountTransport: transport
                )
                let sizeStr = ByteCountFormatter.string(fromByteCount: result.totalBytes, countStyle: .file)
                let secStr = String(format: "%.1f", result.elapsedSeconds)
                let mbPerSec = (Double(result.totalBytes) / (1024.0 * 1024.0)) / result.elapsedSeconds
                let speedStr = mbPerSec >= 1.0
                    ? String(format: "%.1f MB/s", mbPerSec)
                    : String(format: "%.0f KB/s", (Double(result.totalBytes) / 1024.0) / result.elapsedSeconds)

                await MainActor.run {
                    if let remountURL = result.remountedURL {
                        self?.mountedFuseTBSDMap[remountURL.path] = bsdName
                    }
                    self?.isBusy = false
                    var summary = AppL10n.t(
                        zh: "高速直传完成：\(result.fileCount) 个文件（\(sizeStr)），耗时 \(secStr) 秒，平均 \(speedStr)",
                        en: "Fast direct write complete: \(result.fileCount) file(s) (\(sizeStr)) in \(secStr)s (\(speedStr) avg)"
                    )
                    if let warn = result.remountWarning {
                        summary += " · \(warn)"
                    }
                    self?.lastActionMessage = summary
                    self?.scanDisks(userInitiated: false)
                }
            } catch FuseTError.userCanceled {
                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = FuseTError.userCanceled.localizedDescription
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.presentError(
                        title: AppL10n.t(zh: "高速直传写入失败", en: "Fast Direct Write Failed"),
                        message: error.localizedDescription
                    )
                    self?.scanDisks(userInitiated: false)
                }
            }
        }
    }

    /// 异步将 Mac 本地文件写入到目标 NTFS 卷，防止大文件拷贝阻塞主线程或误删源文件
    public func copyFileFromMacToVolume(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let mountURL = volume.mountPath else { return }
        guard !volume.isReadOnly else {
            presentError(
                title: AppL10n.t(zh: "硬盘当前为只读", en: "Drive Is Read-Only"),
                message: AppL10n.t(
                    zh: "「\(volume.volumeName)」当前为只读模式，请先点击「挂载为可读写」后再写入文件。",
                    en: "\"\(volume.volumeName)\" is currently read-only. Click \"Mount Read/Write\" before writing files."
                )
            )
            return
        }

        let panel = NSOpenPanel()
        panel.title = AppL10n.t(
            zh: "选择要写入到「\(volume.volumeName)」的文件或文件夹",
            en: "Choose a File or Folder to Write to \"\(volume.volumeName)\""
        )
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let srcURL = panel.url else { return }
        let dstURL = mountURL.appendingPathComponent(srcURL.lastPathComponent)
        guard srcURL.standardizedFileURL != dstURL.standardizedFileURL else {
            presentError(
                title: AppL10n.t(zh: "无法写入文件", en: "Cannot Write File"),
                message: AppL10n.t(zh: "源路径与目标路径相同，已跳过操作。", en: "Source and destination paths are identical. Operation skipped.")
            )
            return
        }

        performAsyncCopy(
            from: srcURL,
            to: dstURL,
            actionLabel: AppL10n.t(zh: "写入 NTFS 硬盘「\(volume.volumeName)」", en: "Write to \"\(volume.volumeName)\""),
            errorTitle: AppL10n.t(zh: "写入硬盘失败", en: "Write Error")
        )
    }

    /// 异步从 NTFS 卷选择文件复制到 Mac 指定目录
    public func copyFileFromVolumeToMac(_ volume: NTFSVolumeInfo) {
        guard !isBusy else { return }
        guard let mountURL = volume.mountPath else { return }

        let openPanel = NSOpenPanel()
        openPanel.title = AppL10n.t(
            zh: "选择要从「\(volume.volumeName)」复制到 Mac 的文件",
            en: "Choose a File or Folder from \"\(volume.volumeName)\" to Copy to Mac"
        )
        openPanel.directoryURL = mountURL
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false

        guard openPanel.runModal() == .OK, let srcURL = openPanel.url else { return }

        let savePanel = NSOpenPanel()
        savePanel.title = AppL10n.t(zh: "选择 Mac 上的保存目录", en: "Choose Destination Folder on Mac")
        savePanel.canChooseFiles = false
        savePanel.canChooseDirectories = true
        savePanel.allowsMultipleSelection = false

        guard savePanel.runModal() == .OK, let destDir = savePanel.url else { return }
        let dstURL = destDir.appendingPathComponent(srcURL.lastPathComponent)
        guard srcURL.standardizedFileURL != dstURL.standardizedFileURL else {
            presentError(
                title: AppL10n.t(zh: "无法复制文件", en: "Cannot Copy File"),
                message: AppL10n.t(zh: "源路径与目标路径相同，已跳过操作。", en: "Source and destination paths are identical. Operation skipped.")
            )
            return
        }

        performAsyncCopy(
            from: srcURL,
            to: dstURL,
            actionLabel: AppL10n.t(zh: "复制到 Mac", en: "Copy to Mac"),
            errorTitle: AppL10n.t(zh: "读取或复制文件失败", en: "Read / Copy Error")
        )
    }

    private func performAsyncCopy(from srcURL: URL, to dstURL: URL, actionLabel: String, errorTitle: String) {
        let stdSrc = srcURL.standardizedFileURL.path
        let stdDst = dstURL.standardizedFileURL.path
        if stdDst == stdSrc || stdDst.hasPrefix(stdSrc + "/") {
            presentError(
                title: errorTitle,
                message: AppL10n.t(
                    zh: "目标路径不能位于源目录内部，已跳过操作。",
                    en: "Destination path cannot be inside the source directory. Operation skipped."
                )
            )
            return
        }

        isBusy = true
        let name = srcURL.lastPathComponent
        lastActionMessage = AppL10n.t(
            zh: "正在\(actionLabel)：\(name)…",
            en: "\(actionLabel): \(name)…"
        )

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let fm = FileManager.default
                let destDir = dstURL.deletingLastPathComponent()

                guard fm.isReadableFile(atPath: srcURL.path) else {
                    throw NSError(
                        domain: "NTFSKitPro.Copy",
                        code: 13,
                        userInfo: [
                            NSLocalizedDescriptionKey: AppL10n.t(
                                zh: "无法读取源文件「\(srcURL.lastPathComponent)」，请检查权限或硬盘连接。",
                                en: "Cannot read source item \"\(srcURL.lastPathComponent)\". Check permissions or drive connection."
                            )
                        ]
                    )
                }
                guard fm.isWritableFile(atPath: destDir.path) else {
                    throw NSError(
                        domain: "NTFSKitPro.Copy",
                        code: 13,
                        userInfo: [
                            NSLocalizedDescriptionKey: AppL10n.t(
                                zh: "目标目录「\(destDir.path)」不可写，请确认硬盘已挂载为可读写。",
                                en: "Destination directory \"\(destDir.path)\" is not writable. Make sure the drive is mounted read/write."
                            )
                        ]
                    )
                }

                let requiredBytes = Self.calculateItemSize(at: srcURL, using: fm)
                let safetyMargin: Int64 = 64 * 1024 * 1024
                if let avail = Self.availableVolumeCapacity(at: destDir),
                   requiredBytes > 0,
                   avail < requiredBytes + safetyMargin {
                    let needStr = ByteCountFormatter.string(fromByteCount: requiredBytes + safetyMargin, countStyle: .file)
                    let availStr = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                    throw NSError(
                        domain: "NTFSKitPro.Copy",
                        code: 28,
                        userInfo: [
                            NSLocalizedDescriptionKey: AppL10n.t(
                                zh: "目标磁盘空间不足（需要至少 \(needStr)，当前可用 \(availStr)），已安全中止写入。",
                                en: "Insufficient space on destination volume (requires at least \(needStr), available \(availStr)). Write aborted safely."
                            )
                        ]
                    )
                }

                let finalDst = Self.nonConflictingDestination(for: dstURL, using: fm)

                let tempURL = destDir.appendingPathComponent(".ntfskit_tmp_\(UUID().uuidString)")
                do {
                    try fm.copyItem(at: srcURL, to: tempURL)
                    Self.flushCopiedItemToDisk(at: tempURL)

                    let srcVals = try? srcURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    if srcVals?.isRegularFile == true && srcVals?.isSymbolicLink != true,
                       let expectedSize = srcVals?.fileSize {
                        let dstVals = try? tempURL.resourceValues(forKeys: [.fileSizeKey])
                        if let actualSize = dstVals?.fileSize, actualSize != expectedSize {
                            throw NSError(
                                domain: "NTFSKitPro.Copy",
                                code: 5,
                                userInfo: [
                                    NSLocalizedDescriptionKey: AppL10n.t(
                                        zh: "文件写入完整性校验失败（源文件 \(expectedSize) 字节，写入后 \(actualSize) 字节），已自动清理临时文件。",
                                        en: "Write integrity verification failed (source \(expectedSize) bytes, written \(actualSize) bytes). Temporary file was cleaned up."
                                    )
                                ]
                            )
                        }
                    }

                    try fm.moveItem(at: tempURL, to: finalDst)
                } catch {
                    try? fm.removeItem(at: tempURL)
                    throw error
                }

                await MainActor.run {
                    self?.isBusy = false
                    self?.lastActionMessage = AppL10n.t(
                        zh: "已安全\(actionLabel)：\(finalDst.path)",
                        en: "Completed safely: \(finalDst.path)"
                    )
                    self?.scanDisks(userInitiated: false)
                }
            } catch {
                await MainActor.run {
                    self?.isBusy = false
                    self?.presentError(
                        title: errorTitle,
                        message: error.localizedDescription
                    )
                    self?.scanDisks(userInitiated: false)
                }
            }
        }
    }

    private nonisolated static func availableVolumeCapacity(at directoryURL: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? directoryURL.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let standard = values.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }

    private nonisolated static func calculateItemSize(at url: URL, using fm: FileManager) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if let vals = try? url.resourceValues(forKeys: keys),
           vals.isRegularFile == true,
           vals.isSymbolicLink != true {
            return Int64(vals.fileSize ?? 0)
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: keys),
                  vals.isRegularFile == true,
                  vals.isSymbolicLink != true else {
                continue
            }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }

    /// 强制刷新刚写入的数据落盘，降低连续读写后立即断电/拔盘导致的数据丢失风险
    private nonisolated static func flushCopiedItemToDisk(at url: URL) {
        let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if vals?.isRegularFile == true && vals?.isSymbolicLink != true {
            let fd = Darwin.open(url.path, O_RDONLY)
            if fd >= 0 {
                _ = Darwin.fsync(fd)
                Darwin.close(fd)
            }
        } else {
            Darwin.sync()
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
