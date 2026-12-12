import AppKit
import SwiftUI
import ServiceManagement
import Combine

private final class HarborPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let defaults = UserDefaults.standard
    private var board: Board!
    private var panel: HarborPanel!
    private var status: NSStatusItem!
    private var watcher: DispatchSourceFileSystemObject?
    private var heartbeat: Timer?
    private var updates: AnyCancellable?
    private var positioning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let root = Board.home
        if !FileManager.default.fileExists(atPath:root.path) {
            try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,
                                                     attributes:[.posixPermissions:0o700])
        }
        let local = try? String(contentsOf:root.appendingPathComponent("source.txt"),encoding:.utf8)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        let path = local.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath:$0,isDirectory:true) : nil }
        board = Board(root:root,source:path)
        board.pinned = defaults.bool(forKey:"pinned")
        board.autoStart = SMAppService.mainApp.status == .enabled
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(reveal)
        board.showMenu = { [weak self] in self?.options() }
        board.changePin = { [weak self] in self?.togglePin() }
        board.changeLogin = { [weak self] in self?.toggleLogin() }
        board.statusChanged = { [weak self] in self?.refreshStatus() }
        board.refresh()
        let initial = NSRect(x:0,y:0,width:372,height:height)
        panel = HarborPanel(contentRect:initial,styleMask:[.borderless,.nonactivatingPanel],
                            backing:.buffered,defer:false)
        panel.isFloatingPanel = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle]
        panel.delegate = self
        let host = NSHostingView(rootView:Widget(board:board))
        host.sizingOptions = []
        panel.contentView = host
        let area = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:768)
        var point = NSPoint(x:area.minX+24,y:area.maxY-32)
        if let saved = defaults.string(forKey:"position") { point = NSPointFromString(saved) }
        position(point)
        updates = board.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.resize() }
        }
        listen()
        scheduleClock()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),
            name:NSWorkspace.didWakeNotification,object:nil)
        applyLevel()
        panel.orderFrontRegardless()
    }

    private var height: CGFloat { board.panelHeight }
    private func listen() {
        guard watcher == nil else { return }
        let fd = open(board.source.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
            eventMask:[.write,.rename,.delete,.revoke],queue:.main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, let src = self.watcher else { return }
            if !src.data.intersection([.delete,.rename,.revoke]).isEmpty {
                src.cancel()
                self.watcher = nil
            }
            self.board.refresh()
        }
        watcher = source
        source.resume()
    }
    // Keep countdown text on local minute boundaries without re-running the collector.
    private func scheduleClock() {
        heartbeat?.invalidate()
        let now = Date().timeIntervalSince1970
        let tick = 60.15 - now.truncatingRemainder(dividingBy:60)
        let nearest = board.upcoming.first.map { Double($0.scheduledAt) - now + 0.15 } ?? tick
        heartbeat = Timer.scheduledTimer(withTimeInterval:max(0.2,min(tick,nearest)),repeats:false) { [weak self] _ in
            DispatchQueue.main.async { self?.wake() }
        }
    }
    @objc private func wake() { board.refresh(); listen(); scheduleClock() }
    private func position(_ top: NSPoint) {
        guard let screen = NSScreen.screens.first(where:{$0.frame.contains(top)}) ?? NSScreen.main else { return }
        let a = screen.visibleFrame
        let origin = NSPoint(x:max(a.minX,min(a.maxX-372,top.x)),y:max(a.minY,min(a.maxY-height,top.y-height)))
        positioning = true
        panel.setFrame(NSRect(origin:origin,size:NSSize(width:372,height:height)),display:true)
        positioning = false
    }
    private func resize() {
        guard let panel, abs(panel.frame.height-height)>0.5 else { return }
        position(NSPoint(x:panel.frame.minX,y:panel.frame.maxY))
    }
    func windowDidMove(_ note: Notification) {
        if !positioning, let frame = panel?.frame {
            defaults.set(NSStringFromPoint(NSPoint(x:frame.minX,y:frame.maxY)),forKey:"position")
        }
    }
    func applicationDidChangeScreenParameters(_ notification:Notification) {
        if let frame = panel?.frame { position(NSPoint(x:frame.minX,y:frame.maxY)) }
    }
    private func applyLevel() {
        panel.level = board.pinned ? .floating : NSWindow.Level(rawValue:NSWindow.Level.normal.rawValue-1)
    }
    func windowDidResignKey(_ notification:Notification) { applyLevel() }
    @objc func reveal() {
        board.refresh()
        if board.realOpen > 0 {
            if board.preview { board.demo() }
            board.history = false
            board.selected = nil
        }
        position(NSPoint(x:panel.frame.minX,y:panel.frame.maxY))
        panel.level = .floating
        panel.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        reveal()
        return true
    }
    private func options() {
        let menu = NSMenu()
        let items = [
            board.preview ? "退出演示" : "预览异常示例",
            board.history ? "返回待处理" : "查看已处理",
            "打开本机记录目录", "",
            board.autoStart ? "关闭登录时打开" : "登录时打开",
            "隐藏到菜单栏", "退出任务港"
        ]
        for (index, title) in items.enumerated() {
            if title.isEmpty { menu.addItem(.separator()); continue }
            let entry = NSMenuItem(title:title,action:#selector(choose(_:)),keyEquivalent:"")
            entry.tag = index
            entry.target = self
            menu.addItem(entry)
        }
        menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)
    }
    @objc private func choose(_ item:NSMenuItem) {
        switch item.tag {
        case 0: board.demo()
        case 1: board.flip()
        case 2: board.reveal()
        case 4: toggleLogin()
        case 5: panel.orderOut(nil)
        case 6: NSApp.terminate(nil)
        default: break
        }
    }
    private func togglePin() {
        board.pinned.toggle()
        defaults.set(board.pinned,forKey:"pinned")
        applyLevel()
    }
    private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            board.autoStart = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法修改登录项"
            alert.informativeText = "请在系统设置的「登录项与扩展」中检查任务港。"
            alert.runModal()
        }
    }
    private func refreshStatus() {
        guard let b = status?.button else { return }
        let count = board.realOpen
        let symbol = count>0 ? "exclamationmark.triangle.fill" :
            (board.problem != nil ? "exclamationmark.circle" : "water.waves")
        b.image = NSImage(systemSymbolName:symbol,accessibilityDescription:"任务港")
        b.image?.isTemplate = true
        b.imagePosition = .imageLeading
        b.title = count>0 ? " \(count)" : ""
        b.toolTip = "任务港 · \(count) 项待处理" + (board.problem.map { " · "+$0 } ?? "")
    }
}

