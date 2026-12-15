import SwiftUI
import AppKit

private struct Frost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .hudWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = 31
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct HarborGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    let preview: Bool
    var body: some View {
        ZStack {
            if reduce || preview {
                Color(0x4567DF)
            } else {
                Frost().opacity(0.12)
                Color(0x5279FF,0.30)
            }
            LinearGradient(colors:[.white.opacity(0.045),.white.opacity(0.018),Color(0x86ACFF,0.06)],
                           startPoint:.topLeading,endPoint:.bottomTrailing)
        }.allowsHitTesting(false)
    }
}


private let light = Color(0xF4F7FB)
private let quiet = Color(0xEBF1FF,0.94)
private let mint = Color(0xDCEBFF)
private let amber = Color(0xFFE4A3)
private let coral = Color(0xFFD0BE)

struct ToolButton: View {
    let icon: String
    let tip: String
    var tint: Color = quiet
    let run: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action:run) {
            Image(systemName:icon).font(.system(size:13,weight:.medium))
                .frame(width:27,height:27).contentShape(Rectangle())
                .foregroundColor(hover ? light : tint)
                .background(.white.opacity(hover ? 0.11 : 0),in:Circle())
        }.buttonStyle(.plain).help(tip).accessibilityLabel(tip).onHover { hover = $0 }
    }
}

