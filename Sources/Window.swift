import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct Home: View {
    @ObservedObject var app: Controller
    @State private var hovering = false
    @State private var format = ArchiveFormat.zip
    private let accent = Color(red: 0.08, green: 0.42, blue: 0.40)
    private var hasContent: Bool { app.archive != nil || !app.sources.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 23, weight: .medium)).foregroundColor(.white)
                    .frame(width: 46, height: 46).background(accent, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("FoldZip").font(.system(size: 23, weight: .semibold))
                    Text("ZIP 与 7z 归档工具").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if hasContent && !app.busy {
                    Button("清空选择") { app.prepare([]) }.buttonStyle(.link)
                }
            }
            if app.busy {
                VStack(alignment: .leading, spacing: 14) {
                    Label(app.operation, systemImage: "archivebox").font(.title3.weight(.medium))
                    ProgressView().progressViewStyle(.linear)
                    Text(app.detail).lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                    HStack {
                        if app.bytes > 0 { Text("已处理 " + ByteCountFormatter.string(fromByteCount: app.bytes, countStyle: .file)).font(.caption) }
                        Spacer()
                        Button("取消操作") { app.cancel() }
                    }
                }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if let archive = app.archive {
                HStack {
                    Text(archive.lastPathComponent).font(.headline).lineLimit(1)
                    Spacer()
                    Text("\(app.items.count) 项").foregroundColor(.secondary)
                }
                List(app.items, selection: $app.selection) { item in
                    HStack {
                        Image(systemName: item.directory ? "folder" : "doc")
                            .foregroundColor(accent).frame(width: 18)
                        Text(item.id).lineLimit(1).truncationMode(.middle).help(item.id)
                        Spacer()
                        if item.encrypted { Image(systemName: "lock").accessibilityLabel("已加密") }
                        if !item.directory { Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)).font(.caption).foregroundColor(.secondary) }
                    }.tag(item.id)
                }.listStyle(.bordered(alternatesRowBackgrounds: true))
                HStack {
                    Button("提取选中项") { app.request(.extract, [archive], selected: app.selection) }.disabled(app.selection.isEmpty)
                    Spacer()
                    Button("全部解压") { app.request(.extract, [archive]) }.buttonStyle(.borderedProminent)
                }
            } else if !app.sources.isEmpty {
                Text("待压缩 · \(app.sources.count) 项").font(.headline)
                List(app.sources, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: url.hasDirectoryPath ? "folder" : "doc").help(url.path)
                }.listStyle(.bordered(alternatesRowBackgrounds: true))
                HStack {
                    Button("重新选择") { app.choose(archiveOnly: false) }
                    Spacer()
                    Picker("压缩格式", selection: $format) {
                        Text("ZIP").tag(ArchiveFormat.zip)
                        Text("7z").tag(ArchiveFormat.sevenZip)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 94)
                    Button { app.request(format == .zip ? .encrypt : .encrypt7z, app.sources) } label: { Label("加密压缩", systemImage: "lock") }
                    Button("压缩为 " + format.title) { app.request(format == .zip ? .pack : .pack7z, app.sources) }.buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "square.and.arrow.down").font(.system(size: 32, weight: .light)).foregroundColor(accent)
                    Text("拖入文件或文件夹").font(.system(size: 19, weight: .medium))
                    Text("拖入 ZIP 或 7z 可查看内容并选择提取项目。").font(.callout).foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button("选择文件…") { app.choose(archiveOnly: false) }.buttonStyle(.borderedProminent)
                        Button("打开压缩包…") { app.choose(archiveOnly: true) }
                    }.padding(.top, 4)
                    Spacer()
                }.frame(maxWidth: .infinity)
                .background(accent.opacity(hovering ? 0.12 : 0.045), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(accent.opacity(hovering ? 0.9 : 0.32), style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: app.result == nil ? "cursorarrow.click.2" : "checkmark.circle.fill").foregroundColor(accent)
                if let result = app.result {
                    Text(app.notice + " · " + result.lastPathComponent).lineLimit(1).truncationMode(.tail).help(app.notice + " · " + result.lastPathComponent)
                    Spacer()
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([result]) }.buttonStyle(.link)
                } else {
                    Text(app.notice.isEmpty ? "Finder 中选中文件后，右键打开「服务」即可操作。" : app.notice)
                        .foregroundColor(.secondary)
                }
            }.font(.callout)
        }
        .padding(22).frame(minWidth: 530, minHeight: 380).tint(accent)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $hovering) { providers in
            guard !app.busy else { return false }
            // Keep the Finder selection order even when providers finish out of order.
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    let data: Data? = await withCheckedContinuation { continuation in
                        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { urls.append(url) }
                }
                if urls.count == 1, ArchiveFormat(rawValue: urls[0].pathExtension.lowercased()) != nil, !urls[0].hasDirectoryPath { app.request(.preview, urls) }
                else if !urls.isEmpty { app.prepare(urls) }
            }
            return true
        }
    }
}
