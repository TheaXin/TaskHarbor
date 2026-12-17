import Foundation
import SwiftUI
import AppKit

struct Outcome: Codable, Equatable {
    let code: String
    let label: String
    let detail: String
    let at: Int
    let waiting: Bool
    var tint: Color {
        switch code {
        case "blocked","failed": return Color(0xFFD0BE)
        case "review","success","already": return Color(0xDBEEFF)
        default: return Color(0xFFE4A3)
        }
    }
    var symbol: String {
        switch code {
        case "blocked","failed": return "exclamationmark.circle.fill"
        case "review": return "bubble.left.fill"
        case "success","already": return "checkmark.circle.fill"
        case "running","sent": return "clock.fill"
        default: return "questionmark.circle.fill"
        }
    }
    var stamp: String {
        if at <= 0 { return "" }
        let fmt = DateFormatter()
        let date = Date(timeIntervalSince1970:Double(at))
        fmt.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd HH:mm"
        return fmt.string(from:date)
    }
}

struct ResultNotice: View {
    let name: String
    let result: Outcome
    let onView: ()->Void
    let dismiss: ()->Void
    var body: some View {
        HStack(spacing:9) {
            Image(systemName:result.symbol).foregroundColor(result.tint).font(.system(size:22))
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:6) {
                    Text("任务港").foregroundColor(Color(0xABC1CD))
                    Text(result.label).foregroundColor(result.tint).fontWeight(.semibold)
                    Text(result.stamp).foregroundColor(Color(0xABC1CD)).monospacedDigit()
                }.font(.system(size:12))
                Text(name).foregroundColor(.white).font(.system(size:14,weight:.semibold)).lineLimit(1)
                Text(result.detail).font(.system(size:12)).foregroundColor(Color(0xD2E5EF)).lineLimit(2)
            }.frame(maxWidth:.infinity,alignment:.leading)
            VStack(spacing:8) {
                ToolButton(icon:"xmark",tip:"关闭提示",run:dismiss)
                Button("查看",action:onView).buttonStyle(.plain).foregroundColor(Color(0xDBEEFF)).font(.system(size:12))
            }
        }.padding(.horizontal,14).frame(width:354,height:98)
            .background(Color(0x172A38),in:RoundedRectangle(cornerRadius:18))
            .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(result.tint.opacity(0.45)))
    }
}

