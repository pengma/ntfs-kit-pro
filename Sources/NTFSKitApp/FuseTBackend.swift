import Foundation

public enum FuseTTransport: String, CaseIterable, Identifiable, Sendable {
    case nfs = "nfs"
    case fskit = "fskit"
    case smb = "smb"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nfs: return AppL10n.t(zh: "NFSv4（推荐 · 稳定）", en: "NFSv4 (Recommended · Stable)")
        case .fskit: return "FUSE-T FSKit"
        case .smb: return AppL10n.t(zh: "SMB（实验性 · 慎用）", en: "SMB (Experimental)")
        }
    }
}

public struct FuseTEnvironmentStatus: Equatable, Sendable {
    public let hasFuseTLib: Bool
    public let ntfs3gPath: String?
    public let ntfs3gLinkedToFuseT: Bool
    public let fuseTAppInstalled: Bool
    public let ntfscpPath: String?

    public init(
        hasFuseTLib: Bool,
        ntfs3gPath: String?,
        ntfs3gLinkedToFuseT: Bool,
        fuseTAppInstalled: Bool,
        ntfscpPath: String? = nil
    ) {
        self.hasFuseTLib = hasFuseTLib
        self.ntfs3gPath = ntfs3gPath
        self.ntfs3gLinkedToFuseT = ntfs3gLinkedToFuseT
        self.fuseTAppInstalled = fuseTAppInstalled
        self.ntfscpPath = ntfscpPath
    }

    public var isReady: Bool {
        hasFuseTLib && ntfs3gPath != nil && ntfs3gLinkedToFuseT
    }

    public var hasFastDirectWrite: Bool {
        ntfscpPath != nil
    }

    public var summary: String {
        if isReady {
            return AppL10n.t(
                zh: "FUSE-T + ntfs-3g 已就绪",
                en: "FUSE-T + ntfs-3g is ready"
            )
        }
        if !hasFuseTLib {
            return AppL10n.t(
                zh: "未检测到 FUSE-T，请先运行一键安装脚本安装 FUSE-T 与 ntfs-3g",
                en: "FUSE-T not detected. Please run the one-click setup command first."
            )
        }
        guard ntfs3gPath != nil else {
            return AppL10n.t(
                zh: "已安装 FUSE-T，但未检测到 ntfs-3g，请运行安装脚本编译安装",
                en: "FUSE-T is installed, but ntfs-3g was not found. Please run the setup command."
            )
        }
        return AppL10n.t(
            zh: "检测到 ntfs-3g，但它未链接到 libfuse-t（可能是 macFUSE 版本），请运行安装脚本重新编译",
            en: "ntfs-3g was found but is not linked to libfuse-t (possibly a macFUSE build). Please re-run the setup command."
        )
    }
}

public struct ActiveFuseTMount: Sendable, Hashable {
    public let mountPoint: String
    public let backendType: String
    public let volumeName: String
}

public struct DiskutilPartition: Sendable, Hashable {
    public let bsdName: String
    public let volumeName: String
    public let contentType: String
    public let mountPoint: String?
    public let sizeBytes: Int64
}

public struct FastDirectWriteResult: Sendable {
    public let fileCount: Int
    public let totalBytes: Int64
    public let elapsedSeconds: Double
    public let remountedURL: URL?
    public let remountWarning: String?
    public let writtenNames: [String]
}

public enum FuseTError: LocalizedError {
    case dependencyMissing(String)
    case invalidPath(String)
    case commandFailed(String)
    case mountVerificationFailed(String)
    case diskReadFailed(String)
    case userCanceled

    public var errorDescription: String? {
        switch self {
        case .dependencyMissing(let msg): return msg
        case .invalidPath(let msg): return msg
        case .commandFailed(let msg): return msg
        case .mountVerificationFailed(let msg): return msg
        case .diskReadFailed(let msg): return msg
        case .userCanceled:
            return AppL10n.t(zh: "已取消管理员授权。", en: "Administrator authorization was canceled.")
        }
    }
}

public enum FuseTBackend {
    private static let ntfs3gCandidates = [
        "/usr/local/bin/ntfs-3g",
        "/usr/local/sbin/ntfs-3g",
        "/opt/homebrew/bin/ntfs-3g",
        "/opt/homebrew/sbin/ntfs-3g",
    ]

    private static let ntfscpCandidates = [
        "/usr/local/bin/ntfscp",
        "/usr/local/sbin/ntfscp",
        "/opt/homebrew/bin/ntfscp",
        "/opt/homebrew/sbin/ntfscp",
    ]

    public static func inspectEnvironment() -> FuseTEnvironmentStatus {
        let fm = FileManager.default
        let libEntries = (try? fm.contentsOfDirectory(atPath: "/usr/local/lib")) ?? []
        let hasFuseTLib = libEntries.contains { $0.hasPrefix("libfuse-t") && $0.hasSuffix(".dylib") }
        let fuseTAppInstalled = fm.fileExists(atPath: "/Applications/fuse-t.app")

        let ntfs3gPath = ntfs3gCandidates.first { fm.isExecutableFile(atPath: $0) }
        let ntfscpPath = ntfscpCandidates.first { fm.isExecutableFile(atPath: $0) }
        var linkedToFuseT = false
        if let path = ntfs3gPath {
            let output = runProcess("/usr/bin/otool", arguments: ["-L", path], timeoutSeconds: 8).stdout
            linkedToFuseT = output.contains("libfuse-t")
        }

        return FuseTEnvironmentStatus(
            hasFuseTLib: hasFuseTLib,
            ntfs3gPath: ntfs3gPath,
            ntfs3gLinkedToFuseT: linkedToFuseT,
            fuseTAppInstalled: fuseTAppInstalled,
            ntfscpPath: ntfscpPath
        )
    }

