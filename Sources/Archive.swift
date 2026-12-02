import Foundation
import Darwin

enum ArchiveFormat: String {
    case zip
    case sevenZip = "7z"

    var title: String { self == .zip ? "ZIP" : "7z" }
}

struct ZipError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ZipItem: Identifiable {
    let id: String
    let size: Int64
    let directory: Bool
    let encrypted: Bool
}

// A worker checks this between chunks, including while walking a large directory.
final class ZipTask {
    private let lock = NSLock()
    private var stopped = false
    var update: (String, Int64) -> Void = { _, _ in }
    private var lastUpdate = Date.distantPast
    private var bytes: Int64 = 0
    private(set) var skippedCount = 0
    private(set) var firstSkipped: String?

    func recordSkipped(_ name: String) {
        skippedCount += 1
        if firstSkipped == nil { firstSkipped = name }
    }

    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    func tick(_ path: String, _ count: Int = 0) throws {
        lock.lock()
        let cancelled = stopped
        lock.unlock()
        if cancelled { throw CancellationError() }
        bytes += Int64(count)
        if Date().timeIntervalSince(lastUpdate) >= 0.10 {
            lastUpdate = Date()
            update(path, bytes)
        }
    }
}

enum ZIP {
    static let fm = FileManager.default
    static let chunk = 256 * 1024

    private static func check(_ code: Int32, _ a: OpaquePointer) throws {
        if code != 0 { throw archiveError(a) }
    }

    private static func archiveError(_ a: OpaquePointer) -> ZipError {
        let message = archive_error_string(a).map { String(cString: $0) } ?? "归档读写失败"
        if message.localizedCaseInsensitiveContains("passphrase") {
            return ZipError("需要正确的解压密码。")
        }
        return ZipError(message)
    }

    private static func ioError(_ name: String) -> ZipError {
        ZipError("\(name) · \(String(cString: strerror(errno)))")
    }

