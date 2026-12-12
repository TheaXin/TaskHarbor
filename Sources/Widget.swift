import SwiftUI

private let light = Color(0xF4F7FB)
private let quiet = Color(0xABC1CD)
private let mint = Color(0x76E4C5)
private let amber = Color(0xFFCB7B)
private let coral = Color(0xFF947C)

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
            header.frame(height:52)
            if let alarm = board.alarm, !board.items.isEmpty {
                warning(alarm)
            }
            if let item = board.items.first(where: { $0.id == board.selected }) {
                detail(item)
            } else if let first = board.upcoming.first {
                schedule(first)
            } else if board.items.isEmpty {
                empty
            } else if forPrint || (board.items.count<=2 && board.alarm == nil) {
                rows.frame(maxHeight:.infinity,alignment:.top)
            } else {
                ScrollView(.vertical,showsIndicators:true) { rows }
            }
            footer.frame(height:44)
        }
        .padding(.horizontal,14)
        .frame(width:372,height:board.panelHeight)
        .background(LinearGradient(colors:[Color(0x192C3A),Color(0x101D29)],startPoint:.topLeading,endPoint:.bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius:23,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:23,style:.continuous).strokeBorder(Color.white.opacity(0.14)))
        .foregroundColor(light).environment(\.colorScheme,.dark)
    }
    var header: some View {
        HStack(spacing:5) {
            if board.selected != nil {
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
            ToolButton(icon:board.pinned ? "pin.fill" : "pin",tip:board.pinned ? "取消置顶" : "置顶显示",
                       tint:board.pinned ? mint : quiet,run:board.changePin)
            ToolButton(icon:board.didRefresh ? "checkmark" : "arrow.clockwise",tip:"重新读取本地记录，不重新执行任务"){
                board.refresh(manual:true)
            }
            ToolButton(icon:"ellipsis",tip:"更多选项",run:board.showMenu)
        }.padding(.horizontal,4)
    }
    func schedule(_ first: NextTask) -> some View {
        VStack(spacing:0) {
            ZStack(alignment:.leading) {
                HarborArt().frame(width:344,height:148).offset(y:1)
                VStack(alignment:.leading,spacing:7) {
                    Text("暂无异常  ·  监测 " + String(board.monitored) + " 项")
                        .font(.system(size:12,weight:.medium)).foregroundColor(Color(0xC7E2E8))
                    Text("接下来").font(.system(size:20,weight:.semibold))
                    Text(first.countdown(now:board.now)).font(.system(size:12,weight:.medium))
                        .foregroundColor(mint).monospacedDigit()
                }.padding(.leading,17)
            }.frame(width:344,height:98).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
            Spacer().frame(height:6)
            if board.upcoming.count <= 3 || forPrint {
                nextRows
            } else {
                ScrollView(showsIndicators:true) { nextRows }
            }
        }
    }
    var nextRows: some View {
        let list = forPrint ? Array(board.upcoming.prefix(3)) : board.upcoming
        let snapshot = Date(timeIntervalSince1970: Double(board.now))
        return VStack(spacing:0) {
            ForEach(list.indices,id: \.self) { i in
                let row = list[i]
                HStack(spacing:7) {
                    Text(row.timeLabel(now:snapshot)).font(.system(size:12,weight:.medium)).monospacedDigit()
                        .foregroundColor(row.scheduledAt == list.first?.scheduledAt ? mint : quiet)
                        .frame(width:76,alignment:.leading)
                    Text(row.title).lineLimit(1).font(.system(size:13,weight:.medium))
                        .frame(maxWidth:.infinity,alignment:.leading)
                    Text((row.approximate == true ? "约 · " : "") + row.source)
                        .lineLimit(1).font(.system(size:11)).foregroundColor(quiet).fixedSize()
                }.padding(.horizontal,6).frame(height:38)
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
        }.frame(width:344,height:158).clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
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
    func row(_ item: Incident) -> some View {
        VStack(alignment:.leading,spacing:6) {
            badge(item)
            HStack(spacing:5) {
                Button { board.selected = item.id } label: {
                    VStack(alignment:.leading,spacing:5) {
                        Text(item.title).font(.system(size:15,weight:.semibold)).lineLimit(1)
                        Text(item.action).font(.system(size:12)).foregroundColor(quiet).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看详情 · "+item.title)
                Button { board.mark(item) } label: {
                    Label(board.history ? "恢复" : "已处理",systemImage: board.history ? "arrow.uturn.backward" : "checkmark")
                        .font(.system(size:11,weight:.semibold)).padding(.horizontal,10).padding(.vertical,7)
                        .foregroundColor(mint).background(mint.opacity(0.12),in:Capsule())
                }.buttonStyle(.plain).help(board.history ? "将提醒放回待处理" : "仅标记为已处理，不重跑任务")
            }
        }.padding(.horizontal,14).frame(height:105)
            .background(Color.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.white.opacity(0.06)))
    }
    func detail(_ item: Incident) -> some View {
        VStack(alignment:.leading,spacing:11) {
            badge(item)
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    Text(item.title).font(.system(size:16,weight:.semibold)).textSelection(.enabled)
                    Text(item.action).font(.system(size:13)).foregroundColor(quiet).lineSpacing(2)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack {
                Button(board.copied ? "已复制" : "复制任务名") { board.copy(item) }
                Spacer()
                Button(board.history ? "恢复为待处理" : "标记为已处理") { board.mark(item) }
                    .buttonStyle(.borderedProminent).tint(Color(0x147761))
            }
        }.padding(14).background(Color.white.opacity(0.05),in:RoundedRectangle(cornerRadius:14))
    }
    var footer: some View {
        HStack(spacing:7) {
            Circle().fill(board.alarm == nil ? mint : amber).frame(width:6,height:6)
            Text(board.lastCheck).font(.system(size:12)).monospacedDigit().foregroundColor(quiet)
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
