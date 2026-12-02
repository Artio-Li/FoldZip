import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Action: String { case pack, encrypt, pack7z, encrypt7z, extract, preview }

@MainActor
final class Controller: ObservableObject {
    @Published var sources: [URL] = []
    @Published var archive: URL?
    @Published var items: [ZipItem] = []
    @Published var selection = Set<String>()
    @Published var busy = false
    @Published var operation = ""
    @Published var detail = ""
    @Published var bytes: Int64 = 0
    @Published var result: URL?
    @Published var notice = ""
    var showWindow: () -> Void = {}
    var onIdle: (() -> Void)?
    private var queue: [(Action, [URL], Set<String>?)] = []
    private var draining = false
    private var job: ZipTask?

    func request(_ action: Action, _ urls: [URL], selected: Set<String>? = nil) {
        guard !urls.isEmpty else { return }
        if action == .extract || action == .preview {
            for url in urls { queue.append((action, [url], selected)) }
        } else {
            queue.append((action, urls, nil))
        }
        showWindow()
        guard !draining else { return }
        draining = true
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let (action, urls, selected) = queue.removeFirst()
            busy = true
            notice = ""
            detail = urls[0].lastPathComponent
            bytes = 0
            result = nil
            let task = ZipTask()
            job = task
            task.update = { [weak self, weak task] path, bytes in
                DispatchQueue.main.async {
                    guard let self, let task, self.job === task else { return }
                    self.detail = path; self.bytes = bytes
                }
            }
            do {
                switch action {
                case .pack, .encrypt, .pack7z, .encrypt7z:
                    let format: ArchiveFormat = (action == .pack7z || action == .encrypt7z) ? .sevenZip : .zip
                    let encrypted = action == .encrypt || action == .encrypt7z
                    operation = encrypted ? "加密压缩" : "压缩文件"
                    let key = encrypted ? try passwordPrompt(creating: true, format: format) : nil
                    let base = urls.count == 1 ? urls[0].lastPathComponent : "归档"
                    let target = try destination(parent: urls[0].deletingLastPathComponent(), name: base + "." + format.rawValue, folder: false)
                    try await Task.detached { try ZIP.pack(urls, to: target, password: key, task: task) }.value
                    result = target
                    if let first = task.firstSkipped {
                        notice = "压缩完成，已跳过 \(task.skippedCount) 项（\(first)）"
                    } else {
                        notice = "压缩完成"
                    }
                case .extract, .preview:
                    let url = urls[0]
                    operation = "读取压缩包"
                    let list = try await Task.detached { try ZIP.list(url, task: task) }.value
                    if action == .preview {
                        sources = []; archive = url; items = list; selection = []
                        break
                    }
                    operation = "解压文件"
                    let encrypted = list.contains { item in
                        guard item.encrypted else { return false }
                        guard let selected else { return true }
                        return selected.contains(item.id) || selected.contains { item.id.hasPrefix($0 + "/") }
                    }
                    let key = encrypted ? try passwordPrompt(creating: false) : nil
                    let base = url.deletingPathExtension().lastPathComponent
                    let target = try destination(parent: url.deletingLastPathComponent(), name: base.isEmpty ? "解压文件" : base, folder: true)
                    try await Task.detached { try ZIP.unpack(url, to: target, selected: selected, password: key, task: task) }.value
                    result = target
                    notice = "解压完成"
                }
            } catch is CancellationError {
                notice = "操作已取消"
                queue.removeAll()
            } catch {
                notice = "操作失败"
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = operation + "失败"
                alert.informativeText = urls[0].lastPathComponent + "\n" + error.localizedDescription
                alert.runModal()
            }
            job = nil
            busy = false
        }
        draining = false
        onIdle?()
        onIdle = nil
    }

    private func passwordPrompt(creating: Bool, format: ArchiveFormat = .zip) throws -> String {
        let alert = NSAlert()
        alert.messageText = creating ? "设置 " + format.title + " 密码" : "输入解压密码"
        alert.informativeText = creating ? "AES-256 保护文件内容。文件名仍可见，请妥善保存密码。" : detail
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 276, height: 27))
        field.placeholderString = creating ? "新密码" : "密码"
        alert.accessoryView = field
        alert.addButton(withTitle: creating ? "加密压缩" : "解压")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            let value = field.stringValue
            if !value.isEmpty { return value }
            alert.informativeText = "密码不能为空。"
        }
        throw CancellationError()
    }

    private func destination(parent: URL, name: String, folder: Bool) throws -> URL {
        let proposed = parent.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: proposed.path), FileManager.default.isWritableFile(atPath: parent.path) {
            return proposed
        }
        let exists = FileManager.default.fileExists(atPath: proposed.path)
        if exists && FileManager.default.isWritableFile(atPath: parent.path) {
            let alert = NSAlert()
            alert.messageText = "“" + name + "”已存在"
            alert.informativeText = "保留两份会为新项目添加编号。"
            alert.addButton(withTitle: "保留两份")
            alert.addButton(withTitle: "选择其他位置")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let base = folder ? name : (name as NSString).deletingPathExtension
                var index = 2
                while true {
                    let item = parent.appendingPathComponent(base + " (\(index))" + (folder ? "" : "." + proposed.pathExtension))
                    if !FileManager.default.fileExists(atPath: item.path) { return item }
                    index += 1
                }
            case .alertSecondButtonReturn: break
            default: throw CancellationError()
            }
        }
        let panel = NSSavePanel()
        panel.title = folder ? "为解压结果选择新文件夹名称" : "保存压缩包"
        panel.directoryURL = parent
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        if !folder { panel.allowedContentTypes = [UTType(filenameExtension: proposed.pathExtension) ?? .archive] }
        guard panel.runModal() == .OK, let chosen = panel.url else { throw CancellationError() }
        guard !FileManager.default.fileExists(atPath: chosen.path) else { throw ZipError("请选择尚未使用的名称。") }
        return chosen
    }

    func cancel() { queue.removeAll(); job?.cancel() }

    func choose(archiveOnly: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !archiveOnly
        panel.allowsMultipleSelection = !archiveOnly
        if archiveOnly { panel.allowedContentTypes = [.zip, UTType(filenameExtension: "7z") ?? .archive] }
        guard panel.runModal() == .OK else { return }
        if archiveOnly { request(.preview, panel.urls) }
        else { prepare(panel.urls) }
    }

    func prepare(_ urls: [URL]) {
        guard !busy else { return }
        sources = urls; archive = nil; items = []; selection = []; notice = ""; result = nil
    }
}
