import SwiftUI
import AppKit

private struct Frost: NSViewRepresentable {
    func makeNSView(context:Context)->NSView {
        // Resolve AppKit's glass material at runtime for builds using older SDKs.
        if #available(macOS 26.0,*),
           let cls=NSClassFromString("NSGlassEffectView") as? NSObject.Type,
           let glass=cls.perform(NSSelectorFromString("new"))?.takeRetainedValue() as? NSView,
           glass.responds(to:NSSelectorFromString("setCornerRadius:")) {
            glass.setValue(31.0,forKey:"cornerRadius")
            return glass
        }
        let v=NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.material = .popover
        v.state = .active
        return v
    }
    func updateNSView(_ view:NSView,context:Context){
        view.appearance=NSAppearance(named:.aqua)
    }
}

private struct HarborGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    @AppStorage("glassRGB") var rgb=0xFFFFFF
    @AppStorage("glassTransparency") var transparency=40.0
    let preview: Bool
    var body: some View {
        let fill=Color(UInt32(clamping:rgb))
        let alpha=1-min(100,max(0,transparency))/100
        let edge=min(1,alpha*20)
        let rim=RoundedRectangle(cornerRadius:31,style:.continuous)
        return ZStack {
            if reduce || preview {
                fill
            } else if alpha>0 {
                Frost().opacity((0.48+0.38*alpha)*edge)
                fill.opacity(alpha)
            }
            if !reduce {
                LinearGradient(colors:[.white.opacity(0.24),.clear,.clear,.white.opacity(0.11)],startPoint:.topLeading,endPoint:.bottomTrailing).opacity(edge)
                rim.strokeBorder(.black.opacity(0.16),lineWidth:3).blur(radius:4).opacity(edge)
                rim.strokeBorder(LinearGradient(colors:[.white,.white.opacity(0.12),.white.opacity(0.85)],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1.4).opacity(edge)
                rim.inset(by:2).strokeBorder(.white.opacity(0.38),lineWidth:3).blur(radius:3).opacity(edge)
            }
        }.allowsHitTesting(false)
    }
}