@MainActor final class ResultPresenter: NSObject {
    private var panel: NSPanel?
    private var queue: [(ResultRecord,()->Void)] = []
    private var locked = false
    private var active: (ResultRecord,()->Void)?
    override init() {
        super.init()
        let center = DistributedNotificationCenter.default()
        center.addObserver(self,selector:#selector(lock),name:NSNotification.Name("com.apple.screenIsLocked"),object:nil)
        center.addObserver(self,selector:#selector(unlock),name:NSNotification.Name("com.apple.screenIsUnlocked"),object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(lock),name:NSWorkspace.screensDidSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),name:NSWorkspace.screensDidWakeNotification,object:nil)
    }
    @objc private func lock() {
        locked = true
        if let old = active {
            UserDefaults.standard.removeObject(forKey:old.0.shownKey)
            queue.insert(old,at:0)
        }
        advance()
    }
    @objc private func unlock() { locked = false; if active == nil { advance() } }
    @objc private func wake() {
        if let session = CGSessionCopyCurrentDictionary() as? [String:Any],
            session["CGSSessionScreenIsLocked"] as? Bool != true { unlock() }
    }
    private var showing: String?
    private var timer: Timer?
    func show(_ record: ResultRecord, _ action: @escaping () -> Void) {
        if let old = active, old.0.key == record.key && old.0.stamp == record.stamp { return }
        if queue.contains(where: { $0.0.key == record.key && $0.0.stamp == record.stamp }) { return }
        queue.removeAll { $0.0.key == record.key }
        queue.append((record,action))
        if showing == nil || showing == record.key { advance() }
    }
    private func advance() {
        timer?.invalidate()
        panel?.orderOut(nil)
        panel = nil
        active = nil
        showing = nil
        let session = CGSessionCopyCurrentDictionary() as? [String:Any]
        guard !locked, session?["CGSSessionScreenIsLocked"] as? Bool != true,
              !queue.isEmpty, let area = NSScreen.main?.visibleFrame else { return }
        let (entry,action) = queue.removeFirst()
        guard entry.unread else { advance(); return }
        active = (entry,action)
        let (name,result) = (entry.title,entry.info)
        showing = entry.key
        let frame = NSRect(x:area.maxX-372,y:area.maxY-116,width:354,height:98)
        let p = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        let view = ResultNotice(name:name,result:result,onView:{ [weak self] in
            action()
            self?.advance()
        }, dismiss:{ [weak self] in self?.advance() })
        p.contentView = NSHostingView(rootView:view)
        panel = p
        p.orderFrontRegardless()
        DispatchQueue.main.async { [weak self,weak p] in
            if self?.active?.0.stamp == entry.stamp && p?.isVisible == true && self?.locked == false {
                UserDefaults.standard.set(entry.stamp,forKey:entry.shownKey)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval:18,repeats:false) { [weak self] _ in
            DispatchQueue.main.async { self?.advance() }
        }
    }
}

struct ResultRecord: Decodable, Identifiable {
    let key: String
    let ident: String
    let thread: String
    let title: String
    let scheduled: Int
    let at: Int
    let retry: Bool
    let info: Outcome
    var id: String { key }
    var stamp: String { info.code + "-" + String(info.at) }
    var seenKey: String { "viewed-" + key }
    var shownKey: String { "presented-" + key }
    var unread: Bool { info.code != "running" && UserDefaults.standard.string(forKey:seenKey) != stamp }
}

struct Dashboard: Decodable {
    let routes: [String:RequestRoute]
    let history: [ResultRecord]
}

struct RequestRoute: Decodable, Equatable {
    let thread: String
    let destination: String
    let retry: Bool
    let prompt: String
    let fingerprint: String
    var receipt: String
    var feedback: Outcome? = nil
    var verb: String { retry ? "发送重试" : "发送核对" }
    var label: String {
        if receipt == "manual" { return "看对话" }
        switch receipt {
        case "sent": return "看对话"
        case "unknown": return "待确认"
        case "locked": return "仅查看"
        default: return verb
        }
    }
    var url: URL? {
        guard let id = UUID(uuidString:thread), id.uuidString.lowercased() == thread else { return nil }
        return URL(string:"codex://threads/" + thread)
    }
}

private struct Response: Decodable {
    let state: String
    let message: String?
}

private enum RequestRunner {
    struct Config: Decodable { let python: String }
    static func data(_ args: [String]) -> Data? {
        let fm = FileManager.default
        let conf = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TaskHarbor/routes.json")
        guard let helper = Bundle.main.url(forResource:"requests_local",withExtension:"py"),
              let attrs = try? fm.attributesOfItem(atPath:conf.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.ownerAccountID] as? UInt32 == getuid(),
              let mode = attrs[.posixPermissions] as? Int, mode & 0o077 == 0,
              let data = try? Data(contentsOf:conf),
              let python = try? JSONDecoder().decode(Config.self,from:data).python,
              python.hasPrefix("/"), URL(fileURLWithPath:python).lastPathComponent.hasPrefix("python3"),
              fm.isExecutableFile(atPath:python) else { return nil }
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath:python)
        p.arguments = ["-IB",helper.path]+args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? result : nil
    }
}

extension Board {
    func route(_ item: Incident) -> RequestRoute? {
        guard !preview, let r = routes[item.id], r.url != nil else { return nil }
        return r
    }

    func showResults() {
        guard !preview else { return }
        Desk.open("处理结果")
    }
    func seeResults() {
        unreadCount = 0
        for r in log { UserDefaults.standard.set(r.stamp,forKey:r.seenKey) }
    }

    func readResults(_ fresh: Dashboard) {
        routes = fresh.routes
        log = fresh.history
        unreadCount = log.filter { $0.unread }.count
        guard !preview, root == Self.home else { return }
        for entry in log.reversed() where entry.unread || entry.info.code == "running" {
            if entry.info.code == "running" && entry.info.at > 0 && now - entry.info.at >= 120 { continue }
            if UserDefaults.standard.string(forKey:entry.shownKey) == entry.stamp { continue }
            if ["failed","blocked","approval","uncertain","unknown"].contains(entry.info.code) { announce(entry) }
        }
    }

    func loadRoutes(_ snapshot: Feed?, manual: Bool) {
        guard root == Self.home, busy == nil else { return }
        let day = Calendar.current.startOfDay(for:Date())
        let pending = log.contains { $0.info.waiting } || routes.values.contains { $0.feedback?.waiting == true }
        let version = snapshot?.updatedAt ?? 0
        if !manual && routeVersion == version && routeDay == day &&
           !(pending && now-lastResultCheck >= 45) { return }
        routeDay = day
        routeVersion = version
        lastResultCheck = now
        cycle += 1
        let marker = cycle
        Task {
            let data = await Task.detached(priority:.utility) { RequestRunner.data(["dashboard"]) }.value
            guard marker == self.cycle, self.busy == nil else { return }
            guard let data, let fresh = try? JSONDecoder().decode(Dashboard.self,from:data) else {
                self.routeVersion = nil
                if pending || !self.log.isEmpty { self.problem = "暂时无法核对处理结果，请查看原对话" }
                return
            }
            self.readResults(fresh)
        }
    }

    func openResult(_ record: ResultRecord) {
        guard root == Self.home, !preview, UUID(uuidString:record.thread)?.uuidString.lowercased() == record.thread,
              let url = URL(string:"codex://threads/" + record.thread),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex") else {
            problem = "请手动打开原对话"; return
        }
        NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init()) { _,error in
            if error != nil { DispatchQueue.main.async { self.problem = "请手动打开原对话" } }
        }
    }

