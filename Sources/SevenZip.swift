import Foundation
import Darwin

// libarchive handles ordinary 7z data. Use 7-Zip only for the 7z AES codec.
enum SevenZip {
    private static var executable: URL {
        #if FOLDZIP_TEST
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/7zip/7zz")
        #else
        #if arch(arm64)
        let native = URL(fileURLWithPath: "/opt/homebrew/bin/7zz")
        if FileManager.default.isExecutableFile(atPath: native.path) { return native }
        #endif
        if #unavailable(macOS 14) {
            let installed = URL(fileURLWithPath: "/usr/local/bin/7zz")
            if FileManager.default.isExecutableFile(atPath: installed.path) { return installed }
        }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz")
        #endif
    }

    private static func run(_ arguments: [String], in directory: URL, password: String,
                            output: FileHandle, task: ZipTask, label: String) throws {
        guard !password.isEmpty, !password.contains("\0"), !password.contains("\n"), !password.contains("\r") else {
            throw ZipError("7z 密码不能为空，也不能包含换行或空字符。")
        }
        let input = Pipe()
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = arguments
        process.environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try task.tick(label)
        do { try process.run() } catch { throw ZipError("无法启动 7-Zip 加密引擎：\(error.localizedDescription)") }
        // Never place the password in arguments, the environment, or a list file.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((password + "\n").utf8))
            try input.fileHandleForWriting.close()
            while process.isRunning {
                try task.tick(label)
                Thread.sleep(forTimeInterval: 0.05)
            }
        } catch {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ZipError(arguments.first == "a" ? "7z 压缩失败。请检查源文件和磁盘空间。" : "7z 解压失败。请检查密码和压缩包完整性。")
        }
    }

    private static func inspect(_ url: URL, task: ZipTask) throws {
        try task.tick(url.lastPathComponent)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
        guard values.isSymbolicLink != true, !url.lastPathComponent.contains("\\") else {
            throw ZipError("无法归档链接或含反斜杠的文件名：\(url.lastPathComponent)")
        }
        if values.isDirectory == true {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try inspect(child, task: task)
            }
        } else if values.isRegularFile != true {
            throw ZipError("无法归档特殊文件：\(url.lastPathComponent)")
        }
    }

    static func pack(_ inputs: [URL], to target: URL, password: String, task: ZipTask) throws {
        for input in inputs { try inspect(input, task: task) }
        // Relative input paths keep unrelated parent folders out of the archive.
        // Limit each invocation to fit Darwin's maximum argument size.
        let groups = Dictionary(grouping: inputs) { $0.deletingLastPathComponent().standardizedFileURL }
        for (parent, files) in groups {
            var batch: [String] = []
            var length = 0
            func addBatch() throws {
                try run(["a", "-sae", "-t7z", "-p", "-mhe=off", "-ms=8m", "-snl", "-spd", "-y", "--", target.path] + batch,
                        in: parent, password: password, output: .nullDevice, task: task, label: files[0].lastPathComponent)
            }
            for file in files {
                let name = "./" + file.lastPathComponent
                if length + name.utf8.count > 65536, !batch.isEmpty {
                    try addBatch()
                    batch.removeAll()
                    length = 0
                }
                batch.append(name)
                length += name.utf8.count + 16
            }
            if !batch.isEmpty { try addBatch() }
        }
    }

    static func read(_ name: String, from archive: URL, password: String?, to fd: Int32, task: ZipTask) throws -> Int64 {
        guard let password else { throw ZipError("请输入 7z 解压密码。") }
        // Stream one exact member to the descriptor opened by our path-checked extractor.
        // 7-Zip checks its CRC. Wildcards and case folding are disabled.
        try run(["x", "-t7z", "-so", "-y", "-spd", "-ssc", "-i!" + name, "--", archive.path],
                in: archive.deletingLastPathComponent(), password: password,
                output: FileHandle(fileDescriptor: fd, closeOnDealloc: false), task: task, label: name)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ZipError("无法读取解压结果大小。") }
        try task.tick(name, Int(info.st_size))
        return info.st_size
    }
}
