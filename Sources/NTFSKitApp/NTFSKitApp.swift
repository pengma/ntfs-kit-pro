import SwiftUI

@main
struct NTFSKitProtoApp: App {
    @StateObject private var monitor = DiskMonitor()

    var body: some Scene {
        WindowGroup("NTFS Kit Pro") {
            ContentView(monitor: monitor)
        }
        .defaultSize(width: 640, height: 480)

        MenuBarExtra("NTFS Kit Pro", systemImage: "externaldrive.fill") {
            if !monitor.fuseStatus.isReady {
                Button("复制 FUSE-T + ntfs-3g 安装命令") {
                    monitor.copyInstallCommand()
                }
                Divider()
            }
            if monitor.volumes.isEmpty {
                Text("未检测到 NTFS 硬盘")
            } else {
                ForEach(monitor.volumes) { vol in
                    Menu("\(vol.volumeName)（\(vol.statusLabel)）") {
                        if vol.isReadOnly || !vol.isMounted {
                            Button("挂载为可读写 (FUSE-T)") { monitor.mountReadWrite(vol) }
                                .disabled(!monitor.fuseStatus.isReady || vol.bsdName == nil)
                        }
                        if vol.isMounted {
                            Button("在访达中打开") { monitor.openInFinder(vol) }
                            Button("拷入 Mac…") { monitor.copyFileFromVolumeToMac(vol) }
                            Button("写入硬盘…") { monitor.copyFileFromMacToVolume(vol) }
                                .disabled(vol.isReadOnly)
                            Divider()
                            Button(vol.isFuseTMount ? "安全卸载" : "安全推出") { monitor.eject(vol) }
                        }
                    }
                }
            }
            Divider()
            Button("刷新列表") { monitor.refresh() }
            Divider()
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
    }
}