private let light = Color.primary
private let quiet = Color.primary.opacity(0.82)
private let mint = Color.primary.opacity(0.96)
private let amber = Color(nsColor:NSColor(name:nil){a in a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .systemYellow : NSColor(red:0.52,green:0.26,blue:0,alpha:1)})
private let coral = Color(nsColor:.systemRed)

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
    @AppStorage("widgetWhiteText") private var whiteText=false
    @ObservedObject var board: Board
    var side:CGFloat = 344
    @StateObject private var todos=TodoList()
    @State private var pending:[PocketTask]=[]
    @State private var failure=false
    @State private var undo:Row=[:]
    @State private var note=""
    @State private var saving=false
    private func reloadGlance(){
        guard !forPrint && !board.preview else{return}
        if let rows=PocketTask.read(){

            pending=rows.filter{$0.rank>0 && !$0.monitor}.sorted{$0.rank>$1.rank}
            failure=false
        }else{failure=true}
        todos.reload()
    }
    var forPrint = false
    var body: some View {
        VStack(spacing:0) {
            header.frame(height:48).onAppear{reloadGlance()}.onChange(of:board.now){_ in reloadGlance()}
            if home { counts.frame(height:32).padding(.bottom,8) }
            if let alarm = board.alarm, (!board.items.isEmpty || home) {
                warning(alarm)
            }
            if let item = board.items.first(where: { $0.id == board.selected }) {
                detail(item)
            } else if home && board.chatTab == 3 {
                TodoPage(list:todos)
            } else if home && board.chatTab == 4 {
                HStack(spacing:6){
                    Circle().fill(board.alarm == nil ? mint : amber).frame(width:6,height:6)
                    Text("监测 "+String(board.monitored)+" 项")
                    Spacer()
                    Text(board.lastCheck).monospacedDigit()
                }.font(.system(size:11,weight:.medium)).foregroundColor(quiet).padding(.horizontal,6).padding(.bottom,7)
                if !board.running.isEmpty {
                    if forPrint {activity} else {ScrollView(showsIndicators:false){activity}}
                } else if let first=board.upcoming.first {
                    schedule(first)
                } else {
                    Text(board.problem == nil ? "暂无即将开始的定时任务":"暂时无法读取定时任务").frame(maxHeight:.infinity)
                }
            } else if home && board.chatTab != 0 {
                if forPrint { conversationList.frame(maxHeight:.infinity,alignment:.top) }
                else { ScrollView(.vertical,showsIndicators:false) { conversationList } }
            } else if home && !forPrint && (!pending.isEmpty || !board.items.isEmpty || failure) {
                pocket
            } else if home && !forPrint {
                VStack(spacing:12){
                    Image(systemName:"checkmark.circle").font(.title)
                    Text("暂无待处理事项")
                    Button("查看定时任务  ›"){board.chatTab=4}.buttonStyle(.plain).foregroundColor(mint)
                }.frame(maxHeight:.infinity)
            } else if board.items.isEmpty {
                empty.frame(maxHeight:.infinity)
            } else if (!home && (forPrint || (board.items.count<=2 && board.alarm == nil))) || (forPrint && board.items.count == 1) {
                rows.frame(maxHeight:.infinity,alignment:.top)
            } else {
                ScrollView(.vertical,showsIndicators:false) { rows }
            }
            HStack(spacing:4) {
                ToolButton(icon:"arrow.up.right",tip:"打开 TaskHarbor 工作台"){ Desk.open() }
                footer
            }.padding(.trailing,board.positionLocked || forPrint ? 0:17).frame(height:36)
        }
        .padding(.horizontal,14)
        .frame(width:side,height:side)

        .shadow(color:.black.opacity(whiteText ? 0.62 : 0),radius:1.1,y:0.6)
        .background(HarborGlass(preview:forPrint).environment(\.colorScheme,.light))
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("HarborDeskChanged"))){_ in reloadGlance()}
        .clipShape(RoundedRectangle(cornerRadius:31,style:.continuous))
        .foregroundColor(light).environment(\.colorScheme,whiteText ? .dark:.light)
    }
    var header: some View {
        HStack(spacing:5) {
            if board.selected != nil {
                ToolButton(icon:"chevron.left",tip:"返回列表"){ board.selected = nil }
                Text("任务详情").font(.system(size:16,weight:.semibold))
            } else {
                Image(systemName:"water.waves").font(.system(size:19,weight:.bold)).foregroundColor(mint)
                    .padding(.trailing,3)
                Button(board.history ? "已处理" : "TaskHarbor",action:board.editLayout).buttonStyle(.plain).help("小组件设置").font(.system(size:15,weight:.semibold))
                if board.preview {
                    Button("退出演示"){board.demo()}.buttonStyle(.plain).font(.system(size:11,weight:.medium))
                        .foregroundColor(amber).padding(.horizontal,7).padding(.vertical,4)
                        .background(amber.opacity(0.12),in:Capsule())
                } else if home && !forPrint {
                    let n=pending.count+board.items.count
                    if n>0 {Text(String(n)+" 待处理").font(.system(size:11,weight:.semibold)).foregroundColor(amber).padding(.horizontal,8).padding(.vertical,4).background(.white.opacity(0.13),in:Capsule())}
                } else if !board.history, let chat = board.chatLabel, chat != "GPT 排程 0 项", board.totalOpen == 0 {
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
            ToolButton(icon:board.positionLocked ? "lock.fill" : "lock.open",tip:board.positionLocked ? "解锁位置和大小" : "锁定桌面位置和大小",
                       tint:board.positionLocked ? mint : quiet,run:board.changePin)
            ToolButton(icon:board.didRefresh ? "checkmark" : "arrow.clockwise",tip:"重新读取本地记录，不重新执行任务"){
                board.refresh(manual:true);reloadGlance()
            }
            ToolButton(icon:"ellipsis",tip:"更多选项",run:board.showMenu)
        }.padding(.horizontal,4)
    }
    var home: Bool {
        !board.history && !board.preview && board.selected == nil
    }
    var counts: some View {
        HStack(spacing:1){
            ForEach(forPrint ? Array(Board.tabs.indices) : board.tabOrder,id: \.self){ i in
                let n = i==3 ? todos.count : board.chats?.filter{ i==1 ? $0.active : $0.unread }.count
                let badge = (1...3).contains(i) ? (n.map{$0>0 ? " "+String(min(99,$0)):""} ?? " –") : ""
                Button {
                    board.chatTab=i
                    if i==3 {todos.reload()}
                    if i==1 || i==2 {board.updateChats()}
                } label:{
                    Text(Board.tabs[i]+badge)
                        .lineLimit(1).frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(Color.white.opacity(board.chatTab==i ? (whiteText ? 0.22:0.65):0),in:RoundedRectangle(cornerRadius:10))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(board.chatTab==i ? .isSelected:[])
            }
        }.font(.system(size:12,weight:.semibold)).padding(2)
         .background(.black.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
    }
    var conversationList: some View {
        let active = board.chatTab == 1
        let rows = (board.chats ?? []).filter { active ? $0.active : $0.unread }
        return VStack(spacing:6) {
            HStack {
                Text(active ? "正在处理的对话" : "未读对话").fontWeight(.semibold)
                Spacer()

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
                        .background(.black.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
                        .help(task.title + " · 排程或请求时间")
                }
            }
            if !board.upcoming.isEmpty {
                Text("接下来").font(.system(size:13,weight:.semibold))
                nextRows
            }
        }.padding(.horizontal,2)
    }
    func schedule(_ first: NextTask) -> some View {
        VStack(spacing:0) {
            if board.scheduleArt || forPrint {
                ZStack(alignment:.leading) {
                    Color.white.opacity(whiteText ? 0.10 : 0.55)
                        .overlay(alignment:.trailing){
                            HarborArt().frame(width:316,height:136).saturation(1.38).contrast(1.06).opacity(0.94)
                                .mask(LinearGradient(colors:[.clear,.black.opacity(0.12),.black,.black],startPoint:.leading,endPoint:.trailing))
                        }
                    VStack(alignment:.leading,spacing:7) {
                        Text("接下来").font(.system(size:20,weight:.semibold))
                        Text(first.countdown(now:board.now)).font(.system(size:12,weight:.medium))
                            .foregroundColor(mint).monospacedDigit()
                    }.padding(.leading,17)
                }.frame(width:side-28,height:70).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
            } else {
                HStack {
                    Text("接下来").fontWeight(.semibold)
                    Spacer()
                    Text(first.countdown(now:board.now)).monospacedDigit().foregroundColor(mint)
                }.font(.system(size:12)).padding(.horizontal,6).frame(height:24)
            }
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
                        if i != list.indices.last { Color.primary.opacity(0.12).frame(height:1) }
                    }
                    .help(row.title + " · " + row.timeLabel(now:snapshot) + (row.approximate == true ? " 左右" : "") + " · " + row.source)
            }
        }
    }
    var empty: some View {
        ZStack(alignment:.leading) {
            Color.white.opacity(whiteText ? 0.10 : 0.55).overlay(alignment:.trailing){HarborArt().frame(width:344,height:158).saturation(1.3).opacity(0.55).mask(LinearGradient(colors:[.clear,.black,.black],startPoint:.leading,endPoint:.trailing))}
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
                        .font(.system(size:13,weight:.medium)).foregroundColor(quiet)
                }.padding(.leading,21).offset(y:-8)
            }
        }.frame(width:side-28,height:158).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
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
        let ink = ["blocked","failed"].contains(result.code) ? coral : (["review","success","already"].contains(result.code) ? mint : amber)
        return HStack(spacing:5) {
            Image(systemName:result.symbol)
            Text(result.label).fontWeight(.semibold).fixedSize()
            Text("· " + result.detail).foregroundColor(light).lineLimit(1)
            Spacer(minLength:0)
            if !result.stamp.isEmpty { Text(result.stamp).monospacedDigit().fixedSize() }
        }.font(.system(size:11)).foregroundColor(ink)
            .padding(.horizontal,7).frame(height:23)
            .background(ink.opacity(0.10),in:RoundedRectangle(cornerRadius:7))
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
    @ViewBuilder var footer: some View {
        if home && board.chatTab==0 && !note.isEmpty {
            HStack{Text(note).font(.caption).lineLimit(1);Spacer()
                if !undo.isEmpty {Button("撤销"){writePocket(undo,restore:true)}.disabled(saving)}
                ToolButton(icon:"xmark",tip:"关闭提示"){note="";undo=[:]}
            }.buttonStyle(.plain)
        } else {normalFooter}
    }
    var normalFooter: some View {
        HStack(spacing:7) {
            Spacer()
            if board.selected == nil && (board.history || board.chatTab==0 || board.chatTab==4) {
                Button(board.history ? "‹ 返回" : "已处理  "+String(board.totalDone)+"  ›"){board.flip()}.buttonStyle(.plain)
            }

        }.padding(.horizontal,6)
    }
}
import SQLite3
private struct PocketTask:Identifiable {
 let id:Int,rev:Int,title:String,status:String,link:String,detail:String,rank:Int
 let later:Bool,monitor:Bool,source:String,updated:String,ended:Bool
 static func date(_ offset:Int)->String{
  let f=DateFormatter();f.dateFormat="yyyy-MM-dd"
  return f.string(from:Calendar.current.date(byAdding:.day,value:offset,to:Date())!)
 }
 @MainActor static func read()->[PocketTask]?{
  var db:OpaquePointer?,stmt:OpaquePointer?
  defer{sqlite3_finalize(stmt);sqlite3_close(db)}
  let file=Board.home.appendingPathComponent("hub2/work.db")
  guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK,
   sqlite3_prepare_v2(db,"SELECT id,rev,data FROM cards ORDER BY rev DESC",-1,&stmt,nil)==SQLITE_OK else{return nil}
  var rows=[PocketTask]()
  let today=date(0)
  while true{
   let result=sqlite3_step(stmt)
   if result==SQLITE_DONE{break}
   guard result==SQLITE_ROW,let bytes=sqlite3_column_blob(stmt,2),
    let d=(try? JSONSerialization.jsonObject(with:Data(bytes:bytes,count:Int(sqlite3_column_bytes(stmt,2))))) as? Row else{return nil}
   func value(_ k:String)->String{d[k] as? String ?? ""}
   let state=value("status"),due=value("due"),follow=value("follow")
   let ended=["完成","已验收","取消跟进","已恢复"].contains(state)
   let urgent = !due.isEmpty && due<=today
   let laterDate = !urgent && follow>today
   let score=(urgent ? 100:0)+(!follow.isEmpty && follow<=today ? 55:0)+(["异常":45,"待决策":40,"未见回执":35,"待验收":30,"未知":20,"收件":5][state] ?? 0)

   let hint=urgent ? (due==today ? "今天截止":"已逾期") : (!follow.isEmpty ? "今天跟进":value("owner"))
   rows.append(PocketTask(id:Int(sqlite3_column_int64(stmt,0)),rev:Int(sqlite3_column_int64(stmt,1)),title:value("title"),status:state,link:value("link"),detail:hint,rank:ended || laterDate ? 0:score,later: !urgent,monitor:value("origin").hasPrefix("monitor:"),source:value("source"),updated:String(value("updated").dropFirst(5).prefix(11)).replacingOccurrences(of:"T",with:" "),ended:ended))
  }
  return rows
 }
}
extension Widget {
 private func writePocket(_ args:Row,restore:Bool=false){
  guard !saving else{return}
  saving=true
  let root=Board.home
  DispatchQueue.global(qos:.userInitiated).async{
   let response=Desk.run(args,root) as? Row
   DispatchQueue.main.async{
    saving=false
    if let rev=response?["rev"],let id=response?["id"],let old=args["rev"]{
     undo=restore ? [:]:["op":"restore","id":id,"rev":rev,"seq":old]
     note=restore ? "已撤销":((args["fields"] as? [String:String])?["follow"] != nil ? "已移到明天":"已完成")
     NotificationCenter.default.post(name:Notification.Name("HarborChanged"),object:nil)
    }else{undo=[:];note=response?["error"] as? String ?? "未保存，请刷新"}
    reloadGlance()
   }
  }
 }
 private func taskLabel(_ title:String,_ state:String,_ hint:String,_ color:Color)->some View{
  VStack(alignment:.leading,spacing:3){
   Text(title).font(.system(size:13,weight:.semibold)).lineLimit(state=="待验收" && hint.isEmpty ? 2:1).multilineTextAlignment(.leading)
   if state != "待验收" || !hint.isEmpty {HStack(spacing:7){Text(state).foregroundColor(color);if !hint.isEmpty{Text(hint).foregroundColor(quiet)}}.font(.system(size:11)).lineLimit(1)}
  }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
 }
 private func compactIncident(_ item:Incident)->some View{
  HStack(spacing:5){
   Button{board.selected=item.id}label:{taskLabel(item.title,item.severity=="failure" ? "执行失败":"待核对",board.formatted(item.scheduledAt),amber)}.help(item.title+" · 查看详情与重试选项")
   if board.route(item) != nil {
    Button("原对话 ↗"){board.openChat(item)}.font(.system(size:11,weight:.medium)).padding(6).background(.white.opacity(0.13),in:Capsule())
   }
   ToolButton(icon:"chevron.right",tip:"查看任务详情"){board.selected=item.id}
  }.frame(height:42)
 }
 private func compactCard(_ c:PocketTask)->some View{
  HStack(spacing:4){
   Button{
    if let url=URL(string:c.link),url.scheme=="codex",url.host=="threads",UUID(uuidString:url.lastPathComponent) != nil {NSWorkspace.shared.open(url)}
    else{Desk.open()}
   }label:{taskLabel(c.title,c.status,c.detail,c.status=="待验收" ? mint:amber)}.help(c.title+(c.link.isEmpty ? " · 打开工作台":" · 打开原对话"))
   if c.status=="待决策" && c.link.hasPrefix("codex://threads/"){
    Button("去确认 ↗"){if let url=URL(string:c.link){NSWorkspace.shared.open(url)}}.buttonStyle(.plain).font(.caption)
   }
   if c.status=="待验收" || c.status=="收件"{
    Button(c.status=="待验收" ? "验收通过":"完成"){
     writePocket(["op":"update","id":c.id,"rev":c.rev,"fields":["status":c.status=="待验收" ? "已验收":"完成"]])
    }.font(.system(size:11,weight:.semibold)).padding(.horizontal,9).padding(.vertical,6).background(.white.opacity(0.15),in:Capsule()).disabled(saving)
   }
   if c.later{
    ToolButton(icon:"clock.arrow.circlepath",tip:"明天再看"){writePocket(["op":"update","id":c.id,"rev":c.rev,"fields":["follow":PocketTask.date(1)]])}.disabled(saving)
   }
  }.frame(height:42)
 }
 fileprivate var pocket:some View{
  ScrollView(.vertical,showsIndicators:false){
   VStack(spacing:0){
    if failure{Text("工作库暂不可用，请刷新").foregroundColor(amber)}
    ForEach(pending.filter{$0.rank>=40}){c in compactCard(c);Divider()}
    ForEach(board.items){item in compactIncident(item);Divider()}
    ForEach(pending.filter{$0.rank<40}){c in compactCard(c);Divider()}
    if board.items.isEmpty && pending.isEmpty && !failure{Text("暂时没有待处理的事").padding()}
   }.padding(.horizontal,5).buttonStyle(.plain)
  }.frame(maxHeight:.infinity)
 }
}

