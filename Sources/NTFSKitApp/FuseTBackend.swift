import Foundation

public enum FuseTTransport: String, CaseIterable, Identifiable, Sendable {
    case smb = "smb"
    case nfs = "nfs"
    case fskit = "fskit"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smb: return "SMB（推荐 · 速度快）"
        case .nfs: return "NFSv4（兼容）"
        case .fskit: return "FUSE-T FSKit"
        }
    }
}

public struct FuseTEnvironmentStatus: Equatable, Sendable {
    public let hasFuseTLib: Bool
    public let ntfs3gPath: String?
    public let ntfs3gLinkedToFuseT: Bool
    public let fuseTAppInstalled: Bool

    public var isReady: Bool {
        hasFuseTLib && ntfs3gPath != nil && ntfs3gLinkedToFuseT
    }

    public var summary: String {
        if isReady {
            return "FUSE-T + ntfs-3g 已就绪（免 Apple 开发者账号即可读写 NTFS）"
        }
        if !hasFuseTLib {
            return "未检测到 FUSE-T，请先运行一键安装脚本安装 FUSE-T 与 ntfs-3g"
        }
        guard ntfs3gPath != nil else {
            return "已安装 FUSE-T，但未检测到 ntfs-3g，请运行安装脚本编译安装"
        }
        return "检测到 ntfs-3g，但它未链接到 libfuse-t（可能是 macFUSE 版本），请运行安装脚本重新编译"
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

public enum FuseTError: LocalizedError {
    case dependencyMissing(String)
    case invalidPath(String)
    case commandFailed(String)
    case mountVerificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .dependencyMissing(let msg): return msg
        case .invalidPath(let msg): return msg
        case .commandFailed(let msg): return msg
        case .mountVerificationFailed(let msg): return msg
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

    public static func inspectEnvironment() -> FuseTEnvironmentStatus {
        let fm = FileManager.default
        let libEntries = (try? fm.contentsOfDirectory(atPath: "/usr/local/lib")) ?? []
        let hasFuseTLib = libEntries.contains { $0.hasPrefix("libfuse-t") && $0.hasSuffix(".dylib") }
        let fuseTAppInstalled = fm.fileExists(atPath: "/Applications/fuse-t.app")

        let ntfs3gPath = ntfs3gCandidates.first { fm.isExecutableFile(atPath: $0) }
        var linkedToFuseT = false
        if let path = ntfs3gPath {
            let output = runProcess("/usr/bin/otool", arguments: ["-L", path], timeoutSeconds: 8).stdout
            linkedToFuseT = output.contains("libfuse-t")
        }

        return FuseTEnvironmentStatus(
            hasFuseTLib: hasFuseTLib,
            ntfs3gPath: ntfs3gPath,
            ntfs3gLinkedToFuseT: linkedToFuseT,
            fuseTAppInstalled: fuseTAppInstalled
        )
    }

    /// 解析 `/sbin/mount` 中由 fuse-t 挂载的卷（SMB / NFS / FSKit）
    public static func detectActiveFuseTMounts() -> [ActiveFuseTMount] {
        let output = runProcess("/sbin/mount", arguments: [], timeoutSeconds: 8).stdout
        var results: [ActiveFuseTMount] = []

        for rawLine in output.split(separator: "\n") {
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

    /// 使用 `diskutil list -plist` 发现所有外接 NTFS 分区（包含当前未挂载的分区）
    public static func discoverNTFSPartitions() -> [DiskutilPartition] {
        let res = runProcess("/usr/sbin/diskutil", arguments: ["list", "-plist", "external"], timeoutSeconds: 10)
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return [] }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let disks = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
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
                    if let infoData = info.stdout.data(using: .utf8),
                       let infoPlist = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] {
                        let fsType = ((infoPlist["FilesystemType"] as? String) ?? "").lowercased()
                        let fsName = ((infoPlist["FilesystemName"] as? String) ?? "").lowercased()
                        if !fsType.contains("ntfs") && !fsName.contains("ntfs") {
                            continue
                        }
                    } else {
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
            throw FuseTError.commandFailed("无效的磁盘设备标识符：\(bsdName)")
        }

        let safeVolName = sanitizeVolumeName(volumeName.isEmpty ? safeBSD : volumeName)
        let mountPath = chooseAvailableMountPoint(baseName: safeVolName)
        guard isSafeVolumesMountPoint(mountPath) else {
            throw FuseTError.invalidPath("不安全的挂载路径：\(mountPath)")
        }
        let devPath = "/dev/\(safeBSD)"

        // 构建安全的管理员提权命令：
        // 1) 不使用强制卸载，若原只读卷仍被占用则直接中止并报错；
        // 2) 创建挂载目录并调用 ntfs-3g。
        let mountOpts = "volname=\(safeVolName),auto_xattr,noappledouble,backend=\(transport.rawValue)"
        let scriptCommand = """
        if /sbin/mount | /usr/bin/grep -Fq \(shellQuote(devPath + " on ")); then
            /usr/sbin/diskutil unmount \(shellQuote(devPath)) || exit 1
        fi
        /bin/mkdir -p \(shellQuote(mountPath)) || exit 1
        \(shellQuote(ntfs3gPath)) \(shellQuote(devPath)) \(shellQuote(mountPath)) -o \(shellQuote(mountOpts))
        """

        let result = runWithAdminPrivileges(scriptCommand)
        guard result.exitCode == 0 else {
            let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw FuseTError.commandFailed(errText.isEmpty ? "管理员授权取消或挂载失败（请确认硬盘未被占用或处于 Windows 休眠状态）" : errText)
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
            throw FuseTError.mountVerificationFailed("挂载命令已返回，但目录 \(mountPath) 暂不可访问，请检查硬盘是否处于 Windows 休眠状态。")
        }

        return URL(fileURLWithPath: mountPath)
    }

    /// 安全卸载 FUSE-T 挂载的卷（严格校验 /Volumes 路径，绝不吞掉 umount 失败状态）
    public static func unmountFuseT(mountPoint: String) throws {
        guard isSafeVolumesMountPoint(mountPoint) else {
            throw FuseTError.invalidPath("拒绝卸载非 /Volumes 下的路径：\(mountPoint)")
        }

        // 严格区分 umount 失败与 rmdir 清理，防止 umount 失败被 `|| true` 掩盖
        let cmd = """
        if /sbin/umount \(shellQuote(mountPoint)); then
            /bin/rmdir \(shellQuote(mountPoint)) >/dev/null 2>&1 || true
        else
            exit 1
        fi
        """
        let res = runWithAdminPrivileges(cmd)
        guard res.exitCode == 0 else {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw FuseTError.commandFailed(errText.isEmpty ? "卸载失败，请确认访达或其他程序没有正在占用该硬盘上的文件。" : errText)
        }
    }

    // MARK: - Helpers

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

    private static func chooseAvailableMountPoint(baseName: String) -> String {
        let fm = FileManager.default
        let primary = "/Volumes/\(baseName)"
        if !fm.fileExists(atPath: primary) {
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

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runWithAdminPrivileges(_ shellCommand: String) -> (exitCode: Int32, stdout: String, stderr: String) {
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "; ")
        let appleScript = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
        return runProcess("/usr/bin/osascript", arguments: ["-e", appleScript], timeoutSeconds: 120)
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
            return (-2, "", "命令执行超时（\(Int(timeoutSeconds)) 秒）")
        }

        _ = group.wait(timeout: .now() + 5)
        return (
            process.terminationStatus,
            String(data: outBox.data, encoding: .utf8) ?? "",
            String(data: errBox.data, encoding: .utf8) ?? ""
        )
    }
}