    func openChat(_ item: Incident) {
        guard let url = route(item)?.url, root == Self.home,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex") else {
            actionNote[item.id] = "无法打开 Codex，请用任务名查找"
            return
        }
        NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init()) { _,error in
            if error != nil {
                DispatchQueue.main.async { self.actionNote[item.id] = "请手动打开原对话" }
            }
        }
    }

    func handoff(_ item: Incident, shown: RequestRoute) {
        guard root == Self.home, !preview, !history, busy == nil, items.contains(item),
              let r = route(item), r == shown, r.receipt.isEmpty, r.feedback?.code == "blocked" else { return }
        let dialog = NSAlert()
        dialog.messageText = r.retry ? "确认重试？" : "确认发送只读核对？"
        dialog.informativeText = "目标：" + r.destination + "\n" + item.title + "\n将消耗对话用量。" + (r.retry ? "可能执行原授权内的文件操作。" : "") + "\n" + r.prompt
        dialog.addButton(withTitle:"取消")
        dialog.addButton(withTitle:"确认发送")
        guard dialog.runModal() == .alertSecondButtonReturn else { return }
        cycle += 1
        busy = item.id
        Task {
            let data = await Task.detached(priority:.userInitiated) {
                RequestRunner.data(["manual",item.id,r.fingerprint])
            }.value
            self.busy = nil
            if let data, let answer = try? JSONDecoder().decode(Response.self,from:data),
               answer.state == "manual", self.route(item) == r, self.items.contains(item), !self.history {
                self.copy(item,request:true)
                self.routes[item.id]?.receipt = "manual"
                self.openChat(item)
            } else {
                self.actionNote[item.id] = "记录有变化，未复制，请刷新"
            }
            self.routeVersion = nil
            self.refresh()
        }
    }

    func sendRequest(_ item: Incident, shown: RequestRoute) {
        guard root == Self.home, !history, busy == nil, items.contains(item),
              let r = route(item), r == shown, r.receipt.isEmpty else { return }
        let dialog = NSAlert()
        dialog.messageText = r.retry ? "确认重试？" : "确认发送只读核对？"
        dialog.informativeText = "目标：" + r.destination + "\n" + item.title + "\n将消耗对话用量。" + (r.retry ? "可能执行原授权内的文件操作。" : "") + "\n" + r.prompt
        dialog.addButton(withTitle:"取消")
        dialog.addButton(withTitle:"确认发送")
        guard dialog.runModal() == .alertSecondButtonReturn else { return }
        cycle += 1
        busy = item.id
        actionNote[item.id] = nil
        Task {
            let data = await Task.detached(priority:.userInitiated) {
                RequestRunner.data(["send",item.id,r.fingerprint])
            }.value
            let result = data.flatMap { try? JSONDecoder().decode(Response.self,from:$0) }
            let status = result?.state ?? "unknown"
            let time = Int(Date().timeIntervalSince1970)
            let outcome: Outcome
            switch status {
            case "sent":
                self.routes[item.id]?.receipt = "sent"
                outcome = Outcome(code:"sent",label:"已送达",detail:"正在等待原对话的处理结果",at:time,waiting:true)
            case "blocked":
                outcome = Outcome(code:"blocked",label:"未发送",detail:result?.message ?? "请打开对话核对",at:time,waiting:false)
            default:
                self.routes[item.id]?.receipt = "unknown"
                outcome = Outcome(code:"unknown",label:"送达待确认",detail:"请先查看原对话，避免重复发送",at:time,waiting:true)
            }
            self.routes[item.id]?.feedback = outcome
            self.busy = nil
            if status != "sent" && result == nil { self.problem = "回执连接中断，请打开对话核实" }
            self.routeVersion = nil
            self.refresh()
        }
    }
}
