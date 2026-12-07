import SwiftUI

struct ContentView: View {
    @ObservedObject var monitor: DiskMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection
            fuseBackendBanner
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
        .frame(minWidth: 620, minHeight: 450)
    }

    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("NTFS Kit Pro")
                    .font(.title2.bold())
                Text("FUSE-T + ntfs-3g 本地读写后端 · 兼容 macOS 27")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("后端", selection: $monitor.selectedTransport) {
                ForEach(FuseTTransport.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 170)

            Button {
                monitor.refresh()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .disabled(monitor.isBusy)
        }
    }

    private var fuseBackendBanner: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(monitor.fuseStatus.isReady ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            Text(monitor.fuseStatus.summary)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if !monitor.fuseStatus.isReady {
                Button("复制一键安装命令") {
                    monitor.copyInstallCommand()
                }
                .buttonStyle(.borderedProminent)
            } else if monitor.selectedTransport == .fskit {
                Button("系统扩展设置") {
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
                Text("未检测到 NTFS 外接硬盘")
                    .font(.headline)
                Text("插入 NTFS 格式的移动硬盘或 U 盘后，这里会自动识别；点击「挂载为可读写」即可向硬盘写入文件。")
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

private struct VolumeCardView: View {
    let volume: NTFSVolumeInfo
    @ObservedObject var monitor: DiskMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "externaldrive.fill")
                    .font(.title2)
                    .foregroundStyle(volume.isReadOnly ? .orange : .green)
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
                        (volume.isReadOnly ? Color.orange : Color.green).opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(volume.isReadOnly ? .orange : .green)
            }

            if volume.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: volume.usedFraction)
                    HStack {
                        Text("已用 \(ByteCountFormatter.string(fromByteCount: volume.usedBytes, countStyle: .file))")
                        Spacer()
                        Text("可用 \(ByteCountFormatter.string(fromByteCount: volume.freeBytes, countStyle: .file)) / 总计 \(ByteCountFormatter.string(fromByteCount: volume.totalBytes, countStyle: .file))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if volume.isReadOnly || !volume.isMounted {
                    Button("挂载为可读写") {
                        monitor.mountReadWrite(volume)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(monitor.isBusy || !monitor.fuseStatus.isReady || volume.bsdName == nil)
                }

                if volume.isMounted {
                    Button("在访达中打开") {
                        monitor.openInFinder(volume)
                    }
                    Button("拷入 Mac…") {
                        monitor.copyFileFromVolumeToMac(volume)
                    }
                    Button("写入硬盘…") {
                        monitor.copyFileFromMacToVolume(volume)
                    }
                    .disabled(volume.isReadOnly || monitor.isBusy)
                }

                Spacer()

                if volume.isMounted {
                    Button(volume.isFuseTMount ? "安全卸载" : "安全推出") {
                        monitor.eject(volume)
                    }
                    .disabled(monitor.isBusy)
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator, lineWidth: 1)
        )
    }
}