@MainActor private final class TodoList:ObservableObject {
    @Published var rows=[TodoItem]()
    @Published var error=""
    @Published var draft=""
    @Published var editing:TodoItem?
    @Published var completed=false
    private let store=TodoStore(file:Board.home.appendingPathComponent("hub2/work.db"))
    var count:Int {rows.filter{!$0.done}.count}
    func reload(){
        do{let current=try store.run(); if current != rows {rows=current}; if error=="读取失败，请刷新"{error=""}}
        catch{self.error="读取失败，请刷新"}
    }
    func save(){
        let title=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty else{return}
        do{
            if let item=editing {try store.change(item,title:title,done:item.done)}
            else{try store.add(title);completed=false}
            draft="";editing=nil;error="";reload()
        }catch{self.error="未保存，请刷新后重试"}
    }
    func toggle(_ item:TodoItem){
        do{
            try store.change(item,title:item.title,done:!item.done)
            if editing?.id==item.id {editing=nil;draft=""}
            error="";reload()
        }catch{self.error="状态已变化，请刷新"}
    }
}
private struct TodoPage:View {
    @ObservedObject var list:TodoList
    @FocusState private var focused:Bool
    private func beginInput(){
        NSApp.activate(ignoringOtherApps:true)
        if let panel=NSApp.windows.first(where:{$0 is NSPanel && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel)}) {panel.makeKeyAndOrderFront(nil)}
        focused=true
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            HStack(spacing:7){
                Image(systemName:list.editing==nil ? "plus":"pencil")
                TextField("添加待办，回车保存",text:$list.draft,prompt:Text("添加待办，回车保存").foregroundColor(quiet))
                    .textFieldStyle(.plain).font(.system(size:13)).focused($focused)
                    .onChange(of:focused){value in if value{beginInput()}}
                    .onSubmit{list.save()}
                    .onExitCommand{list.editing=nil;list.draft="";focused=false}
                if list.editing != nil {
                    ToolButton(icon:"xmark",tip:"取消编辑"){list.draft="";list.editing=nil}
                }
                ToolButton(icon:"arrow.up.circle.fill",tip:list.editing==nil ? "添加待办":"保存修改"){list.save()}
                    .disabled(list.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal,10).frame(height:36).background(Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:11))
            HStack{
                Button(list.completed ? "‹ 返回待办":"我的待办"){list.completed=false}
                Spacer()
                Button("已完成 "+String(list.rows.count-list.count)){list.completed.toggle()}
            }.font(.system(size:12,weight:.semibold)).padding(.horizontal,6)
            if !list.error.isEmpty {Text(list.error).font(.caption).foregroundColor(amber)}
            let visible=list.rows.filter{$0.done==list.completed}
            if visible.isEmpty {
                VStack(spacing:7){
                    Image(systemName:list.completed ? "checkmark.circle":"checklist").font(.system(size:22))
                    Text(list.completed ? "还没有已完成的待办":"暂无待办").font(.system(size:13))
                }.frame(maxWidth:.infinity,maxHeight:.infinity).foregroundColor(quiet)
            }else{
                ScrollView(showsIndicators:false){
                    LazyVStack(spacing:0){
                        ForEach(visible){item in
                            HStack(spacing:9){
                                Button{list.toggle(item)}label:{
                                    Image(systemName:item.done ? "checkmark.circle.fill":"circle").font(.system(size:18)).frame(width:26,height:32)
                                }.help(item.done ? "恢复待办":"标记完成").accessibilityLabel(item.done ? "恢复待办":"标记完成")
                                Text(item.title).strikethrough(item.done).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                                ToolButton(icon:"pencil",tip:"编辑待办"){
                                    list.editing=item;list.draft=item.title;beginInput()
                                }.disabled(!list.draft.isEmpty && list.editing?.id != item.id)
                            }.font(.system(size:13,weight:.medium)).padding(.vertical,4)
                            Divider()
                        }
                    }
                }
            }
        }.buttonStyle(.plain).padding(.horizontal,4).onAppear{list.reload()}
    }
}
