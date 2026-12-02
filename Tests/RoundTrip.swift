import Foundation
import Darwin

@main
struct RoundTrip {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw ZipError("测试失败：\(message)") }
    }
    static func mustFail(_ body: () throws -> Void) throws {
        do { try body() } catch { return }
        throw ZipError("测试失败：操作意外成功")
    }
    static func main() {
        do { try run() } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
    }
    static func run() throws {
        setlocale(LC_CTYPE, "en_US.UTF-8")
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func url(_ path: String) -> URL { root.appendingPathComponent(path) }
        let input = url("项目")
        for (filename, password) in [("plain.zip",nil),("locked.zip","临时测试 🔐"),("plain.7z",nil),("locked.7z","临时测试 🔐")] {
            print("测试 " + filename)
            let archive = url(filename)
            let task = ZipTask()
            try ZIP.pack([input, url("备注.txt")], to: archive, password: password, task: task)
            try require(task.skippedCount == 4 && task.firstSkipped != nil, "跳过链接和特殊文件并记录数量")
            let items = try ZIP.list(archive, task: ZipTask())
            try require(items.contains { $0.id == "项目/子目录/样本.bin" && $0.encrypted == (password != nil) }, "中文目录、加密标志")
            let blocked = ["项目/node_modules", "项目/子目录/循环", "项目/空目录/broken", "项目/子目录/pipe"]
            try require(!items.contains { item in blocked.contains { item.id == $0 || item.id.hasPrefix($0 + "/") } }, "链接和特殊文件未打包")
            try require(items.contains { $0.id == "项目/空目录" && $0.directory }, "仅含无效链接的目录被保留")
            let output = url(filename + ".out")
            try ZIP.unpack(archive, to: output, selected: nil, password: password, task: ZipTask())
            for path in ["项目/子目录/样本.bin","项目/.hidden","项目/零字节","项目/普通工程/node_modules/package.json","备注.txt"] {
                try require(FileManager.default.contentsEqual(atPath: url(path).path, andPath: output.appendingPathComponent(path).path), path)
            }
            try require(FileManager.default.fileExists(atPath: output.appendingPathComponent("项目/空目录").path), "空目录")
            let selected = url(filename + ".sel")
            try ZIP.unpack(archive, to: selected, selected: ["项目/子目录"], password: password, task: ZipTask())
            try require(FileManager.default.contentsEqual(atPath: url("项目/子目录/样本.bin").path, andPath: selected.appendingPathComponent("项目/子目录/样本.bin").path), "选择性解压")
            try require(!FileManager.default.fileExists(atPath: selected.appendingPathComponent("备注.txt").path), "未选中项")
            try mustFail { try ZIP.pack([input], to: archive, password: password, task: ZipTask()) }
            if password != nil {
                try mustFail { try ZIP.unpack(archive, to: url("wrong"), selected: nil, password: "incorrect", task: ZipTask()) }
                try require(!FileManager.default.fileExists(atPath: url("wrong").path), "错误密码清理")
            }
        }
        for name in ["top.zip", "top.7z"] {
            let result = url(name)
            try mustFail { try ZIP.pack([url("项目/node_modules")], to: result, password: "fixture", task: ZipTask()) }
            try require(!FileManager.default.fileExists(atPath: result.path), "直接选择链接不产生空包")
        }
        let unusual = url("项目/@名字*?.txt")
        try Data("仅提取指定文件".utf8).write(to: unusual)
        let grouped = url("mixed.7z")
        try ZIP.pack([url("备注.txt"), unusual], to: grouped, password: "测试🔑", task: ZipTask())
        let mixedItems = try ZIP.list(grouped, task: ZipTask())
        try require(Set(mixedItems.map(\.id)) == ["备注.txt", unusual.lastPathComponent], "不同来源的顶层路径")
        try require(mixedItems.allSatisfy(\.encrypted), "追加来源后所有文件均已加密")
        try ZIP.unpack(grouped, to: url("mixed-out"), selected: [unusual.lastPathComponent], password: "测试🔑", task: ZipTask())
        try require(FileManager.default.contentsEqual(atPath: unusual.path, andPath: url("mixed-out/@名字*?.txt").path), "特殊字符文件名")
        print("测试外部 ZIP")
        let external = url("external.zip")
        try ZIP.unpack(external, to: url("external-out"), selected: nil, password: "fixture-key", task: ZipTask())
        try require(FileManager.default.contentsEqual(atPath: url("备注.txt").path, andPath: url("external-out/备注.txt").path), "外部加密 ZIP")
        print("测试空 ZIP")
        try ZIP.unpack(url("empty.zip"), to: url("empty-out"), selected: nil, password: nil, task: ZipTask())
        for bad in ["corrupt.zip", "damaged-data.zip"] {
            try mustFail { try ZIP.unpack(url(bad), to: url("failed"), selected: nil, password: nil, task: ZipTask()) }
            try require(!FileManager.default.fileExists(atPath: url("failed").path), "损坏压缩包清理")
        }
        try mustFail { try ZIP.pack([input], to: url("项目/deep.zip"), password: nil, task: ZipTask()) }
        let cancelled = ZipTask()
        cancelled.update = { _, _ in cancelled.cancel() }
        try mustFail { try ZIP.pack([input], to: url("cancelled.zip"), password: nil, task: cancelled) }
        try require(!FileManager.default.fileExists(atPath: url("cancelled.zip").path), "取消时清理输出")
        try require(!FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".foldzip-") }, "清理暂存")
        print("归档、加密、逐字节比对、选项提取、冲突、取消与异常清理通过")
    }
}
