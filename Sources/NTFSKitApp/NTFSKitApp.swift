import SwiftUI

@main
struct NTFSKitProtoApp: App {
    @StateObject private var monitor = DiskMonitor()

    var body: some Scene {
        WindowGroup("NTFS Kit Pro") {
            ContentView(monitor: monitor)
        }
        .defaultSize(width: 800, height: 480)

        Settings {
            AppSettingsView(monitor: monitor, showDoneButton: false)
        }

        MenuBarExtra("NTFS Kit Pro", systemImage: "externaldrive.fill") {
            let _ = monitor.appLanguage
            if monitor.isBusy {
                Text(AppL10n.t(zh: "正在执行读写或卸载，请勿退出…", en: "Transfer or unmount in progress…"))
                Divider()
            }
            if !monitor.fuseStatus.isReady {
                Button(AppL10n.t(zh: "复制 FUSE-T + ntfs-3g 安装命令", en: "Copy FUSE-T + ntfs-3g Setup Command")) {
                    monitor.copyInstallCommand()
                }
                Divider()
            }
            if monitor.volumes.isEmpty {
                Text(AppL10n.t(zh: "未检测到 NTFS 硬盘", en: "No NTFS Drives Detected"))
            } else {
                ForEach(monitor.volumes) { vol in
                    Menu("\(vol.volumeName) (\(vol.statusLabel))") {
                        if vol.isStale {
                            Button(AppL10n.t(zh: "清理残留挂载", en: "Clean Up Stale Mount")) {
                                monitor.cleanupStaleMount(vol)
                            }
                            .disabled(monitor.isBusy)
                        } else {
                            if vol.isReadOnly || !vol.isMounted {
                                Button(AppL10n.t(zh: "挂载为可读写 (FUSE-T)", en: "Mount Read/Write (FUSE-T)")) {
                                    monitor.mountReadWrite(vol)
                                }
                                .disabled(monitor.isBusy || !monitor.fuseStatus.isReady || vol.bsdName == nil)
                            }
                            if monitor.fuseStatus.hasFastDirectWrite && vol.bsdName != nil {
                                Button(AppL10n.t(zh: "高速直传写入…", en: "Fast Direct Write…")) {
                                    monitor.fastDirectWriteToVolume(vol)
                                }
                                .disabled(monitor.isBusy)
                            }
                            if vol.isMounted {
                                Button(AppL10n.t(zh: "在访达中打开", en: "Open in Finder")) { monitor.openInFinder(vol) }
                                Button(AppL10n.t(zh: "拷入 Mac…", en: "Copy to Mac…")) { monitor.copyFileFromVolumeToMac(vol) }
                                    .disabled(monitor.isBusy)
                                Button(AppL10n.t(zh: "写入硬盘…", en: "Write to Drive…")) { monitor.copyFileFromMacToVolume(vol) }
                                    .disabled(monitor.isBusy || vol.isReadOnly)
                                Divider()
                                Button(vol.isFuseTMount
                                       ? AppL10n.t(zh: "安全卸载", en: "Safe Unmount")
                                       : AppL10n.t(zh: "安全推出", en: "Eject")) {
                                    monitor.eject(vol)
                                }
                                .disabled(monitor.isBusy)
                            }
                        }
                    }
                }
            }
            Divider()
            Menu(AppL10n.t(zh: "语言 / Language", en: "Language / 语言")) {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        monitor.appLanguage = lang
                    } label: {
                        if monitor.appLanguage == lang {
                            Text("✓ \(lang.displayName)")
                        } else {
                            Text(lang.displayName)
                        }
                    }
                }
            }
            Button(AppL10n.t(zh: "刷新列表", en: "Refresh")) { monitor.refresh(userInitiated: true) }
                .disabled(monitor.isBusy)
            Divider()
            Button(AppL10n.t(zh: "退出", en: "Quit")) { NSApplication.shared.terminate(nil) }
                .disabled(monitor.isBusy)
        }
    }
}
