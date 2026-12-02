import AppKit
import SwiftUI
import CoreServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = Controller()
    var window: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        controller.showWindow = { [weak self] in self?.present() }
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let root = NSMenuItem()
        menu.addItem(root)
        let appMenu = NSMenu()
        root.submenu = appMenu
        appMenu.addItem(withTitle: "关于 FoldZip", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 FoldZip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenuItem()
        let edits = NSMenu(title: "编辑")
        for (title, method, key) in [("撤销","undo:","z"), ("剪切","cut:","x"), ("复制","copy:","c"), ("粘贴","paste:","v"), ("全选","selectAll:","a")] {
            edits.addItem(withTitle: title, action: Selector(method), keyEquivalent: key)
        }
        edit.submenu = edits; menu.addItem(edit)
        NSApp.mainMenu = menu
        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        NSUpdateDynamicServices()
        present()
    }

    func present() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 430),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "FoldZip"
            w.contentView = NSHostingView(rootView: Home(app: controller))
            w.setContentSize(NSSize(width: 580, height: 430))
            w.contentMinSize = NSSize(width: 530, height: 380)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.busy else { return .terminateNow }
        controller.onIdle = { sender.reply(toApplicationShouldTerminate: true) }
        controller.cancel()
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { present(); return true }

    func application(_ application: NSApplication, open urls: [URL]) {
        controller.request(.preview, urls)
    }

    @objc(handleFiles:userData:error:)
    func handleFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty, let names = pasteboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            urls = names.map { URL(fileURLWithPath: $0) }
        }
        guard let action = Action(rawValue: userData ?? ""), !urls.isEmpty else {
            error.pointee = "请选择要处理的本地文件或文件夹。"; return
        }
        controller.request(action, urls)
    }
}

@main
struct FoldZip {
    @MainActor static func main() {
        setlocale(LC_CTYPE, "en_US.UTF-8")
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