struct Widget: View {
    @ObservedObject var board: Board
    var forPrint = false
    var body: some View {
        VStack(spacing:0) {
            header.frame(height:48)
            if home { counts.frame(height:32).padding(.bottom,8) }
            if let alarm = board.alarm, !board.items.isEmpty, !board.showLog {
                warning(alarm)
            }
            if board.showLog {
                if board.log.isEmpty {
                    Text("暂无处理结果").frame(maxHeight:.infinity)
                } else if forPrint || board.log.count <= 2 {
                    resultRows.frame(maxHeight:.infinity,alignment:.top)
                } else {
                    ScrollView(.vertical,showsIndicators:false) { resultRows }
                }
            } else if let item = board.items.first(where: { $0.id == board.selected }) {
                detail(item)
            } else if home && board.chatTab != 0 {
                if forPrint { conversationList.frame(maxHeight:.infinity,alignment:.top) }
                else { ScrollView(.vertical,showsIndicators:false) { conversationList } }
            } else if !board.history && !board.preview && (!board.running.isEmpty || board.unreadCount > 0) {
                if forPrint { activity.frame(maxHeight:.infinity,alignment:.top) }
                else { ScrollView(.vertical,showsIndicators:false) { activity } }
            } else if let first = board.upcoming.first {
                schedule(first)
            } else if board.items.isEmpty {
                empty.frame(maxHeight:.infinity)
            } else if (!home && (forPrint || (board.items.count<=2 && board.alarm == nil))) || (forPrint && board.items.count == 1) {
                rows.frame(maxHeight:.infinity,alignment:.top)
            } else {
                ScrollView(.vertical,showsIndicators:false) { rows }
            }
            footer.frame(height:40)
        }
        .padding(.horizontal,14)
        .frame(width:344,height:board.panelHeight)
        .background(HarborGlass(preview:forPrint))
        .clipShape(RoundedRectangle(cornerRadius:31,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:31,style:.continuous).strokeBorder(LinearGradient(colors:[.white.opacity(0.44),.white.opacity(0.1),.white.opacity(0.32)], startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:0.85))
        .foregroundColor(light).environment(\.colorScheme,.dark)
    }
    var header: some View {
        HStack(spacing:5) {
            if board.showLog {
                ToolButton(icon:"chevron.left",tip:"返回列表"){ board.showLog = false }
                Text("处理结果").font(.system(size:16,weight:.semibold))
            } else if board.selected != nil {
                ToolButton(icon:"chevron.left",tip:"返回列表"){ board.selected = nil }
                Text("任务详情").font(.system(size:16,weight:.semibold))
            } else {
                Image(systemName:"water.waves").font(.system(size:19,weight:.bold)).foregroundColor(mint)
                    .padding(.trailing,3)
                Text(board.history ? "已处理" : "任务港").font(.system(size:16,weight:.semibold))
                if board.preview {
                    Button("退出演示"){board.demo()}.buttonStyle(.plain).font(.system(size:11,weight:.medium))
                        .foregroundColor(amber).padding(.horizontal,7).padding(.vertical,4)
                        .background(amber.opacity(0.12),in:Capsule())
                } else if !board.history, let chat = board.chatLabel, board.totalOpen == 0 {
                    Text(chat).font(.system(size:11,weight:.medium))
                        .foregroundColor(chat.contains("项") ? quiet : amber)
                        .padding(.leading,6).help(board.chatInfo)
                } else if !board.history && board.totalOpen>0 {
                    Text("\(board.totalOpen) 待处理").font(.system(size:11,weight:.medium))
                        .foregroundColor(amber).padding(.horizontal,7).padding(.vertical,4)
                        .background(amber.opacity(0.12),in:Capsule())
                }
            }
            Spacer(minLength:0)
            ToolButton(icon:board.positionLocked ? "lock.fill" : "lock.open",tip:board.positionLocked ? "解锁位置，允许拖动" : "锁定桌面位置",
                       tint:board.positionLocked ? mint : quiet,run:board.changePin)
            ToolButton(icon:board.didRefresh ? "checkmark" : "arrow.clockwise",tip:"重新读取本地记录，不重新执行任务"){
                board.refresh(manual:true)
            }
            ToolButton(icon:"ellipsis",tip:"更多选项",run:board.showMenu)
        }.padding(.horizontal,4)
    }
    var home: Bool {
        !board.history && !board.preview && !board.showLog && board.selected == nil
    }
    func chatButton(_ tab: Int) -> some View {
        let count = board.chats.map { rows in rows.filter { tab == 1 ? $0.active : $0.unread }.count }
        return Button {
            board.chatTab = board.chatTab == tab ? 0 : tab
            board.updateChats()
        } label: {
            HStack(spacing:5) {
                Image(systemName:tab == 1 ? "waveform" : "envelope")
                Text(tab == 1 ? "正在处理" : "未读对话")
                Text(count.map { String($0) } ?? "—").bold()
            }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
             .background(.white.opacity(board.chatTab == tab ? 0.16 : 0),in:RoundedRectangle(cornerRadius:11))
        }.buttonStyle(.plain).foregroundColor(tab == 2 && (count ?? 0)>0 ? amber : light)
    }
    var counts: some View {
        HStack(spacing:0) {
            Text("Codex").font(.system(size:11,weight:.bold)).padding(.leading,10)
            chatButton(1)
            Color.white.opacity(0.23).frame(width:1,height:15)
            chatButton(2)
        }.font(.system(size:12,weight:.medium)).monospacedDigit()
            .frame(maxHeight:.infinity)
            .background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:12))
    }
    var conversationList: some View {
        let active = board.chatTab == 1
        let rows = (board.chats ?? []).filter { active ? $0.active : $0.unread }
        return VStack(spacing:6) {
            HStack {
                Text(active ? "正在处理的对话" : "未读对话").fontWeight(.semibold)
                Spacer()
                Button("返回首页") { board.chatTab = 0 }.buttonStyle(.plain)
            }.font(.system(size:12)).padding(.vertical,5)
            if rows.isEmpty {
                Text(board.chats == nil ? "暂时无法读取 Codex" : "暂无符合条件的对话").font(.system(size:12))
            }
            ForEach(rows) { chat in
                Button {
                    if let url = URL(string:"codex://threads/"+chat.id) { NSWorkspace.shared.open(url) }
                } label: {
                    HStack {
                        Text(chat.name).lineLimit(1)
                        Spacer()
                        Image(systemName:"arrow.up.right")
                    }.padding(.horizontal,10).frame(height:36)
                     .background(.white.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
                }.buttonStyle(.plain).font(.system(size:13)).help(chat.name)
            }
        }.padding(.horizontal,2)
    }
    var activity: some View {
        let active = board.running
        let unseen = board.log.filter { $0.unread && $0.info.code != "running" }
        return VStack(alignment:.leading,spacing:9) {
            if !active.isEmpty {
                Text("任务执行中").font(.system(size:12,weight:.semibold))
                ForEach(active.indices,id: \.self) { i in
                    let task = active[i]
                    HStack {
                        Text(task.title).font(.system(size:13,weight:.semibold)).lineLimit(1)
                        Spacer(minLength:4)
                        Text(task.source + " · " + board.formatted(task.scheduledAt,compact:true))
                            .foregroundColor(quiet).font(.system(size:11)).monospacedDigit()
                    }.padding(.horizontal,10).frame(height:36)
                        .background(.white.opacity(0.12),in:RoundedRectangle(cornerRadius:12))
                        .help(task.title + " · 排程或请求时间")
                }
            }
            if !unseen.isEmpty {
                Button { board.showResults() } label: {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(Array(unseen.prefix(2))) { entry in
                            HStack {
                                Text(entry.title).lineLimit(1)
                                Spacer(minLength:4)
                                Text(entry.info.label).foregroundColor(entry.info.tint)
                            }.font(.system(size:12,weight:.medium))
                        }
                    }.padding(11).background(.white.opacity(0.09),in:RoundedRectangle(cornerRadius:14))
                }.buttonStyle(.plain)
            }
            if !board.items.isEmpty { rows }
            else if !board.upcoming.isEmpty {
                Text("接下来").font(.system(size:13,weight:.semibold))
                nextRows
            }
        }.padding(.horizontal,2)
    }
    func schedule(_ first: NextTask) -> some View {
        VStack(spacing:0) {
            ZStack(alignment:.leading) {
                HarborArt().frame(width:316,height:136).offset(y:1).saturation(0.58).opacity(0.34)
                VStack(alignment:.leading,spacing:7) {
                    Text("暂无异常  ·  监测 " + String(board.monitored) + " 项")
                        .font(.system(size:12,weight:.medium)).foregroundColor(Color(0xEAF1FF))
                    Text("接下来").font(.system(size:20,weight:.semibold))
                    Text(first.countdown(now:board.now)).font(.system(size:12,weight:.medium))
                        .foregroundColor(mint).monospacedDigit()
                }.padding(.leading,17)
            }.frame(width:316,height:90).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
            Spacer().frame(height:6)
            if forPrint {
                nextRows.frame(maxHeight:.infinity,alignment:.top)
            } else {
                ScrollView(showsIndicators:false) { nextRows }
            }
        }
    }
    var nextRows: some View {
        let list = forPrint ? Array(board.upcoming.prefix(board.running.isEmpty && board.unreadCount == 0 ? 3 : 2)) : board.upcoming
        let snapshot = Date(timeIntervalSince1970: Double(board.now))
        return VStack(spacing:0) {
            ForEach(list.indices,id: \.self) { i in
                let row = list[i]
                HStack(spacing:7) {
                    Text(row.timeLabel(now:snapshot)).font(.system(size:12,weight:.medium)).monospacedDigit()
                        .foregroundColor(row.scheduledAt == list.first?.scheduledAt ? mint : quiet)
                        .frame(width:70,alignment:.leading)
                    Text(row.title).lineLimit(1).font(.system(size:13,weight:.medium))
                        .frame(maxWidth:.infinity,alignment:.leading)
                    Text((row.approximate == true ? "约 · " : "") + row.source)
                        .lineLimit(1).font(.system(size:11)).foregroundColor(quiet).fixedSize()
                }.padding(.horizontal,6).frame(height:40)
                    .overlay(alignment:.bottom) {
                        if i != list.indices.last { Color.white.opacity(0.08).frame(height:1) }
                    }
                    .help(row.title + " · " + row.timeLabel(now:snapshot) + (row.approximate == true ? " 左右" : "") + " · " + row.source)
            }
        }
    }
    var empty: some View {
        ZStack(alignment:.leading) {
            HarborArt()
            if let alarm = board.alarm, !board.history {
                VStack(alignment:.leading,spacing:9) {
                    Label("检查受阻",systemImage:"exclamationmark.triangle.fill")
                        .font(.system(size:17,weight:.semibold)).foregroundColor(amber)
                    Text(alarm).font(.system(size:12)).lineSpacing(2).frame(width:176,alignment:.leading)
                    Button("查看记录 ›") { board.reveal() }.buttonStyle(.plain).font(.system(size:12)).foregroundColor(mint)
                }.padding(.leading,19)
            } else {
                VStack(alignment:.leading,spacing:9) {
                    Text(board.history ? "暂无处理记录" : "暂无异常")
                        .font(.system(size:23,weight:.semibold))
                    Text(board.history ? "处理过的任务会留在这里" : "正在监测 \(board.monitored) 项任务")
                        .font(.system(size:13,weight:.medium)).foregroundColor(Color(0xD2E5EF))
                }.padding(.leading,21).offset(y:-8)
            }
        }.frame(width:316,height:158).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
    }
    func warning(_ message: String) -> some View {
        Button(action: board.reveal) {
            Label(message,systemImage:"exclamationmark.circle").font(.system(size:11))
                .lineLimit(1).foregroundColor(amber).frame(maxWidth:.infinity,alignment:.leading)
        }.buttonStyle(.plain).padding(.bottom,7).help(message)
    }
    var rows: some View {
        VStack(spacing:8) {
            ForEach(board.items) { item in
                row(item)
            }
        }
    }
    func color(_ item: Incident) -> Color {
        board.history ? mint : (item.severity=="failure" ? coral : amber)
    }
    func badge(_ item: Incident) -> some View {
        let kind = board.history ? "已处理" : (item.severity=="failure" ? "失败" : "待核对")
        return HStack(spacing:5) {
            Circle().fill(color(item)).frame(width:6,height:6)
            Text(kind).font(.system(size:11,weight:.semibold)).foregroundColor(color(item))
            Text("·  "+item.reason.replacingOccurrences(of:"，待核对",with:"")).foregroundColor(quiet).font(.system(size:11)).lineLimit(1)
            Spacer()
            Text(item.source+"   "+board.formatted(item.scheduledAt)).foregroundColor(quiet)
                .font(.system(size:11)).monospacedDigit().lineLimit(1)
        }
    }
    func outcomeLine(_ result: Outcome) -> some View {
        HStack(spacing:5) {
            Image(systemName:result.symbol)
            Text(result.label).fontWeight(.semibold).fixedSize()
            Text("· " + result.detail).foregroundColor(light).lineLimit(1)
            Spacer(minLength:0)
            if !result.stamp.isEmpty { Text(result.stamp).monospacedDigit().fixedSize() }
        }.font(.system(size:11)).foregroundColor(result.tint)
            .padding(.horizontal,7).frame(height:23)
            .background(result.tint.opacity(0.10),in:RoundedRectangle(cornerRadius:7))
            .help(result.label + " · " + result.detail)
    }
    func requestButton(_ item: Incident, _ route: RequestRoute) -> some View {
        let sending = board.busy == item.id
        let sent = !route.receipt.isEmpty
        let handoff = !sent && route.feedback?.code == "blocked" && board.selected == nil
        let tone = sent ? quiet : (route.retry ? amber : mint)
        return Button {
            if sent { board.openChat(item) }
            else if handoff { board.handoff(item,shown:route) }
            else { board.sendRequest(item,shown:route) }
        } label: {
            Label(sending ? "连接中…" : (handoff ? "复制并打开" : route.label),
                  systemImage:sent ? "arrow.up.right" : (handoff ? "doc.on.doc" : "paperplane.fill"))
                .font(.system(size:11,weight:.semibold))
                .padding(.horizontal,9).padding(.vertical,7)
                .foregroundColor(tone).background(tone.opacity(0.13),in:Capsule())
        }.buttonStyle(.plain).disabled(board.busy != nil)
         .help(handoff ? "仅复制请求并打开原对话，需要你粘贴发送" : sent ? "打开对话核对结果" : "点击即发送给「" + route.destination + "」\n" + route.prompt)
    }
    func markButton(_ item: Incident) -> some View {
        Button { board.mark(item) } label: {
            Label(board.history ? "恢复" : "已处理",systemImage: board.history ? "arrow.uturn.backward" : "checkmark")
                .font(.system(size:11,weight:.semibold)).padding(.horizontal,9).padding(.vertical,7)
                .foregroundColor(mint).background(mint.opacity(0.12),in:Capsule())
        }.buttonStyle(.plain).disabled(board.busy == item.id)
         .help(board.history ? "将提醒放回待处理" : "仅标记为已处理，不重跑任务")
    }
    func row(_ item: Incident) -> some View {
        let target = board.route(item)
        return VStack(alignment:.leading,spacing:6) {
            badge(item)
            HStack(spacing:5) {
                Button { board.selected = item.id } label: {
                    Text(item.title).font(.system(size:15,weight:.semibold)).lineLimit(1)
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看详情与请求内容 · "+item.title)
                if let r = target, !board.history && r.receipt.isEmpty {
                    requestButton(item,r)
                }
                markButton(item)
            }
            if let r = target {
                if board.busy == item.id {
                    Text("正在连接 · 短暂占用时会自动再试连接").font(.system(size:11)).foregroundColor(amber)
                } else if let result = r.feedback { outcomeLine(result) }
                HStack(spacing:6) {
                Button { board.openChat(item) } label: {
                    HStack(spacing:5) {
                        Image(systemName:"arrow.up.right.square")
                        Text("打开对话").fixedSize()
                        Text("· " + (board.actionNote[item.id] ?? r.destination))
                            .foregroundColor(quiet).lineLimit(1)
                    }.font(.system(size:11.5)).foregroundColor(mint)
                }.buttonStyle(.plain).help(board.actionNote[item.id] ?? "打开「" + r.destination + "」，不发送")
                    if r.feedback?.code == "blocked" && r.receipt.isEmpty && !board.history {
                        Spacer(minLength:0)
                        Button("重试发送") { board.sendRequest(item,shown:r) }
                            .buttonStyle(.plain).foregroundColor(amber).font(.system(size:11,weight:.semibold))
                            .fixedSize().disabled(board.busy != nil).help("重新连接，空闲后发送一次")
                    }
                }
            } else {
                Button { board.selected = item.id } label: {
                    Text(item.action).font(.system(size:12)).foregroundColor(quiet).lineLimit(1)
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal,14).frame(height:target?.feedback == nil ? 101 : 124)
            .background(Color.white.opacity(0.075),in:RoundedRectangle(cornerRadius:17))
            .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(Color.white.opacity(0.06)))
    }
    func detail(_ item: Incident) -> some View {
        let target = board.route(item)
        return VStack(alignment:.leading,spacing:10) {
            badge(item)
            Text(item.title).font(.system(size:16,weight:.semibold)).lineLimit(2).textSelection(.enabled)
            if let r = target {
                Button { board.openChat(item) } label: {
                    Label("打开对话 · " + r.destination,systemImage:"arrow.up.right.square")
                        .lineLimit(1).foregroundColor(mint).font(.system(size:12))
                }.buttonStyle(.plain)
                if board.busy == item.id {
                    Text("正在连接 · 短暂占用时会自动再试连接").font(.system(size:11)).foregroundColor(amber)
                } else if let result = r.feedback { outcomeLine(result) }
                if let note = board.actionNote[item.id] {
                    Text(note).foregroundColor(amber).font(.system(size:11)).lineLimit(2)
                } else if r.receipt.isEmpty {
                    Text("点击发送会开启一轮 Codex 对话").foregroundColor(amber).font(.system(size:11))
                }
            }
            let body = Text(target.flatMap {
                if ["sent","unknown","manual"].contains($0.receipt) {
                    return "上方是本次请求的进度。请到原对话查看完整回复，确认后再点已处理。"
                }
                return $0.receipt == "locked" ? "状态已变化或暂不可用，请直接查看原对话。" : $0.prompt
            } ?? item.action)
                .font(.system(size:12)).foregroundColor(quiet).lineSpacing(3)
                .frame(maxWidth:.infinity,alignment:.leading)
            if forPrint {
                body.frame(maxHeight:.infinity,alignment:.topLeading)
            } else {
                ScrollView { body.textSelection(.enabled) }
            }
            HStack(spacing:6) {
                Button(board.copied ? "已复制" : (target?.receipt.isEmpty != true ? "复制任务名" : "复制请求")) {
                    board.copy(item, request:target?.receipt.isEmpty == true)
                }.buttonStyle(.plain).font(.system(size:12)).foregroundColor(quiet)
                Spacer()
                if let r = target, !board.history { requestButton(item,r) }
                markButton(item)
            }
        }.padding(14).background(Color.white.opacity(0.05),in:RoundedRectangle(cornerRadius:17))
    }
    var resultRows: some View {
        VStack(spacing:8) {
            ForEach(board.log) { row in
                Button { board.openResult(row) } label: {
                    VStack(alignment:.leading,spacing:7) {
                        HStack(spacing:5) {
                            Text(row.title).font(.system(size:14,weight:.semibold)).lineLimit(1)
                            Spacer(minLength:0)
                            Image(systemName:"arrow.up.right").foregroundColor(mint)
                        }
                        Text((row.retry ? "重试" : "核对") + "  ·  原计划 " + board.formatted(row.scheduled))
                            .font(.system(size:11)).monospacedDigit().foregroundColor(quiet)
                        outcomeLine(row.info)
                    }.padding(.horizontal,12).frame(height:98)
                        .background(Color.white.opacity(0.075),in:RoundedRectangle(cornerRadius:17))
                }.buttonStyle(.plain).help("查看原对话 · " + row.info.detail)
            }
        }
    }

    var footer: some View {
        HStack(spacing:7) {
            Circle().fill(board.alarm == nil ? mint : amber).frame(width:6,height:6)
            Text(board.lastCheck).font(.system(size:11)).monospacedDigit().foregroundColor(quiet)
            if !board.preview {
                Spacer(minLength:0)
                Button { if board.showLog { board.showLog = false } else { board.showResults() } } label: {
                    HStack(spacing:4) {
                        Image(systemName:"tray.full")
                        Text(board.showLog ? "返回" : "处理结果")
                        if board.unreadCount > 0 {
                            Text(String(board.unreadCount)).fontWeight(.bold)
                        }
                    }.font(.system(size:12)).foregroundColor(board.unreadCount > 0 ? amber : mint)
                }.buttonStyle(.plain).help("查看发送进度和最终结果")
            }
            Spacer()
            Button { board.flip() } label: {
                HStack(spacing:5) {
                    Image(systemName:board.history ? "tray" : "clock.arrow.circlepath")
                    Text(board.history ? "待处理  \(board.totalOpen)" : "已处理  \(board.totalDone)")
                    Image(systemName:"chevron.right").font(.system(size:9,weight:.medium))
                }.font(.system(size:12,weight:.medium)).foregroundColor(quiet)
            }.buttonStyle(.plain)
        }.padding(.horizontal,6)
    }
}
