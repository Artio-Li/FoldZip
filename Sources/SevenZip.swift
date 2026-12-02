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

    // A clean subtree can be passed to 7zz as one argument. For a directory
    // with exclusions, pass its clean children and archive its directory entry
    // from an empty scaffold. 7zz never scans the omitted paths.
    private static func inspect(_ url: URL, name: String, scaffold: URL, included: inout [String], task: ZipTask) throws -> Bool {
        guard let info = try ZIP.sourceInfo(url, name: name, task: task) else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR else { return true }
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        var cleanChildren: [String] = []
        for child in children {
            let path = name + "/" + child.lastPathComponent
            if try inspect(child, name: path, scaffold: scaffold, included: &included, task: task) {
                cleanChildren.append(path)
            }
        }
        if cleanChildren.count == children.count { return true }
        included.append(contentsOf: cleanChildren)
        try FileManager.default.createDirectory(at: scaffold.appendingPathComponent(name), withIntermediateDirectories: true)
        return false
    }

    private static func add(_ names: [String], from parent: URL, to target: URL, password: String, task: ZipTask) throws {
        var batch: [String] = []
        var length = 0
        func addBatch() throws {
            // All selectors are relative archive names from the walker. -spf
            // preserves their parent components; -spd treats names literally.
            try run(["a", "-sae", "-t7z", "-p", "-mhe=off", "-ms=8m", "-snl", "-spd", "-ssc", "-spf", "-y"] + batch + ["--", target.path],
                    in: parent, password: password, output: .nullDevice, task: task, label: batch[0])
        }
        for name in names {
            let argument = "-ir-!" + name
            if length + argument.utf8.count > 65536, !batch.isEmpty {
                try addBatch()
                batch.removeAll()
                length = 0
            }
            batch.append(argument)
            length += argument.utf8.count + 16
        }
        if !batch.isEmpty { try addBatch() }
    }

    static func pack(_ inputs: [URL], to target: URL, password: String, task: ZipTask) throws {
        let scaffold = target.deletingLastPathComponent().appendingPathComponent("directories")
        let groups = Dictionary(grouping: inputs) { $0.deletingLastPathComponent().standardizedFileURL }
        for (parent, files) in groups {
            var included: [String] = []
            for file in files {
                let name = file.lastPathComponent
                if try inspect(file, name: name, scaffold: scaffold, included: &included, task: task) {
                    included.append(name)
                }
            }
            try add(included, from: parent, to: target, password: password, task: task)
        }
        if FileManager.default.fileExists(atPath: scaffold.path) {
            let roots = try FileManager.default.contentsOfDirectory(atPath: scaffold.path)
            try add(roots, from: scaffold, to: target, password: password, task: task)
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