    // Stage on the destination volume and publish with a single no-replace rename.
    private static func staged(_ output: URL, task: ZipTask, _ work: (URL) throws -> Void) throws {
        let parent = output.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".foldzip-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let result = stage.appendingPathComponent("result")
        try work(result)
        try task.tick(output.lastPathComponent)
        guard renamex_np(result.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw ZipError("目标已存在，请选择其他名称。") }
            throw ioError(output.lastPathComponent)
        }
    }

    // Archive names start at the selected item. Only nested links and special
    // files may be skipped; an explicitly selected unsupported item is an error.
    static func sourceInfo(_ file: URL, name: String, task: ZipTask) throws -> stat? {
        try task.tick(name)
        var info = stat()
        guard lstat(file.path, &info) == 0 else { throw ioError(name) }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else {
            guard name.contains("/") else { throw ZipError("所选项目是符号链接或特殊文件，请选择实际文件或文件夹：\(name)") }
            task.recordSkipped(name)
            return nil
        }
        guard !file.lastPathComponent.contains("\\") else { throw ZipError("文件名含有反斜杠：\(name)") }
        return info
    }

    private static func visit(_ file: URL, name: String, writer: OpaquePointer, task: ZipTask, buffer: UnsafeMutableRawPointer) throws {
        guard let info = try sourceInfo(file, name: name, task: task) else { return }
        let directory = (info.st_mode & S_IFMT) == S_IFDIR
        guard let entry = archive_entry_new() else { throw ZipError("内存不足") }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname_utf8(entry, name)
        archive_entry_set_filetype(entry, UInt32(directory ? S_IFDIR : S_IFREG))
        archive_entry_set_perm(entry, info.st_mode & 0o777)
        archive_entry_set_mtime(entry, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        archive_entry_set_size(entry, directory ? 0 : info.st_size)
        try check(archive_write_header(writer, entry), writer)
        if !directory {
            let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw ioError(name) }
            defer { Darwin.close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                throw ZipError("读取时文件发生变化：\(name)")
            }
            var total: Int64 = 0
            while true {
                let count = Darwin.read(fd, buffer, chunk)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw ioError(name) }
                if count == 0 { break }
                try task.tick(name, count)
                guard archive_write_data(writer, buffer, count) == count else { throw ZipError("写入压缩包失败：\(name)") }
                total += Int64(count)
            }
            guard total == info.st_size else { throw ZipError("读取时文件大小发生变化：\(name)") }
        }
        try check(archive_write_finish_entry(writer), writer)
        if directory {
            for child in try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                try visit(child, name: name + "/" + child.lastPathComponent, writer: writer, task: task, buffer: buffer)
            }
        }
    }

    static func pack(_ inputs: [URL], to output: URL, password: String?, task: ZipTask) throws {
        guard !inputs.isEmpty else { throw ZipError("请选择文件或文件夹。") }
        if let password, password.isEmpty || password.contains("\0") { throw ZipError("请输入有效密码。") }
        var names = Set<String>()
        let parent = output.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for url in inputs {
            guard names.insert(url.lastPathComponent.lowercased()).inserted else { throw ZipError("所选文件中有同名项目。请分别压缩。") }
            var ancestor = parent
            while true {
                var a = stat(), b = stat()
                if stat(ancestor.path, &a) == 0, stat(url.path, &b) == 0, a.st_ino == b.st_ino, a.st_dev == b.st_dev {
                    throw ZipError("请把压缩包保存到所选文件夹以外的位置。")
                }
                let up = ancestor.deletingLastPathComponent()
                if ancestor.path == "/" || up.path == ancestor.path || up.path.isEmpty { break }
                ancestor = up
            }
        }
        try staged(output, task: task) { temp in
            let format = ArchiveFormat(rawValue: output.pathExtension.lowercased()) ?? .zip
            if format == .sevenZip, let password {
                try SevenZip.pack(inputs, to: temp, password: password, task: task)
                return
            }
            guard let a = archive_write_new() else { throw ZipError("内存不足") }
            defer { archive_write_free(a) }
            try check(format == .sevenZip ? archive_write_set_format_7zip(a) : archive_write_set_format_zip(a), a)
            try check(archive_write_set_bytes_per_block(a, 0), a)
            if let password {
                try check(archive_write_set_options(a, "zip:encryption=aes256"), a)
                try check(archive_write_set_passphrase(a, password), a)
            }
            try check(archive_write_open_filename(a, temp.path), a)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16)
            defer { buffer.deallocate() }
            for url in inputs { try visit(url, name: url.lastPathComponent, writer: a, task: task, buffer: buffer) }
            try check(archive_write_close(a), a)
        }
    }

    // The seekable reader rejects an empty central directory. Accept the canonical
    // empty ZIP end record with an optional comment of exactly the declared length.
    private static func isEmptyZIP(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard (22...65557).contains(length) else { return false }
        try handle.seek(toOffset: 0)
        guard let record = try handle.read(upToCount: 22), record.count == 22,
              record.starts(with: [0x50, 0x4b, 0x05, 0x06]), record[4..<20].allSatisfy({ $0 == 0 }) else { return false }
        let commentLength = UInt64(record[20]) + UInt64(record[21]) * 256
        return length == 22 + commentLength
    }

    private static func entries(_ zip: URL, password: String?, task: ZipTask, body: (OpaquePointer, OpaquePointer, ZipItem) throws -> Void) throws {
        guard let a = archive_read_new() else { throw ZipError("内存不足") }
        defer { archive_read_free(a) }
        try check(archive_read_support_format_zip_seekable(a), a)
        try check(archive_read_support_format_7zip(a), a)
        if let password { try check(archive_read_add_passphrase(a, password), a) }
        let openStatus = archive_read_open_filename(a, zip.path, chunk)
        if openStatus != 0, try isEmptyZIP(zip) { return }
        try check(openStatus, a)
        var entry: OpaquePointer?
        while true {
            try task.tick(zip.lastPathComponent)
            let status = archive_read_next_header(a, &entry)
            if status == 1 { break }
            try check(status, a)
            guard let entry, let raw = archive_entry_pathname_utf8(entry), let name = String(validatingUTF8: raw) else {
                throw ZipError("无法识别压缩包内的文件名编码。")
            }
            let directory = archive_entry_filetype(entry) == S_IFDIR
            guard (directory || archive_entry_filetype(entry) == S_IFREG), archive_entry_hardlink(entry) == nil else {
                throw ZipError("此归档包含链接或特殊文件：\(name)")
            }
            let parts = name.split(separator: "/").filter { $0 != "." }
            guard !name.hasPrefix("/"), !name.contains("\\"), !parts.contains("..") else {
                throw ZipError("压缩包内含有无效路径。")
            }
            if parts.isEmpty && directory { continue }
            guard !parts.isEmpty else { throw ZipError("文件名为空。") }
            let item = ZipItem(id: parts.joined(separator: "/"), size: archive_entry_size(entry), directory: directory, encrypted: archive_entry_is_encrypted(entry) != 0)
            try body(a, entry, item)
        }
    }

    static func list(_ zip: URL, task: ZipTask) throws -> [ZipItem] {
        var items: [ZipItem] = []
        var seen = Set<String>()
        try entries(zip, password: nil, task: task) { _, _, item in
            guard seen.insert(item.id).inserted else { throw ZipError("压缩包内有重复路径：\(item.id)") }
            items.append(item)
        }
        return items
    }

    private static func copyData(_ a: OpaquePointer, to fd: Int32, name: String, buffer: UnsafeMutableRawPointer, task: ZipTask) throws -> Int64 {
        var total: Int64 = 0
        while true {
            let count = archive_read_data(a, buffer, chunk)
            guard count >= 0 else { throw archiveError(a) }
            if count == 0 { break }
            try task.tick(name, count)
            var offset = 0
            while offset < count {
                let n = Darwin.write(fd, buffer.advanced(by: offset), count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ioError(name) }
                offset += n
            }
            total += Int64(count)
        }
        return total
    }

    static func unpack(_ zip: URL, to output: URL, selected: Set<String>?, password: String?, task: ZipTask) throws {
        try staged(output, task: task) { temp in
            try fm.createDirectory(at: temp, withIntermediateDirectories: false)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16)
            defer { buffer.deallocate() }
            try entries(zip, password: password, task: task) { a, entry, item in
                if let selected {
                    let parts = item.id.split(separator: "/")
                    var prefix = ""
                    guard parts.contains(where: { part in
                        prefix += (prefix.isEmpty ? "" : "/") + part
                        return selected.contains(prefix)
                    }) else { return }
                }
                let target = temp.appendingPathComponent(item.id)
                if item.directory {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    return
                }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw ioError(item.id) }
                var handleOpen = true
                defer { if handleOpen { Darwin.close(fd) } }
                let total: Int64
                if item.encrypted && archive_format(a) == 0xE0000 { // ARCHIVE_FORMAT_7ZIP
                    let storedName = String(cString: archive_entry_pathname_utf8(entry))
                    total = try SevenZip.read(storedName, from: zip, password: password, to: fd, task: task)
                } else {
                    total = try copyData(a, to: fd, name: item.id, buffer: buffer, task: task)
                }
                guard total == item.size else { throw ZipError("文件长度校验失败：\(item.id)") }
                // Preserve owner executable bits without propagating privileged or group/world permissions.
                if archive_entry_perm(entry) & 0o100 != 0 { _ = fchmod(fd, 0o700) }
                let closed = Darwin.close(fd)
                handleOpen = false
                guard closed == 0 else { throw ioError(item.id) }
                if archive_entry_mtime_is_set(entry) != 0 {
                    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(archive_entry_mtime(entry)))], ofItemAtPath: target.path)
                }
            }
        }
    }
}
