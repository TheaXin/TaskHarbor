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
    @Published var chats: [DesktopChat]?
    static let tabs = ["待处理","进行中","未读","待办","定时任务"]
    static func savedOrder() -> [Int] {
        let standard = Array(tabs.indices)
        guard let ids=UserDefaults.standard.array(forKey:"widgetTabOrder") as? [Int],
              ids.sorted()==standard else {return standard}
        return ids
    }
    @Published var tabOrder = Board.savedOrder()
    @Published var scheduleArt = !UserDefaults.standard.bool(forKey:"hideScheduleArt")
    @Published var chatTab: Int = Board.savedOrder().first ?? 0
    private var readingChats = false
    func updateChats() {
        guard root == Self.home, !readingChats else { return }
        readingChats = true
        Task {
            let fresh = await Task.detached(priority:.utility) {
                DesktopChat.read(directory:FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
                                 now:Int(Date().timeIntervalSince1970))
            }.value
            if self.chats?.map({$0.id + String($0.active)}) != fresh?.map({$0.id + String($0.active)}) { WorkHub.launch("capture") }; self.chats = fresh
            self.readingChats = false
        }
    }
    @Published var log: [ResultRecord] = []
    @Published var unreadCount = 0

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
    var editLayout: () -> Void = {}
    var showMenu: () -> Void = {}
    @Published private(set) var now = Int(Date().timeIntervalSince1970)
    var running: [NextTask] {
        var list: [NextTask] = []
        if let f = feed, (0...900).contains(now-f.updatedAt), problem == nil {
            list = (f.running ?? []).filter { (-900..<21600).contains(now-$0.scheduledAt) }
        }
        if (0...150).contains(now-lastResultCheck), routeVersion != nil {
            for entry in log where entry.info.code == "running" && entry.info.waiting {
                list.append(NextTask(source:entry.retry ? "重试" : "核对",title:entry.title,scheduledAt:entry.at))
            }
        }
        return list.sorted { $0.scheduledAt > $1.scheduledAt }
    }
    var upcoming: [NextTask] {
        guard !history, !preview, problem == nil else { return [] }
        return NextTask.nearest(feed?.upcoming ?? [], after: now)
    }
    var chatLabel: String? {
        guard !preview, let cloud = feed?.chatgpt else { return nil }
        if cloud.mode == "live" && now - cloud.checkedAt < (cloud.active == 0 ? 4800 : 1500) {
            return "GPT 排程 " + String(cloud.active) + " 项"
        }
        if cloud.mode == "snapshot" { return "ChatGPT 快照" }
        return "ChatGPT 待同步"
    }
    var chatInfo: String {
        guard let cloud = feed?.chatgpt, cloud.checkedAt > 0 else { return "ChatGPT 尚未同步" }
        return "ChatGPT 上次核对 " + formatted(cloud.checkedAt) + " · 活动 " + String(cloud.active) + " 项"
    }
    let panelHeight: CGFloat = 344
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
        updateChats()
        defer {
            loadRoutes(feed,manual:manual)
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
            try store.merge(snapshot)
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
        } catch { problem = error.localizedDescription }
    }
    func flip() { selected = nil; history.toggle() }
    func demo() {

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
import Foundation
import SQLite3

struct DesktopChat: Identifiable {
    let id: String
    let name: String
    let active: Bool
    let unread: Bool

    // Use only display names and receipts, never the prompt or message body.
    static func read(directory: URL, now: Int) -> [DesktopChat]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = directory.appendingPathComponent("state_5.sqlite").path
        guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db,250)
        let history = directory.appendingPathComponent("thread_history_1.sqlite").absoluteString + "?mode=ro"
        guard sqlite3_exec(db,"PRAGMA query_only=ON; ATTACH DATABASE '" + history.replacingOccurrences(of:"'",with:"''") + "' AS hist",nil,nil,nil) == SQLITE_OK else { return nil }
        let query = """
        SELECT t.id, substr(t.name,1,80), r.first_unread_turn IS NOT NULL,
               h.status='inProgress' AND h.completed_at IS NULL AND h.started_at BETWEEN ?1 AND ?2
        FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id=t.id
        LEFT JOIN hist.thread_turns h ON h.rowid=(
          SELECT x.rowid FROM hist.thread_turns x WHERE x.thread_id=t.id ORDER BY x.rollout_ordinal DESC LIMIT 1)
        WHERE t.archived=0 AND t.source='vscode' AND coalesce(t.thread_source,'')!='subagent'
        AND (r.first_unread_turn IS NOT NULL OR h.status='inProgress')
        ORDER BY h.started_at DESC
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,query,-1,&stmt,nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt,1,Int64(now-21600))
        sqlite3_bind_int64(stmt,2,Int64(now+30))
        var rows = [DesktopChat]()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return rows }
            guard rc == SQLITE_ROW else { return nil }
            let active = sqlite3_column_int(stmt,3) == 1
            let unread = sqlite3_column_int(stmt,2) == 1
            guard active || unread, let raw = sqlite3_column_text(stmt,0) else { continue }
            let id = String(cString:raw)
            guard UUID(uuidString:id) != nil else { continue }
            let name = sqlite3_column_text(stmt,1).map { String(cString:$0) } ?? ""
            rows.append(DesktopChat(id:id,name:name.isEmpty ? "对话 " + id.prefix(8) : name,active:active,unread:unread))
        }
    }
}
