import SwiftUI

final class App: NSObject, NSApplicationDelegate {
    let model = Model()
    var window: NSWindow!
    var incoming = [URL]()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            menu.addItem(item)
            let child = NSMenu(title: name)
            item.submenu = child
            return child
        }
        let app = submenu("墨叶")
        app.addItem(withTitle: "关于墨叶", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: "使用说明", action: #selector(instructions), keyEquivalent: "?").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏墨叶", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出墨叶", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("文件")
        file.addItem(withTitle: "添加文档或文件夹…", action: #selector(choose), keyEquivalent: "o").target = self
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu("编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = menu
        let rect = NSRect(x: 0, y: 0, width: 1050, height: min(755, (NSScreen.main?.visibleFrame.height ?? 830)-60))
        window = NSWindow(contentRect: rect, styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        window.title = "墨叶 · 古籍排印"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: WindowContent(model: model))
        window.contentMinSize = NSSize(width: 930,height: 665)
        window.center()
        #if UI_TEST
        window.orderBack(nil)
        #else
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #endif
        if incoming.isEmpty { model.select(nil) }
        else { model.add(incoming); incoming = [] }
        #if UI_TEST
        exercise(self)
        #endif
    }

    @objc func choose() { model.pickFiles() }
    @objc func instructions() {
        if let path = Bundle.main.url(forResource: "使用说明", withExtension: "txt") { NSWorkspace.shared.open(path) }
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        if window == nil { incoming += urls }
        else { model.add(urls); window.makeKeyAndOrderFront(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.working {
            model.stop()
            window.makeKeyAndOrderFront(nil)
            model.alert = "正在停止转换，已完成的文件会保留。停止后可退出。"
            return .terminateCancel
        }
        return .terminateNow
    }
}

if CommandLine.arguments.dropFirst().first == "--export" {
    exit(exportBatch(Array(CommandLine.arguments.dropFirst(2))))
}
let app = NSApplication.shared
let delegate = App()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
