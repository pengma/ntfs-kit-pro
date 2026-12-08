import SwiftUI

struct ContentView: View {
    @ObservedObject var monitor: DiskMonitor

    var body: some View {
        let _ = monitor.appLanguage
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            if !monitor.fuseStatus.isReady || monitor.selectedTransport == .fskit || monitor.selectedTransport == .smb {
                fuseBackendBanner
            }
            volumeListSection
            if let message = monitor.lastActionMessage {
                HStack(spacing: 8) {
                    if monitor.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.top, 4)
            }
        }
        .padding(20)
        .frame(minWidth: 780, minHeight: 460)
        .sheet(isPresented: $monitor.isSettingsPresented) {
            AppSettingsView(monitor: monitor, showDoneButton: true)
        }
        .alert(item: $monitor.activeErrorAlert) { alertItem in
            let fullMessage: String
            if let suggestion = alertItem.suggestion, !suggestion.isEmpty {
                fullMessage = "\(alertItem.message)\n\n\(suggestion)"
            } else {
                fullMessage = alertItem.message
            }
            if let stalePath = alertItem.staleMountPointToCleanup {
                return Alert(
                    title: Text(alertItem.title),
                    message: Text(fullMessage),
                    primaryButton: .destructive(Text(AppL10n.t(zh: "立即清理残留挂载", en: "Clean Up Now"))) {
                        monitor.cleanupStaleMount(mountPoint: stalePath)
                    },
                    secondaryButton: .cancel(Text(AppL10n.t(zh: "稍后", en: "Later")))
                )
            }
            if alertItem.offerFullDiskAccessSettings {
                return Alert(
                    title: Text(alertItem.title),
                    message: Text(fullMessage),
                    primaryButton: .default(Text(AppL10n.t(zh: "打开完全磁盘访问权限", en: "Open Full Disk Access"))) {
                        monitor.openFullDiskAccessSettings()
                    },
                    secondaryButton: .cancel(Text(AppL10n.t(zh: "关闭", en: "Close")))
                )
            }
            return Alert(
                title: Text(alertItem.title),
                message: Text(fullMessage),
                dismissButton: .default(Text(AppL10n.t(zh: "确定", en: "OK")))
            )
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(AppL10n.t(zh: "外接 NTFS 硬盘", en: "External NTFS Drives"))
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 5) {
                Circle()
                    .fill(monitor.fuseStatus.isReady ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(monitor.fuseStatus.isReady
                     ? AppL10n.t(zh: "读写就绪", en: "Ready")
                     : AppL10n.t(zh: "待安装驱动", en: "Setup Needed"))
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                (monitor.fuseStatus.isReady ? Color.green : Color.orange).opacity(0.14),
                in: Capsule()
            )
            .foregroundStyle(monitor.fuseStatus.isReady ? .green : .orange)
            .help(monitor.fuseStatus.summary)

            Spacer()
            Picker(AppL10n.t(zh: "后端", en: "Backend"), selection: $monitor.selectedTransport) {
                ForEach(FuseTTransport.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(monitor.isBusy)

            Button {
                monitor.refresh(userInitiated: true)
            } label: {
                Label(AppL10n.t(zh: "刷新", en: "Refresh"), systemImage: "arrow.clockwise")
            }
            .disabled(monitor.isBusy)

            Button {
                monitor.isSettingsPresented = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help(AppL10n.t(zh: "设置", en: "Settings"))
        }
    }

    private var fuseBackendBanner: some View {
        let isSMBWarning = monitor.fuseStatus.isReady && monitor.selectedTransport == .smb
        return HStack(spacing: 12) {
            Image(systemName: (!monitor.fuseStatus.isReady || isSMBWarning) ? "exclamationmark.triangle.fill" : "puzzlepiece.extension")
                .foregroundStyle((!monitor.fuseStatus.isReady || isSMBWarning) ? Color.orange : Color.secondary)
            Text(!monitor.fuseStatus.isReady
                 ? monitor.fuseStatus.summary
                 : (isSMBWarning
                    ? AppL10n.t(zh: "注意：macOS 系统自带 smbfs 客户端在部分版本下写入可能触发内核重启，建议切换回 NFSv4（推荐 · 稳定）。", en: "Warning: Apple's smbfs client can trigger a kernel panic on some macOS versions during writes. Switching to NFSv4 is recommended.")
                    : AppL10n.t(zh: "使用 FSKit 后端需在「系统设置」中启用文件系统扩展。", en: "Using the FSKit backend requires enabling the File System Extension in System Settings.")))
                .font(.callout)
                .lineLimit(3)
            Spacer()
            if !monitor.fuseStatus.isReady {
                Button(AppL10n.t(zh: "复制一键安装命令", en: "Copy Setup Command")) {
                    monitor.copyInstallCommand()
                }
                .buttonStyle(.borderedProminent)
            } else if isSMBWarning {
                Button(AppL10n.t(zh: "切回 NFSv4", en: "Use NFSv4")) {
                    monitor.selectedTransport = .nfs
                }
                .buttonStyle(.borderedProminent)
            } else if monitor.selectedTransport == .fskit {
                Button(AppL10n.t(zh: "系统扩展设置", en: "Extension Settings")) {
                    monitor.openFileSystemExtensionsSettings()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var volumeListSection: some View {
        if monitor.volumes.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.questionmark")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text(AppL10n.t(zh: "未检测到 NTFS 外接硬盘", en: "No External NTFS Drives Detected"))
                    .font(.headline)
                Text(AppL10n.t(
                    zh: "插入 NTFS 格式的移动硬盘或 U 盘后，这里会自动识别；点击「挂载为可读写」即可向硬盘写入文件。",
                    en: "Connect an NTFS external drive or USB stick to detect it automatically. Click \"Mount Read/Write\" to enable writing."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(monitor.volumes) { volume in
                        VolumeCardView(volume: volume, monitor: monitor)
                    }
                }
            }
        }
    }
}

struct AppSettingsView: View {
    @ObservedObject var monitor: DiskMonitor
    var showDoneButton: Bool = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = monitor.appLanguage
        VStack(alignment: .leading, spacing: 16) {
            Text(AppL10n.t(zh: "偏好设置", en: "Settings"))
                .font(.title3.bold())

            Form {
                Picker(AppL10n.t(zh: "显示语言", en: "Language"), selection: $monitor.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.menu)

                Picker(AppL10n.t(zh: "默认挂载后端", en: "Default Mount Backend"), selection: $monitor.selectedTransport) {
                    ForEach(FuseTTransport.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
            }
            .formStyle(.grouped)

            HStack {
                Text(AppL10n.t(
                    zh: "首次读写 NTFS 需授予「完全磁盘访问权限」",
                    en: "Full Disk Access is required for NTFS read/write"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button(AppL10n.t(zh: "打开权限设置", en: "Open Settings")) {
                    monitor.openFullDiskAccessSettings()
                }
                .controlSize(.small)
            }

            Text(AppL10n.t(
                zh: "默认跟随 macOS 系统语言（支持简体中文与英文），语言与后端选择会自动保存。",
                en: "Follows macOS system language by default (Chinese & English). Preferences are saved automatically."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack {
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
                Text(AppL10n.t(
                    zh: "版本 \(version) · 开发者 Mark Ma",
                    en: "Version \(version) · Developer: Mark Ma"
                ))
                .font(.caption)
                .foregroundStyle(.tertiary)
                Spacer()
                if showDoneButton {
                    Button(AppL10n.t(zh: "完成", en: "Done")) {
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

private struct VolumeCardView: View {
    let volume: NTFSVolumeInfo
    @ObservedObject var monitor: DiskMonitor

    var body: some View {
        let _ = monitor.appLanguage
        let badgeColor: Color = volume.isStale ? .red : (volume.isReadOnly ? .orange : .green)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: volume.isStale ? "externaldrive.badge.exclamationmark" : "externaldrive.fill")
                    .font(.title2)
                    .foregroundStyle(badgeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(volume.volumeName)
                        .font(.headline)
                    Text("\(volume.bsdName.map { "/dev/\($0) · " } ?? "")\(volume.busProtocol) · \(volume.filesystemType)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(volume.statusLabel)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        badgeColor.opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(badgeColor)
            }

            if volume.isStale {
                Text(AppL10n.t(
                    zh: "检测到硬盘未安全卸载即被拔出，请清理残留挂载点后再重新插入使用。",
                    en: "Drive was unplugged without Safe Unmount. Clean up the stale mount point before reconnecting."
                ))
                .font(.caption)
                .foregroundStyle(.red)
            } else if volume.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: volume.usedFraction)
                    HStack {
                        Text(AppL10n.t(
                            zh: "已用 \(ByteCountFormatter.string(fromByteCount: volume.usedBytes, countStyle: .file))",
                            en: "Used \(ByteCountFormatter.string(fromByteCount: volume.usedBytes, countStyle: .file))"
                        ))
                        Spacer()
                        Text(AppL10n.t(
                            zh: "可用 \(ByteCountFormatter.string(fromByteCount: volume.freeBytes, countStyle: .file)) / 总计 \(ByteCountFormatter.string(fromByteCount: volume.totalBytes, countStyle: .file))",
                            en: "Free \(ByteCountFormatter.string(fromByteCount: volume.freeBytes, countStyle: .file)) / Total \(ByteCountFormatter.string(fromByteCount: volume.totalBytes, countStyle: .file))"
                        ))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if volume.isStale {
                    Button(AppL10n.t(zh: "清理残留挂载", en: "Clean Up Stale Mount")) {
                        monitor.cleanupStaleMount(volume)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(monitor.isBusy)
                    Spacer()
                } else {
                    if volume.isReadOnly || !volume.isMounted {
                        Button(AppL10n.t(zh: "挂载为可读写", en: "Mount Read/Write")) {
                            monitor.mountReadWrite(volume)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(monitor.isBusy || !monitor.fuseStatus.isReady || volume.bsdName == nil)
                    }

                    if volume.isMounted {
                        Button(AppL10n.t(zh: "在访达中打开", en: "Open in Finder")) {
                            monitor.openInFinder(volume)
                        }
                        Button(AppL10n.t(zh: "拷入 Mac…", en: "Copy to Mac…")) {
                            monitor.copyFileFromVolumeToMac(volume)
                        }
                        .disabled(monitor.isBusy)
                        Button(AppL10n.t(zh: "写入硬盘…", en: "Write to Drive…")) {
                            monitor.copyFileFromMacToVolume(volume)
                        }
                        .disabled(volume.isReadOnly || monitor.isBusy)
                    }

                    if monitor.fuseStatus.hasFastDirectWrite && volume.bsdName != nil {
                        Button {
                            monitor.fastDirectWriteToVolume(volume)
                        } label: {
                            Label(AppL10n.t(zh: "高速直传…", en: "Fast Write…"), systemImage: "bolt.fill")
                        }
                        .disabled(monitor.isBusy)
                        .help(AppL10n.t(
                            zh: "绕过访达与 NFSv4，通过 ntfscp 直写硬盘根目录（大文件速度更快；传输期间会短暂卸载并自动恢复挂载）",
                            en: "Bypasses Finder and NFSv4 via ntfscp for faster large-file writes (temporarily unmounts and remounts automatically)"
                        ))
                    }

                    Spacer()

                    if volume.isMounted {
                        Button(volume.isFuseTMount
                               ? AppL10n.t(zh: "安全卸载", en: "Safe Unmount")
                               : AppL10n.t(zh: "安全推出", en: "Eject")) {
                            monitor.eject(volume)
                        }
                        .disabled(monitor.isBusy)
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(volume.isStale ? Color.red.opacity(0.4) : Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }
}
