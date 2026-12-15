import Foundation

struct Incident: Codable, Identifiable, Equatable {
    let id: String
    let source: String
    let title: String
    let scheduledAt: Int
    let severity: String
    let reason: String
    let action: String

    fileprivate var valid: Bool {
        scheduledAt > 0 && (severity == "failure" || severity == "pending") &&
        [id, source, title, reason, action].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

struct NextTask: Codable, Equatable {
    let source: String
    let title: String
    let scheduledAt: Int
    var approximate: Bool? = nil

    static func nearest(_ rows: [NextTask], after now: Int) -> [NextTask] {
        rows.filter { $0.scheduledAt > now && !$0.title.isEmpty && !$0.source.isEmpty }
            .sorted { $0.scheduledAt < $1.scheduledAt }
    }

    func timeLabel(calendar: Calendar = .current, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: Double(scheduledAt))
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        fmt.locale = Locale(identifier: "zh_CN")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for:now),
                                           to: calendar.startOfDay(for:date)).day
        switch days {
        case 0: fmt.dateFormat = "'今天' HH:mm"
        case 1: fmt.dateFormat = "'明天' HH:mm"
        case 2: fmt.dateFormat = "'后天' HH:mm"
        default: fmt.dateFormat = "M/d HH:mm"
        }
        return fmt.string(from:date)
    }

    func countdown(now: Int) -> String {
        let minutes = (scheduledAt - now + 59) / 60
        let about = approximate == true ? "约 " : ""
        if minutes <= 0 { return "已到计划时间" }
        if minutes < 60 { return about + String(minutes) + " 分钟后开始" }
        if minutes < 1440 {
            let rest = minutes % 60
            let extra = rest == 0 ? "" : " " + String(rest) + " 分"
            return about + String(minutes / 60) + " 小时" + extra + "后开始"
        }
        return "下次在 " + String(minutes / 1440) + " 天后"
    }
}

struct ChatStatus: Codable {
    let mode: String
    let checkedAt: Int
    let active: Int
}

struct Feed: Codable {
    let version: Int
    let updatedAt: Int
    let monitored: Int
    let issues: [String]
    let events: [Incident]
    var upcoming: [NextTask]? = nil
    var chatgpt: ChatStatus? = nil
    var running: [NextTask]? = nil
}

private enum InboxFailure: LocalizedError {
    case damaged, invalidFeed, stale, missing, conflict, write

    var errorDescription: String? {
        switch self {
        case .damaged: return "无法读取本地收件箱，已保留原文件。"
        case .invalidFeed: return "检查记录格式有误，已保留上次的结果。"
        case .stale: return "检查记录早于上次更新，已跳过。"
        case .missing: return "找不到这条提醒，请刷新。"
        case .conflict: return "收件箱文件已改变，请重新打开应用。"
        case .write: return "无法保存收件箱，请检查文件权限与剩余空间。"
        }
    }
}

/// Owned by the desktop app. Use on one serial execution context.
/// The collector writes its own feed; it never modifies the user's decisions.
final class InboxStore {
    private struct State: Codable, Equatable {
        var version = 1
        var watermark = 0
        var records: [String: Incident] = [:]
        var decisions: [String: Int] = [:]

        var valid: Bool {
            version == 1 && watermark > 0 &&
            records.allSatisfy { $0.key == $0.value.id && $0.value.valid } &&
            decisions.allSatisfy { $0.value > 0 && records[$0.key] != nil }
        }
    }

    private let file: URL
    private var state = State()
    private(set) var loadError: Error?

    init(directory: URL) {
        file = directory.appendingPathComponent("inbox.json")
        do {
            state = try read()
        } catch {
            loadError = error
        }
    }

    private func read() throws -> State {
        do {
            let data = try Data(contentsOf: file)
            let stored = try JSONDecoder().decode(State.self, from: data)
            guard stored.valid else { throw InboxFailure.damaged }
            return stored
        } catch CocoaError.fileReadNoSuchFile {
            return State()
        } catch {
            throw InboxFailure.damaged
        }
    }

    var handledDates: [String: Int] { state.decisions }

    var open: [Incident] {
        state.records.values.filter { state.decisions[$0.id] == nil }.sorted {
            $0.scheduledAt != $1.scheduledAt ? $0.scheduledAt > $1.scheduledAt : $0.id < $1.id
        }
    }

    var handled: [Incident] {
        state.decisions.keys.compactMap { state.records[$0] }.sorted {
            let left = state.decisions[$0.id, default: 0]
            let right = state.decisions[$1.id, default: 0]
            if left != right { return left > right }
            return $0.scheduledAt != $1.scheduledAt ? $0.scheduledAt > $1.scheduledAt : $0.id < $1.id
        }
    }

    func merge(_ feed: Feed) throws {
        if let loadError { throw loadError }
        guard feed.version == 1, feed.monitored >= 0, feed.updatedAt > 0,
              feed.updatedAt <= Int(Date().timeIntervalSince1970) + 300,
              feed.events.allSatisfy({ $0.valid }) else { throw InboxFailure.invalidFeed }
        guard feed.updatedAt >= state.watermark else { throw InboxFailure.stale }

        var next = state
        next.watermark = feed.updatedAt
        let current = Set(feed.events.map { $0.id })
        // The collector preserves pending items for unreadable sources. Missing
        // pending items have resolved or escalated, even on partial snapshots.
        next.records = next.records.filter { id, item in
            item.severity == "failure" || current.contains(id) || next.decisions[id] != nil
        }
        for incident in feed.events {
            if let old = next.records[incident.id] {
                if old.severity == "failure" && incident.severity == "pending" { continue }
                if old.severity == "pending" && incident.severity == "failure" {
                    next.decisions.removeValue(forKey: incident.id)
                }
            }
            next.records[incident.id] = incident
        }
        try commit(next)
    }

    func setHandled(_ id: String, _ flag: Bool) throws {
        if let loadError { throw loadError }
        guard state.records[id] != nil else { throw InboxFailure.missing }
        guard (state.decisions[id] != nil) != flag else { return }
        var next = state
        next.decisions[id] = flag ? Int(Date().timeIntervalSince1970) : nil
        try commit(next)
    }

    private func commit(_ next: State) throws {
        guard next != state else { return }
        // Do not replace a damaged or externally changed file, even after launch.
        guard try read() == state else { throw InboxFailure.conflict }
        let manager = FileManager.default
        let folder = file.deletingLastPathComponent()
        let staging = folder.appendingPathComponent(".inbox-\(UUID().uuidString)")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(next)
            guard manager.createFile(atPath: staging.path, contents: data,
                                     attributes: [.posixPermissions: 0o600]) else {
                throw InboxFailure.write
            }
            defer { try? manager.removeItem(at: staging) }
            if state.watermark == 0 {
                try manager.moveItem(at: staging, to: file)
            } else {
                _ = try manager.replaceItemAt(file, withItemAt: staging, options: .usingNewMetadataOnly)
            }
            state = next
        } catch {
            throw InboxFailure.write
        }
    }
}
