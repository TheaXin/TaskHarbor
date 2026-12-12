import Foundation

@main
struct InboxTests {
    static func reject(_ operation: () throws -> Void, line: UInt = #line) {
        do {
            try operation()
            fatalError("Expected rejection at line \(line)")
        } catch {}
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("store")
        let file = dir.appendingPathComponent("inbox.json")
        let start = Int(Date().timeIntervalSince1970) - 3600
        let a1 = NextTask(source:"ChatGPT",title:"摘要",scheduledAt:start+600)
        let a2 = NextTask(source:"Mac",title:"归档",scheduledAt:start+600)
        let expired = NextTask(source:"Mac",title:"过期",scheduledAt:start)
        precondition(NextTask.nearest([expired,a1,a2],after:start) == [a1,a2])
        precondition(a1.countdown(now:start) == "10 分钟后开始")
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        let midnight = NextTask(source:"Codex",title:"跨日",scheduledAt:86400)
        precondition(midnight.timeLabel(calendar:cal,now:Date(timeIntervalSince1970:86340)) == "明天 00:00")

        func item(_ id: String, _ level: String, _ offset: Int = 0) -> Incident {
            Incident(id: id, source: "Demo", title: "演示任务", scheduledAt: start + offset,
                     severity: level, reason: "示例原因", action: "请核对")
        }
        func feed(_ offset: Int, _ rows: [Incident], issues: [String] = []) -> Feed {
            Feed(version: 1, updatedAt: start + offset, monitored: 2, issues: issues, events: rows)
        }
        let a = item("a", "pending")
        let b = item("b", "failure", 1)
        let failure = item("a", "failure")
        var store = InboxStore(directory: dir)
        precondition(store.loadError == nil && store.open.isEmpty)
        let initial = feed(10, [a, b, a])
        try store.merge(initial)
        precondition(store.open == [b, a])
        let before = try fm.attributesOfItem(atPath: file.path)
        precondition(before[.posixPermissions] as? Int == 0o600)
        try store.merge(initial)
        let after = try fm.attributesOfItem(atPath: file.path)
        precondition(after[.systemFileNumber] as? NSNumber == before[.systemFileNumber] as? NSNumber)
        reject { try store.setHandled("missing", true) }
        try store.setHandled("a", true)
        try store.setHandled("b", true)
        let dates = store.handledDates
        try store.setHandled("a", true)
        try store.merge(feed(11, [a, b]))
        store = InboxStore(directory: dir)
        precondition(store.open.isEmpty && store.handledDates == dates && store.handled.count == 2)
        try store.merge(feed(12, [failure, a, failure]))
        precondition(store.open == [failure] && store.handled == [b])
        try store.setHandled("b", false)
        try store.merge(feed(13, []))
        precondition(store.open == [b, failure] && store.handled.isEmpty)
        let c = item("c", "pending", 2)
        try store.merge(feed(14, [c]))
        try store.merge(feed(15, [c], issues: ["读取受阻"]))
        precondition(store.open.first == c)
        try store.merge(feed(16, [], issues: ["其他来源暂时受阻"]))
        precondition(store.open == [b, failure])
        store = InboxStore(directory: dir)
        reject { try store.merge(feed(15, [c])) }
        reject { try store.merge(feed(17, [item("d", "surprise")])) }
        reject { try store.merge(feed(18, [item(" ", "failure")])) }
        reject { try store.merge(feed(10000, [])) }
        reject { try store.merge(Feed(version: 99, updatedAt: start + 20, monitored: 1, issues: [], events: [])) }
        precondition(store.open == [b, failure])
        let separate = InboxStore(directory: root.appendingPathComponent("escalation"))
        try separate.merge(feed(1, [a]))
        try separate.merge(feed(2, [b], issues: ["其他来源暂时受阻"]))
        precondition(separate.open == [b])
        let other = InboxStore(directory: dir)
        try other.setHandled("a", true)
        reject { try store.setHandled("b", true) }
        precondition(store.open == [b, failure])
        let broken = Data("{}".utf8)
        try broken.write(to: file, options: .atomic)
        reject { try store.setHandled("a", true) }
        store = InboxStore(directory: dir)
        precondition(store.loadError != nil)
        reject { try store.merge(feed(19, [])) }
        reject { try store.setHandled("a", false) }
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == broken)
        let invalidDirectory = InboxStore(directory: file)
        reject { try invalidDirectory.merge(feed(20, [])) }
        print("InboxTests passed")
    }
}
