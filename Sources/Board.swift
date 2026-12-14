import SwiftUI
import AppKit

@MainActor final class Board: ObservableObject {
    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TaskHarbor", isDirectory: true)
    let root: URL
    let source: URL
    private let store: InboxStore
    private var feed: Feed?
    private var previewDone = Set<String>()
    private var examples: [Incident] = []
    @Published var routes: [String:RequestRoute] = [:]
    @Published var busy: String?
    @Published var actionNote: [String:String] = [:]
    @Published var log: [ResultRecord] = []
    @Published var unreadCount = 0
    @Published var showLog = false
    var announce: (ResultRecord)->Void = { _ in }
    var cycle = 0
    var lastResultCheck = 0
    var unhandled: [Incident] { store.open }
    var routeVersion: Int?
    var routeDay: Date?
    @Published var preview = false
    @Published var history = false
    @Published var positionLocked = false
    @Published var problem: String?
    @Published var didRefresh = false
    @Published var selected: String?
    @Published var copied = false
    @Published var autoStart = false
    var showMenu: () -> Void = {}
    @Published private(set) var now = Int(Date().timeIntervalSince1970)
    var upcoming: [NextTask] {
        guard !history, !preview, problem == nil, items.isEmpty else { return [] }
        return NextTask.nearest(feed?.upcoming ?? [], after: now)
    }
    var chatLabel: String? {
        guard !preview, let cloud = feed?.chatgpt else { return nil }
        if cloud.mode == "live" && now - cloud.checkedAt < (cloud.active == 0 ? 4800 : 1500) {
            return "ChatGPT " + String(cloud.active) + " 项"
        }
        if cloud.mode == "snapshot" { return "ChatGPT 快照" }
        return "ChatGPT 待同步"
    }
    var chatInfo: String {
        guard let cloud = feed?.chatgpt, cloud.checkedAt > 0 else { return "ChatGPT 尚未同步" }
        return "ChatGPT 上次核对 " + formatted(cloud.checkedAt) + " · 活动 " + String(cloud.active) + " 项"
    }
    let panelHeight: CGFloat = 344
    var statusChanged: () -> Void = {}
    var changePin: () -> Void = {}
    var changeLogin: () -> Void = {}

    init(root: URL, source: URL? = nil) {
        self.root = root
        self.source = source ?? root.appendingPathComponent("monitor")
        self.store = InboxStore(directory: root)
    }

    var items: [Incident] {
        if preview { return examples.filter { previewDone.contains($0.id) == history } }
        return history ? store.handled : store.open
    }
    var totalOpen: Int { preview ? examples.count - previewDone.count : store.open.count }
    var realOpen: Int { store.open.count }
    var totalDone: Int { preview ? previewDone.count : store.handled.count }
    var monitored: Int { preview ? 12 : feed?.monitored ?? 0 }
    var alarm: String? { preview ? nil : problem }
    var lastCheck: String {
        if preview { return "最近检查  18:10" }
        guard let f = feed else { return "暂无检查记录" }
        return "最近检查  " + formatted(f.updatedAt, compact: true)
    }
    func formatted(_ seconds: Int, compact: Bool = false) -> String {
        let date = Date(timeIntervalSince1970: Double(seconds))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"zh_CN")
        formatter.dateFormat = compact && Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd  HH:mm"
        return formatter.string(from: date)
    }

    func refresh(manual: Bool = false) {
        defer {
            loadRoutes(feed,manual:manual)
            statusChanged()
            if manual {
                didRefresh = true
                DispatchQueue.main.asyncAfter(deadline: .now()+1.3) { self.didRefresh = false }
            }
        }
        now = Int(Date().timeIntervalSince1970)
        let file = source.appendingPathComponent("feed.json")
        let guardState = try? String(contentsOf: source.appendingPathComponent("guard.state"), encoding: .utf8)
        let down = guardState?.trimmingCharacters(in:.whitespacesAndNewlines) == "failed"
        do {
            if let problem = store.loadError { throw problem }
            let data = try Data(contentsOf: file)
            let snapshot = try JSONDecoder().decode(Feed.self, from: data)
            let previous = Set(store.open.map { $0.id })
            try store.merge(snapshot)
            if store.open.contains(where: { !previous.contains($0.id) }) {
                history = false
                preview = false
                selected = nil
            }
            feed = snapshot
            if down { problem = "检查程序上次运行异常，请核对本机日志" }
            else if Date().timeIntervalSince1970 - Double(snapshot.updatedAt) > 25*60 {
                problem = "超过 25 分钟未更新，请核对检查程序"
            } else { problem = snapshot.issues.first }
            if let id = selected, !items.contains(where: { $0.id == id }) { selected = nil }
        } catch CocoaError.fileReadNoSuchFile {
            problem = down ? "检查程序异常，尚未生成记录" : "未接入检查程序，请先连接任务记录"
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? "无法读取任务记录，已保留收件箱"
        }
    }
    func mark(_ incident: Incident) {
        do {
            if preview {
                if history { previewDone.remove(incident.id) } else { previewDone.insert(incident.id) }
            } else { try store.setHandled(incident.id, !history) }
            selected = nil
            statusChanged()
        } catch { problem = error.localizedDescription }
    }
    func flip() { showLog = false; selected = nil; history.toggle() }
    func demo() {
        showLog = false
        selected = nil
        history = false
        previewDone.removeAll()
        examples = [
            Incident(id:"demo-lock",source:"Codex",title:"课程笔记归档",scheduledAt:sampleTime(16,30),
                     severity:"failure",reason:"因锁屏未完成",action:"解锁后打开归档对话，核对本次记录"),
            Incident(id:"demo-disk",source:"Mac",title:"本地磁盘检查",scheduledAt:sampleTime(14,0),
                     severity:"pending",reason:"未见回执",action:"查看检查日志，确认任务是否已结束")
        ]
        preview.toggle()
        if !preview { refresh() }
    }
    func sampleTime(_ hour: Int,_ minute: Int) -> Int {
        var c = DateComponents()
        c.year = 2026; c.month = 5; c.day = 8; c.hour = hour; c.minute = minute
        return Int((Calendar.current.date(from:c) ?? Date()).timeIntervalSince1970)
    }
    func copy(_ item: Incident, request: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request ? (route(item)?.prompt ?? item.title) : item.title,forType:.string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { self.copied = false }
    }
    func reveal() {
        let path = FileManager.default.fileExists(atPath:source.path) ? source : root
        NSWorkspace.shared.open(path)
    }
}