    /// 解析 `/sbin/mount` 中由 fuse-t 挂载的卷（SMB / NFS / FSKit）
    public static func detectActiveFuseTMounts() throws -> [ActiveFuseTMount] {
        let res = runProcess("/sbin/mount", arguments: [], timeoutSeconds: 8)
        guard res.exitCode == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw FuseTError.diskReadFailed(
                AppL10n.t(
                    zh: "读取系统挂载列表失败：\(detail.isEmpty ? "exit \(res.exitCode)" : detail)",
                    en: "Failed to read mounted volumes: \(detail.isEmpty ? "exit \(res.exitCode)" : detail)"
                )
            )
        }

        var results: [ActiveFuseTMount] = []
        for rawLine in res.stdout.split(separator: "\n") {
            let line = String(rawLine)
            let lowered = line.lowercased()
            guard lowered.contains("fuse-t") || lowered.contains("ntfs-3g") else { continue }
            guard let onRange = line.range(of: " on "),
                  let parenRange = line.range(of: " (", range: onRange.upperBound..<line.endIndex) else {
                continue
            }
            let mountPoint = String(line[onRange.upperBound..<parenRange.lowerBound])
            guard isSafeVolumesMountPoint(mountPoint) else { continue }
            let volumeName = URL(fileURLWithPath: mountPoint).lastPathComponent
            let backendType: String
            if lowered.contains("smbfs") {
                backendType = "FUSE-T (SMB)"
            } else if lowered.contains("nfs") {
                backendType = "FUSE-T (NFSv4)"
            } else {
                backendType = "FUSE-T"
            }
            results.append(
                ActiveFuseTMount(
                    mountPoint: mountPoint,
                    backendType: backendType,
                    volumeName: volumeName
                )
            )
        }
        return results
    }

    /// 通过 `ps -ax -o args` 反查正在运行的 `ntfs-3g` 进程，建立 mountPoint -> bsdName 真实映射（跨 App 重启仍准确，彻底防止同一分区重复挂载）
    public static func activeNtfs3gMountMap() -> [String: String] {
        let res = runProcess("/bin/ps", arguments: ["-ax", "-o", "args"], timeoutSeconds: 5)
        guard res.exitCode == 0 else { return [:] }
        var map: [String: String] = [:]
        for rawLine in res.stdout.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            // 仅匹配真正执行的 ntfs-3g 进程，排除 grep / sh -c 等外层命令
            guard line.hasPrefix("/usr/local/bin/ntfs-3g") || line.hasPrefix("/usr/local/sbin/ntfs-3g") || line.hasPrefix("/opt/homebrew/bin/ntfs-3g") || line.hasPrefix("ntfs-3g ") else {
                continue
            }
            guard let devRange = line.range(of: "/dev/disk") ?? line.range(of: "/dev/rdisk") else { continue }
            // 提取 /dev/diskXsY（规范化 rdisk -> disk）
            let afterDev = line[devRange.lowerBound...]
            let devToken = String(afterDev.prefix { !$0.isWhitespace }).replacingOccurrences(of: "/dev/rdisk", with: "/dev/disk")
            let bsd = sanitizeBSDName(devToken)
            guard !bsd.isEmpty else { continue }
            // 提取 /Volumes/... 挂载点（到 " -o" 或行尾为止，支持挂载名含空格）
            guard let volRange = line.range(of: "/Volumes/") else { continue }
            let afterVol = line[volRange.lowerBound...]
            let mountPoint: String
            if let optRange = afterVol.range(of: " -o") {
                mountPoint = String(afterVol[..<optRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                mountPoint = String(afterVol).trimmingCharacters(in: .whitespaces)
            }
            if isSafeVolumesMountPoint(mountPoint) {
                map[mountPoint] = bsd
            }
        }
        return map
    }

    /// 精确查找持有指定挂载点的 ntfs-3g 进程 PID（绝不误杀其他 FUSE-T 应用进程）
    private static func ntfs3gPIDs(forMountPoint mountPoint: String) -> [Int32] {
        let res = runProcess("/bin/ps", arguments: ["-ax", "-o", "pid=,args="], timeoutSeconds: 5)
        guard res.exitCode == 0 else { return [] }
        var pids: [Int32] = []
        for rawLine in res.stdout.split(separator: "\n") {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard let spaceIdx = trimmed.firstIndex(where: { $0.isWhitespace }) else { continue }
            let pidStr = String(trimmed[..<spaceIdx])
            let args = String(trimmed[spaceIdx...]).trimmingCharacters(in: .whitespaces)
            guard let pid = Int32(pidStr), pid > 1 else { continue }
            guard args.hasPrefix("/usr/local/bin/ntfs-3g") || args.hasPrefix("/usr/local/sbin/ntfs-3g") || args.hasPrefix("/opt/homebrew/bin/ntfs-3g") || args.hasPrefix("ntfs-3g ") else {
                continue
            }
            guard let volRange = args.range(of: "/Volumes/") else { continue }
            let afterVol = args[volRange.lowerBound...]
            let parsedMount: String
            if let optRange = afterVol.range(of: " -o") {
                parsedMount = String(afterVol[..<optRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                parsedMount = String(afterVol).trimmingCharacters(in: .whitespaces)
            }
            if parsedMount == mountPoint {
                pids.append(pid)
            }
        }
        return pids
    }

    /// 使用 `diskutil list -plist` 发现所有外接 NTFS 分区（包含当前未挂载的分区）
    public static func discoverNTFSPartitions() throws -> [DiskutilPartition] {
        let res = runProcess("/usr/sbin/diskutil", arguments: ["list", "-plist", "external"], timeoutSeconds: 10)
        guard res.exitCode == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw FuseTError.diskReadFailed(
                AppL10n.t(
                    zh: "扫描外接硬盘失败（diskutil 错误）：\(detail.isEmpty ? "exit \(res.exitCode)" : detail)",
                    en: "Failed to scan external drives (diskutil error): \(detail.isEmpty ? "exit \(res.exitCode)" : detail)"
                )
            )
        }
        guard let data = res.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            throw FuseTError.diskReadFailed(
                AppL10n.t(
                    zh: "解析外接磁盘分区表失败（diskutil 返回格式异常）。",
                    en: "Failed to parse external disk partition table (unexpected diskutil output)."
                )
            )
        }

        var partitions: [DiskutilPartition] = []
        for disk in disks {
            let parts = (disk["Partitions"] as? [[String: Any]]) ?? []
            for part in parts {
                guard let bsd = part["DeviceIdentifier"] as? String else { continue }
                let content = (part["Content"] as? String) ?? ""
                let lowered = content.lowercased()
                let isLikelyNTFS = lowered.contains("ntfs") || lowered == "microsoft basic data"
                guard isLikelyNTFS else { continue }

                if lowered == "microsoft basic data" {
                    let info = runProcess("/usr/sbin/diskutil", arguments: ["info", "-plist", bsd], timeoutSeconds: 8)
                    guard info.exitCode == 0,
                          let infoData = info.stdout.data(using: .utf8),
                          let infoPlist = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] else {
                        throw FuseTError.diskReadFailed(
                            AppL10n.t(
                                zh: "读取外接分区 \(bsd) 信息失败，硬盘可能连接不稳定或存在 I/O 错误。",
                                en: "Failed to read metadata for external partition \(bsd). The drive connection may be unstable or experiencing I/O errors."
                            )
                        )
                    }
                    let fsType = ((infoPlist["FilesystemType"] as? String) ?? "").lowercased()
                    let fsName = ((infoPlist["FilesystemName"] as? String) ?? "").lowercased()
                    if !fsType.contains("ntfs") && !fsName.contains("ntfs") {
                        continue
                    }
                }

                let name = (part["VolumeName"] as? String) ?? bsd
                let mountPoint = part["MountPoint"] as? String
                let size = (part["Size"] as? NSNumber)?.int64Value ?? 0
                partitions.append(
                    DiskutilPartition(
                        bsdName: bsd,
                        volumeName: name,
                        contentType: content,
                        mountPoint: mountPoint,
                        sizeBytes: max(0, size)
                    )
                )
            }
        }
        return partitions
    }

    /// 卸载只读挂载并通过 FUSE-T + ntfs-3g 重新以可读写模式挂载到 /Volumes/<name>
    public static func mountReadWrite(
        bsdName: String,
        volumeName: String,
        transport: FuseTTransport
    ) throws -> URL {
        let env = inspectEnvironment()
        guard env.isReady, let ntfs3gPath = env.ntfs3gPath else {
            throw FuseTError.dependencyMissing(env.summary)
        }

        let safeBSD = sanitizeBSDName(bsdName)
        guard !safeBSD.isEmpty else {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "无效的磁盘设备标识符：\(bsdName)",
                    en: "Invalid disk device identifier: \(bsdName)"
                )
            )
        }

        // 硬性安全校验：绝不允许对内置系统盘、整盘或非 NTFS 分区执行卸载/挂载
        try verifyExternalNTFSPartition(bsdName: safeBSD)

        // 严禁对同一块设备重复启动第二个 ntfs-3g 进程（并发写同一原始设备会引发 -1407 与 MFT 缓存冲突）
        let runningMap = activeNtfs3gMountMap()
        if let existingMount = runningMap.first(where: { $0.value == safeBSD })?.key {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "分区 /dev/\(safeBSD) 已挂载在 \(existingMount)，禁止重复挂载以保护数据安全。",
                    en: "Partition /dev/\(safeBSD) is already mounted at \(existingMount). Double-mounting is blocked to protect your data."
                )
            )
        }

        let devPath = "/dev/\(safeBSD)"
        let safeVolName = sanitizeVolumeName(volumeName.isEmpty ? safeBSD : volumeName)
        let mountPath = chooseAvailableMountPoint(baseName: safeVolName, forDevice: devPath)
        guard isSafeVolumesMountPoint(mountPath) else {
            throw FuseTError.invalidPath(
                AppL10n.t(zh: "不安全的挂载路径：\(mountPath)", en: "Unsafe mount path: \(mountPath)")
            )
        }

        // 构建安全的管理员提权命令：
        // 1) 绝不使用强制卸载（umount -f）或危险选项（remove_hiberfile / force）；
        // 2) 启用 big_writes,noatime 提升大块写入吞吐并减少无意义的读取时间戳回写，保留 windows_names 保护 NTFS 目录项；
        // 3) 若 ntfs-3g 挂载失败，自动清理刚创建的空挂载目录，防止 /Volumes 残留垃圾空文件夹。
        let mountOpts = "volname=\(safeVolName),windows_names,big_writes,noatime,backend=\(transport.rawValue)"
        let scriptCommand = """
        if /sbin/mount | /usr/bin/grep -Fq \(shellQuote(devPath + " on ")); then
            /usr/sbin/diskutil unmount \(shellQuote(devPath)) || exit 1
        fi
        /bin/mkdir -p \(shellQuote(mountPath)) || exit 1
        if ! \(shellQuote(ntfs3gPath)) \(shellQuote(devPath)) \(shellQuote(mountPath)) -o \(shellQuote(mountOpts)); then
            rc=$?
            /bin/rmdir \(shellQuote(mountPath)) >/dev/null 2>&1 || true
            exit $rc
        fi
        """

        let result = runWithAdminPrivileges(scriptCommand)
        guard result.exitCode == 0 else {
            let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if isUserCanceledAppleScriptError(errText) {
                throw FuseTError.userCanceled
            }
            throw FuseTError.commandFailed(
                errText.isEmpty
                    ? AppL10n.t(
                        zh: "挂载失败，请确认硬盘未被占用且未处于 Windows 休眠状态。",
                        en: "Mount failed. Please make sure the drive is not in use and not in a Windows hibernated state."
                    )
                    : errText
            )
        }

        // 挂载后验证目录可读（避免僵尸 NFS/SMB 挂载假阳性）
        let fm = FileManager.default
        var verified = false
        for _ in 0..<10 {
            if (try? fm.contentsOfDirectory(atPath: mountPath)) != nil {
                verified = true
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }

        guard verified else {
            throw FuseTError.mountVerificationFailed(
                AppL10n.t(
                    zh: "挂载命令已返回，但目录 \(mountPath) 暂不可访问，请检查硬盘是否处于 Windows 休眠状态或连接异常。",
                    en: "The mount command returned, but \(mountPath) is not accessible. Check whether the drive is in a Windows hibernated state or disconnected."
                )
            )
        }

        return URL(fileURLWithPath: mountPath)
    }

    /// 高速直传模式：绕过访达与 FUSE-T/NFSv4，先安全卸载再通过 libntfs-3g 的 ntfscp 直接写入外接 NTFS 分区，完成后自动恢复挂载
    public static func fastDirectWrite(
        bsdName: String,
        volumeName: String,
        sourceFiles: [URL],
        currentMountPath: String?,
        wasFuseTMount: Bool,
        remountTransport: FuseTTransport
    ) throws -> FastDirectWriteResult {
        let env = inspectEnvironment()
        guard let ntfscpPath = env.ntfscpPath else {
            throw FuseTError.dependencyMissing(
                AppL10n.t(
                    zh: "未检测到 ntfscp，请先运行一键安装脚本安装 FUSE-T 与 ntfs-3g 套件。",
                    en: "ntfscp was not found. Please run the one-click setup script to install FUSE-T and ntfs-3g."
                )
            )
        }
        guard !sourceFiles.isEmpty else {
            throw FuseTError.commandFailed(
                AppL10n.t(zh: "未选择任何要写入的文件。", en: "No source files selected.")
            )
        }

        let safeBSD = sanitizeBSDName(bsdName)
        guard !safeBSD.isEmpty else {
            throw FuseTError.commandFailed(
                AppL10n.t(zh: "无效的磁盘设备标识符：\(bsdName)", en: "Invalid disk device identifier: \(bsdName)")
            )
        }

        // 硬性安全校验：必须是外接 NTFS 分区，绝不触碰 Mac 内置盘或整盘
        try verifyExternalNTFSPartition(bsdName: safeBSD)

        let fm = FileManager.default
        var totalBytes: Int64 = 0
        var existingRootNames = Set<String>()
        if let mp = currentMountPath, let entries = try? fm.contentsOfDirectory(atPath: mp) {
            for entry in entries {
                existingRootNames.insert(entry.lowercased())
            }
        }

        var plannedPairs: [(srcPath: String, destName: String)] = []
        for fileURL in sourceFiles {
            guard fm.isReadableFile(atPath: fileURL.path) else {
                throw FuseTError.commandFailed(
                    AppL10n.t(
                        zh: "无法读取源文件「\(fileURL.lastPathComponent)」，请检查权限。",
                        en: "Cannot read source file \"\(fileURL.lastPathComponent)\". Check permissions."
                    )
                )
            }
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard vals?.isRegularFile == true && vals?.isSymbolicLink != true else {
                throw FuseTError.commandFailed(
                    AppL10n.t(
                        zh: "高速直传目前仅支持常规文件，不支持文件夹或符号链接：\(fileURL.lastPathComponent)",
                        en: "Fast Direct Write supports regular files only (not folders or symlinks): \(fileURL.lastPathComponent)"
                    )
                )
            }
            totalBytes += Int64(vals?.fileSize ?? 0)
            let cleanName = sanitizeNTFSFileName(fileURL.lastPathComponent)
            let uniqueName = resolveUniqueNTFSName(cleanName, existingLowercased: &existingRootNames)
            plannedPairs.append((srcPath: fileURL.path, destName: uniqueName))
        }

        // 若当前已挂载且可读，提前校验剩余空间（含 64 MB NTFS MFT 安全余量）
        if let mp = currentMountPath {
            let mountURL = URL(fileURLWithPath: mp)
            let capKeys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            if let capVals = try? mountURL.resourceValues(forKeys: capKeys) {
                let avail: Int64?
                if let imp = capVals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                    avail = imp
                } else if let std = capVals.volumeAvailableCapacity {
                    avail = Int64(std)
                } else {
                    avail = nil
                }
                let margin: Int64 = 64 * 1024 * 1024
                if let avail, totalBytes > 0, avail < totalBytes + margin {
                    let needStr = ByteCountFormatter.string(fromByteCount: totalBytes + margin, countStyle: .file)
                    let availStr = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                    throw FuseTError.commandFailed(
                        AppL10n.t(
                            zh: "目标 NTFS 硬盘空间不足（需要至少 \(needStr)，当前可用 \(availStr)），已安全中止直传。",
                            en: "Insufficient space on destination NTFS drive (requires at least \(needStr), available \(availStr)). Direct write aborted safely."
                        )
                    )
                }
            }
        }

        let devPath = "/dev/\(safeBSD)"
        let safeVolName = sanitizeVolumeName(volumeName.isEmpty ? safeBSD : volumeName)
        let runningMap = activeNtfs3gMountMap()
        let activeFuseMount = runningMap.first(where: { $0.value == safeBSD })?.key
        let effectiveFuseMount = (wasFuseTMount ? currentMountPath : nil) ?? activeFuseMount

        // 1) 安全卸载阶段（绝不使用 umount -f 或 force）
        var scriptLines: [String] = []
        if let fuseMP = effectiveFuseMount, isSafeVolumesMountPoint(fuseMP) {
            let targetPIDs = ntfs3gPIDs(forMountPoint: fuseMP)
            let pidList = targetPIDs.map(String.init).joined(separator: " ")
            scriptLines.append("/bin/sync")
            scriptLines.append("/sbin/umount \(shellQuote(fuseMP)) || exit 1")
            if !pidList.isEmpty {
                scriptLines.append("""
                for pid in \(pidList); do
                    for _ in 1 2 3 4 5; do
                        /bin/kill -0 "$pid" 2>/dev/null || break
                        /bin/sleep 0.2
                    done
                    if /bin/kill -0 "$pid" 2>/dev/null; then
                        /bin/kill -TERM "$pid" 2>/dev/null || true
                        for _ in 1 2 3 4 5; do
                            /bin/kill -0 "$pid" 2>/dev/null || break
                            /bin/sleep 0.2
                        done
                    fi
                done
                """)
            }
            scriptLines.append("/bin/rmdir \(shellQuote(fuseMP)) >/dev/null 2>&1 || true")
        }
        scriptLines.append("""
        if /sbin/mount | /usr/bin/grep -Fq \(shellQuote(devPath + " on ")); then
            /usr/sbin/diskutil unmount \(shellQuote(devPath)) || exit 1
        fi
        if /sbin/mount | /usr/bin/grep -Fq \(shellQuote(devPath + " on ")); then
            echo 'Device is still mounted; aborting direct write.' >&2
            exit 1
        fi
        """)

        // 2) 高速直写阶段：使用 ntfscp -m -t（最小碎片 + 保留修改时间，严禁使用 -f 强制跳过脏盘校验）
        for pair in plannedPairs {
            scriptLines.append("\(shellQuote(ntfscpPath)) -m -t \(shellQuote(devPath)) \(shellQuote(pair.srcPath)) \(shellQuote(pair.destName)) || exit $?")
        }
        scriptLines.append("/bin/sync")

        // 3) 自动恢复挂载阶段（写入已落盘，若恢复挂载失败仅输出提醒标记而不回滚成功结果）
        var expectedRemountPath: String? = nil
        if effectiveFuseMount != nil, let ntfs3gPath = env.ntfs3gPath, env.isReady {
            let remountMP = (effectiveFuseMount.flatMap { isSafeVolumesMountPoint($0) ? $0 : nil })
                ?? chooseAvailableMountPoint(baseName: safeVolName, forDevice: devPath)
            expectedRemountPath = remountMP
            let mountOpts = "volname=\(safeVolName),windows_names,big_writes,noatime,backend=\(remountTransport.rawValue)"
            scriptLines.append("""
            /bin/mkdir -p \(shellQuote(remountMP)) >/dev/null 2>&1 || true
            if ! \(shellQuote(ntfs3gPath)) \(shellQuote(devPath)) \(shellQuote(remountMP)) -o \(shellQuote(mountOpts)) >/dev/null 2>&1; then
                /bin/rmdir \(shellQuote(remountMP)) >/dev/null 2>&1 || true
                echo 'NTFSKIT_REMOUNT_WARN'
            fi
            """)
        } else if currentMountPath != nil {
            scriptLines.append("/usr/sbin/diskutil mount \(shellQuote(devPath)) >/dev/null 2>&1 || echo 'NTFSKIT_REMOUNT_WARN'")
        }

        let fullScript = scriptLines.joined(separator: "\n")
        let dynamicTimeout = max(600.0, Double(totalBytes) / (10.0 * 1024.0 * 1024.0) + 120.0)
        let startTime = Date()
        let res = runWithAdminPrivileges(fullScript, timeoutSeconds: dynamicTimeout)
        let elapsed = max(0.05, Date().timeIntervalSince(startTime))

        guard res.exitCode == 0 else {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if isUserCanceledAppleScriptError(errText) {
                throw FuseTError.userCanceled
            }
            throw FuseTError.commandFailed(
                errText.isEmpty
                    ? AppL10n.t(
                        zh: "高速直传写入失败，请确认硬盘未被占用且未处于 Windows 休眠状态。",
                        en: "Fast direct write failed. Make sure the drive is not in use and not in a Windows hibernated state."
                    )
                    : errText
            )
        }

        let remountWarned = res.stdout.contains("NTFSKIT_REMOUNT_WARN")
        let remountedURL: URL? = (!remountWarned && expectedRemountPath != nil)
            ? URL(fileURLWithPath: expectedRemountPath!)
            : nil
        let warningText: String? = remountWarned
            ? AppL10n.t(
                zh: "文件已安全写入硬盘，但自动恢复挂载未成功，可手动点击「挂载为可读写」。",
                en: "Files were safely written, but auto-remount did not succeed. Click Mount Read/Write manually."
            )
            : nil

        return FastDirectWriteResult(
            fileCount: plannedPairs.count,
            totalBytes: totalBytes,
            elapsedSeconds: elapsed,
            remountedURL: remountedURL,
            remountWarning: warningText,
            writtenNames: plannedPairs.map(\.destName)
        )
    }

    /// 挂载前强校验：必须是外接（Internal == false）的 NTFS 分区，彻底杜绝误触 Mac 内置系统盘
    private static func verifyExternalNTFSPartition(bsdName: String) throws {
        let info = runProcess("/usr/sbin/diskutil", arguments: ["info", "-plist", bsdName], timeoutSeconds: 8)
        guard info.exitCode == 0,
              let data = info.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "安全校验失败：无法读取磁盘 \(bsdName) 的元数据，已中止挂载。",
                    en: "Safety check failed: unable to read metadata for \(bsdName). Mount aborted."
                )
            )
        }

        if let isInternal = plist["Internal"] as? Bool, isInternal {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "安全拦截：\(bsdName) 属于 Mac 内置磁盘，禁止通过 NTFS 工具操作。",
                    en: "Safety block: \(bsdName) is an internal Mac disk and cannot be mounted by NTFS Kit Pro."
                )
            )
        }
        if let isWhole = plist["WholeDisk"] as? Bool, isWhole {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "安全拦截：\(bsdName) 是整盘设备而非分区，已中止操作。",
                    en: "Safety block: \(bsdName) is a whole-disk device rather than a partition. Operation aborted."
                )
            )
        }
        if let mp = plist["MountPoint"] as? String, (mp == "/" || mp.hasPrefix("/System")) {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "安全拦截：检测到系统挂载点 \(mp)，已拒绝操作。",
                    en: "Safety block: system mount point \(mp) detected. Operation denied."
                )
            )
        }

        let fsType = ((plist["FilesystemType"] as? String) ?? "").lowercased()
        let fsName = ((plist["FilesystemName"] as? String) ?? "").lowercased()
        let content = ((plist["Content"] as? String) ?? "").lowercased()
        let isNTFS = fsType.contains("ntfs") || fsName.contains("ntfs") || content.contains("ntfs")
        guard isNTFS else {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "安全拦截：\(bsdName) 不是 NTFS 分区（当前类型：\(content.isEmpty ? "未知" : content)），已拒绝挂载。",
                    en: "Safety block: \(bsdName) is not an NTFS partition (type: \(content.isEmpty ? "unknown" : content)). Mount denied."
                )
            )
        }
    }

    /// 安全卸载 FUSE-T 挂载的卷（先 sync 落盘，再安全 umount，并二次校验确实已卸载）
    public static func unmountFuseT(mountPoint: String) throws {
        guard isSafeVolumesMountPoint(mountPoint) else {
            throw FuseTError.invalidPath(
                AppL10n.t(
                    zh: "拒绝卸载非 /Volumes 下的路径：\(mountPoint)",
                    en: "Refused to unmount path outside /Volumes: \(mountPoint)"
                )
            )
        }

        // 卸载前记录该挂载点对应的 ntfs-3g PID，卸载后确保该进程完全退出释放 /dev/disk*，
        // 防止残留进程持有块设备在合盖休眠唤醒时触发 macOS IOMediaBSDClient 内核恐慌（CVE-2026-108982 同类隐患）。
        let targetPIDs = ntfs3gPIDs(forMountPoint: mountPoint)
        let pidList = targetPIDs.map(String.init).joined(separator: " ")
        let cleanupProcBlock: String
        if pidList.isEmpty {
            cleanupProcBlock = ""
        } else {
            cleanupProcBlock = """
            for pid in \(pidList); do
                for _ in 1 2 3 4 5; do
                    /bin/kill -0 "$pid" 2>/dev/null || break
                    /bin/sleep 0.2
                done
                if /bin/kill -0 "$pid" 2>/dev/null; then
                    /bin/kill -TERM "$pid" 2>/dev/null || true
                    for _ in 1 2 3 4 5; do
                        /bin/kill -0 "$pid" 2>/dev/null || break
                        /bin/sleep 0.2
                    done
                fi
            done
            """
        }

        // 卸载前先 sync 刷新连续读写产生的脏缓存，严禁使用 umount -f，并区分 umount 与 rmdir 结果
        let cmd = """
        /bin/sync
        if /sbin/umount \(shellQuote(mountPoint)); then
            \(cleanupProcBlock)
            /bin/rmdir \(shellQuote(mountPoint)) >/dev/null 2>&1 || true
        else
            exit 1
        fi
        """
        let res = runWithAdminPrivileges(cmd)
        guard res.exitCode == 0 else {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if isUserCanceledAppleScriptError(errText) {
                throw FuseTError.userCanceled
            }
            throw FuseTError.commandFailed(
                errText.isEmpty
                    ? AppL10n.t(
                        zh: "卸载失败，请确认访达或其他程序没有正在占用该硬盘上的文件。",
                        en: "Unmount failed. Please make sure Finder or other apps are not using files on this drive."
                    )
                    : errText
            )
        }

        // 二次确认：检查 /sbin/mount 输出，确保该路径确实已经脱离挂载表后再提示用户可拔盘
        let mountOutput = runProcess("/sbin/mount", arguments: [], timeoutSeconds: 8).stdout
        let marker = " on \(mountPoint) ("
        if mountOutput.contains(marker) {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "卸载后检测到 \(mountPoint) 仍处于挂载状态，请勿拔出硬盘并关闭占用程序后重试。",
                    en: "\(mountPoint) is still mounted after unmount. Do not unplug the drive—close any apps using it and try again."
                )
            )
        }
    }

    /// 清理热拔后残留的僵尸 FUSE-T 挂载点：仅在确认底层物理设备已断开或挂载点已失效时允许强制脱离，绝不对正常在线硬盘使用强制卸载
    public static func cleanupStaleFuseTMount(mountPoint: String, bsdName: String?) throws {
        guard isSafeVolumesMountPoint(mountPoint) else {
            throw FuseTError.invalidPath(
                AppL10n.t(
                    zh: "拒绝清理非 /Volumes 下的路径：\(mountPoint)",
                    en: "Refused to clean up path outside /Volumes: \(mountPoint)"
                )
            )
        }

        let fm = FileManager.default
        let deviceStillExists: Bool
        if let bsd = bsdName, !bsd.isEmpty {
            let safeBSD = sanitizeBSDName(bsd)
            deviceStillExists = !safeBSD.isEmpty && fm.fileExists(atPath: "/dev/\(safeBSD)")
        } else {
            deviceStillExists = false
        }
        let mountStillReadable = (try? fm.contentsOfDirectory(atPath: mountPoint)) != nil

        // 安全防线：若底层设备仍在线且目录正常可读，拒绝强制清理，要求走正常 Safe Unmount
        if deviceStillExists && mountStillReadable {
            throw FuseTError.commandFailed(
                AppL10n.t(
                    zh: "检测到该硬盘仍正常连接中，请使用「安全卸载」而非强制清理。",
                    en: "This drive is still connected and readable. Please use Safe Unmount instead of stale cleanup."
                )
            )
        }

        // 先尝试正常 umount，若已死锁再针对该僵尸挂载点执行 diskutil unmount force / umount -f，并清理空目录
        let cmd = """
        if ! /sbin/umount \(shellQuote(mountPoint)) >/dev/null 2>&1; then
            /usr/sbin/diskutil unmount force \(shellQuote(mountPoint)) >/dev/null 2>&1 || /sbin/umount -f \(shellQuote(mountPoint)) || exit 1
        fi
        /bin/rmdir \(shellQuote(mountPoint)) >/dev/null 2>&1 || true
        """
        let res = runWithAdminPrivileges(cmd)
        guard res.exitCode == 0 else {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if isUserCanceledAppleScriptError(errText) {
                throw FuseTError.userCanceled
            }
            throw FuseTError.commandFailed(
                errText.isEmpty
                    ? AppL10n.t(
                        zh: "清理残留挂载点失败，请关闭访达窗口后重试，或重启 Mac 自动释放。",
                        en: "Failed to clean up stale mount point. Close any Finder windows and try again, or restart your Mac."
                    )
                    : errText
            )
        }
    }

    /// 根据底层错误信息提供中英文操作建议
    public static func recoverySuggestion(for errorMessage: String) -> String? {
        let lower = errorMessage.lowercased()
        // 优先识别 macOS TCC 权限拦截：ntfs-3g 在遇到 EPERM (Operation not permitted) 时会误报 exit 14 的 Windows 休眠文案
        if lower.contains("operation not permitted") || lower.contains("permission denied") || lower.contains("完全磁盘访问") || lower.contains("full disk access") {
            return AppL10n.t(
                zh: "原因：macOS 拦截了对原始磁盘设备的读写权限（并非硬盘损坏或 Windows 休眠）。请前往「系统设置 → 隐私与安全性 → 完全磁盘访问权限」，添加并开启 NTFS Kit Pro（以及终端/Terminal），然后退出并重新打开 App 即可正常挂载。",
                en: "Cause: macOS blocked raw block-device access (not drive corruption or Windows hibernation). Go to System Settings → Privacy & Security → Full Disk Access, add and enable NTFS Kit Pro, then relaunch the app and try again."
            )
        }
        if lower.contains("hibernat") || lower.contains("unsafe state") || lower.contains("fast restart") {
            return AppL10n.t(
                zh: "建议：该硬盘在 Windows 中启用了「快速启动」或休眠，请先插回 Windows 电脑执行完整「重启/关机」后再接入 Mac（切勿强行写入以免损坏数据）。",
                en: "Tip: This drive is in a Windows hibernated/Fast Startup state. Reconnect it to Windows, perform a full shutdown/restart, and then reconnect to Mac."
            )
        }
        if lower.contains("resource busy") || lower.contains("in use") || lower.contains("占用") {
            return AppL10n.t(
                zh: "建议：请关闭正在访问该硬盘的访达窗口、终端或其他应用，然后重试。",
                en: "Tip: Close any Finder windows, Terminal sessions, or apps accessing this drive, then try again."
            )
        }
        if lower.contains("input/output error") || lower.contains("i/o") || lower.contains("超时") || lower.contains("timed out") {
            return AppL10n.t(
                zh: "建议：请检查 USB 数据线与供电是否稳定，避免通过无供电拓展坞连续读写大容量硬盘。",
                en: "Tip: Check your USB cable and power supply. Avoid unpowered hubs during continuous read/write transfers."
            )
        }
        if lower.contains("no space") || lower.contains("空间不足") {
            return AppL10n.t(
                zh: "建议：请清理目标磁盘空间，确保留有足够余量后再重新写入。",
                en: "Tip: Free up space on the destination volume and try again."
            )
        }
        return nil
    }

    // MARK: - Helpers

    private static func isUserCanceledAppleScriptError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("user canceled") || lower.contains("(-128)") || lower.contains("用户已取消")
    }

    /// 严格校验路径位于 /Volumes/<单级目录名> 且不含路径穿越
    public static func isSafeVolumesMountPoint(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized.hasPrefix("/Volumes/"), standardized.count > "/Volumes/".count else {
            return false
        }
        let remainder = String(standardized.dropFirst("/Volumes/".count))
        return !remainder.isEmpty && !remainder.contains("/") && remainder != "." && remainder != ".."
    }

    private static func chooseAvailableMountPoint(baseName: String, forDevice devPath: String) -> String {
        let fm = FileManager.default
        let primary = "/Volumes/\(baseName)"
        if !fm.fileExists(atPath: primary) {
            return primary
        }
        // 若 primary 正是由当前即将卸载的同一个 devPath 占用（如 macOS 默认只读挂载），卸载后会被释放，可直接复用原路径
        let mountTable = runProcess("/sbin/mount", arguments: [], timeoutSeconds: 5).stdout
        if mountTable.contains("\(devPath) on \(primary) (") {
            return primary
        }
        // 如果目录存在但为空，可复用
        if let contents = try? fm.contentsOfDirectory(atPath: primary), contents.isEmpty {
            return primary
        }
        for idx in 2...20 {
            let candidate = "/Volumes/\(baseName)_\(idx)"
            if !fm.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return "/Volumes/\(baseName)_\(Int(Date().timeIntervalSince1970))"
    }

    private static func sanitizeBSDName(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/dev/", with: "")
        let allowed = CharacterSet.alphanumerics
        guard cleaned.hasPrefix("disk"),
              cleaned.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return ""
        }
        return cleaned
    }

    private static func sanitizeVolumeName(_ raw: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:,;\"'`$\\*?<>|\n\r\t")
        let filtered = raw.unicodeScalars.map { disallowed.contains($0) ? "_" : Character($0) }
        let trimmed = String(filtered).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "NTFS_Drive"
        }
        return String(trimmed.prefix(64))
    }

    private static func sanitizeNTFSFileName(_ raw: String) -> String {
        let disallowed = CharacterSet(charactersIn: "\\/:*?\"<>|\n\r\t")
        let filtered = raw.unicodeScalars.map { disallowed.contains($0) ? "_" : Character($0) }
        let trimmed = String(filtered).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "file_\(Int(Date().timeIntervalSince1970))"
        }
        return trimmed
    }

    private static func resolveUniqueNTFSName(_ desired: String, existingLowercased: inout Set<String>) -> String {
        if !existingLowercased.contains(desired.lowercased()) {
            existingLowercased.insert(desired.lowercased())
            return desired
        }
        let url = URL(fileURLWithPath: desired)
        let ext = url.pathExtension
        let stem = ext.isEmpty ? desired : url.deletingPathExtension().lastPathComponent
        for idx in 2...999 {
            let candidate = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
            if !existingLowercased.contains(candidate.lowercased()) {
                existingLowercased.insert(candidate.lowercased())
                return candidate
            }
        }
        let fallback = ext.isEmpty
            ? "\(stem)_\(Int(Date().timeIntervalSince1970))"
            : "\(stem)_\(Int(Date().timeIntervalSince1970)).\(ext)"
        existingLowercased.insert(fallback.lowercased())
        return fallback
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runWithAdminPrivileges(
        _ shellCommand: String,
        timeoutSeconds: TimeInterval = 120
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        // 在 AppleScript 字符串中使用 \n 保留真实换行，避免把 then/else 后的换行错误替换成 "; " 导致 /bin/sh 语法错误
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
        let appleScript = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
        return runProcess("/usr/bin/osascript", arguments: ["-e", appleScript], timeoutSeconds: timeoutSeconds)
    }

    /// 安全子进程执行器：并发排空 stdout/stderr 管道（防止 >64KB 缓冲区死锁），并支持超时保护
    private static func runProcess(
        _ executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        // 并发读取 stdout 与 stderr，防止管道写满导致子进程与父进程双向死锁
        let group = DispatchGroup()
        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        // 超时保护：避免外部硬盘挂死拖垮 App
        let waitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            waitSemaphore.signal()
        }

        let waitResult = waitSemaphore.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            process.terminate()
            _ = waitSemaphore.wait(timeout: .now() + 2)
            _ = group.wait(timeout: .now() + 2)
            return (
                -2,
                "",
                AppL10n.t(
                    zh: "命令执行超时（\(Int(timeoutSeconds)) 秒）",
                    en: "Command timed out after \(Int(timeoutSeconds)) seconds"
                )
            )
        }

        _ = group.wait(timeout: .now() + 5)
        return (
            process.terminationStatus,
            String(data: outBox.data, encoding: .utf8) ?? "",
            String(data: errBox.data, encoding: .utf8) ?? ""
        )
    }
}