@main struct TaskHarbor {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.dropFirst().first == "--render" {
            try renderSamples()
            return
        }
        let delegate = Application()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    @MainActor static func renderSamples() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let monitor = folder.appendingPathComponent("monitor")
        try FileManager.default.createDirectory(at:monitor,withIntermediateDirectories:true)
        func save<V: View>(_ view: V, _ name: String, _ scale: CGFloat = 2) throws {
            let renderer = ImageRenderer(content:view)
            renderer.scale = scale
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
                else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to:URL(fileURLWithPath:name))
        }
        let board = Board(root:folder)
        let now = Int(Date().timeIntervalSince1970)
        let feed = Feed(version:1,updatedAt:now,monitored:12,issues:[],events:[],upcoming:[
            NextTask(source:"ChatGPT",title:"每日资讯摘要",scheduledAt:now+900),
            NextTask(source:"Mac",title:"整理下载文件夹",scheduledAt:now+1800),
            NextTask(source:"Codex",title:"项目进度回顾",scheduledAt:now+3600)],
            chatgpt:ChatStatus(mode:"live",checkedAt:now,active:1))
        try JSONEncoder().encode(feed).write(to:monitor.appendingPathComponent("feed.json"))
        board.refresh()
        precondition(board.problem == nil && board.totalOpen == 0 && board.upcoming.count == 3)
        try save(Widget(board:board,forPrint:true),".build/clear.png")
        board.demo()
        try save(Widget(board:board,forPrint:true),".build/review.png")
        precondition(board.upcoming.isEmpty)
        let first = board.items[0]
        board.mark(first)
        precondition(board.totalOpen == 1 && board.totalDone == 1)
        board.flip()
        try save(Widget(board:board,forPrint:true),".build/history.png")
        board.mark(first)
        board.flip()
        precondition(board.totalOpen == 2 && board.totalDone == 0)
        board.demo()
        precondition(board.totalOpen == 0 && board.totalDone == 0)
        try save(HarborArt(icon:true).frame(width:824,height:824)
            .clipShape(RoundedRectangle(cornerRadius:182,style:.continuous))
            .shadow(color:.black.opacity(0.25),radius:24,y:15)
            .frame(width:1024,height:1024),".build/icon.png",1)
    }
}
