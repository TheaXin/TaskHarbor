import SwiftUI
import AppKit
typealias Row = [String:Any]
private func str(_ r:Row,_ k:String)->String { r[k] as? String ?? "" }
private func day(_ offset:Int=0)->String {
 let fmt=DateFormatter();fmt.dateFormat="yyyy-MM-dd"
 return fmt.string(from:Calendar.current.date(byAdding:.day,value:offset,to:Date())!)
}
private func stamp(_ t:Any?)->String {
 guard let seconds=t as? Double,seconds>0 else{return "未知"}
 let fmt=DateFormatter();fmt.dateFormat="MM/dd HH:mm";return fmt.string(from:Date(timeIntervalSince1970:seconds))
}
@MainActor enum Desk {
 static var window:NSWindow?
 static weak var board:Board?
 static func open(_ destination:String?=nil){
  if window == nil {
   let w=NSWindow(contentRect:NSRect(x:0,y:0,width:920,height:630),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
   w.title="任务港  ·  工作台";w.isReleasedWhenClosed=false
   w.contentView=NSHostingView(rootView:WorkspaceView());w.setContentSize(NSSize(width:920,height:630));w.center();window=w
  }
  NSApp.activate(ignoringOtherApps:true);window?.makeKeyAndOrderFront(nil)
  if let target=destination { DispatchQueue.main.async{NotificationCenter.default.post(name:Notification.Name("HarborNavigate"),object:target)} }
 }
 static func request(_ a:Row)->Any {
  return run(a,Board.home)
 }
 nonisolated static func run(_ a:Row,_ root:URL)->Any {
  let p=Process(),input=Pipe(),out=Pipe()
  guard configureHub(p,root,"native") else{return ["error":"工作台需要 Python 3.9 或更高版本"]}
  p.currentDirectoryURL=root;p.standardInput=input;p.standardOutput=out
  do {
   let bytes=try JSONSerialization.data(withJSONObject:a)
   try p.run();try input.fileHandleForWriting.write(contentsOf:bytes);try input.fileHandleForWriting.close()
   let data=out.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
   return try JSONSerialization.jsonObject(with:data)
  }catch{return ["error":"本机工作库不可用"]}
 }
}
private struct WorkspaceView:View {
 @State var cards:[Row]=[]; @State var chats:[Row]=[]; @State var history:[Row]=[]
 @State var feed:Row=[:]; @State var record:Row=[:]
 @State var tab="跟进中"; @State var search=""; @State var quick=""; @State var notice=""; @State var origin=""
 @State var editing=false
 @State var expanded=false
 @State var activeCard:Int?
 @State var change=""
 @State var draft:[String:String]=[:]
 let labels=["任务","项目","来源","需求人","执行人","跟进人","下一步","截止日","下次跟进","尚欠清单","原对话链接","交付物或网址"]
 let keys=["title","project","source","requester","owner","follower","next","due","follow","missing","link","output"]
 @State var states:[String]=[]
 @State var loading=false
 @State var generation=UUID()
 func refresh(){
  let token=UUID(),root=Board.home
  generation=token;loading=true
  DispatchQueue.global(qos:.userInitiated).async{
   let response=Desk.run(["op":"home"],root)
   DispatchQueue.main.async{
    guard generation==token else{return}
    loading=false
    guard let r=response as? Row,let c=r["cards"] as? [Row] else{notice="暂时无法读取，保留上次记录";return}
  NotificationCenter.default.post(name:Notification.Name("HarborDeskChanged"),object:nil)
  cards=c;chats=r["chats"] as? [Row] ?? [];states=r["states"] as? [String] ?? [];feed=r["feed"] as? Row ?? [:]
   }
  }
 }
 func matches(_ c:Row,_ t:String)->Bool {
  let s=str(c,"status"),end=["完成","已验收","取消跟进","已恢复"].contains(s)
  switch t {
  case "跟进中":return !end
  case "等谁":return ["部分收到","等回复"].contains(s)
  case "异常":return ["异常","未见回执","未知"].contains(s)
  case "今天跟进":return !end && !str(c,"follow").isEmpty && str(c,"follow")<=day()
  case "已结束":return end
  case "全部":return true
  default:return s==t
  }
 }
 func rank(_ c:Row)->Int {
  let s=str(c,"status"),due=str(c,"due"),late = !due.isEmpty && due<=day()
  if !matches(c,"跟进中") || (!late && str(c,"follow")>day()){return -1}
  let weight=["异常":45,"待决策":40,"待验收":30,"未见回执":35,"未知":20]
  return (late ? 100:0)+(matches(c,"今天跟进") ? 55:0)+(weight[s] ?? (s=="收件" ? 5:0))
 }
 func edit(_ c:Row){
  expanded=false;change="";record=c;draft=c.compactMapValues{$0 as? String};origin=UUID().uuidString
  if draft["status"]==nil {draft["status"]="收件"}
  history=[]
  if let id=c["id"] { history=Desk.request(["op":"history","id":id]) as? [Row] ?? [] }
  undo=[:];notice="";activeCard=c["id"] as? Int;editing=true
 }
 func commit(_ action:String="",seq:Int?=nil){
  if !action.isEmpty{draft["status"]=action}
  let fields=draft.filter{keys.contains($0.key) || $0.key=="status"}
  var a:Row=["op":"create","origin":(draft["link"] ?? "").isEmpty ? origin:draft["link"]!,"fields":fields]
  if let id=record["id"],let rev=record["rev"] {a["op"]="update";a["id"]=id;a["rev"]=rev}
  if let seq {a["op"]="restore";a["seq"]=seq}
  let r=Desk.request(a) as? Row ?? [:]
  guard r["id"] != nil else {notice=str(r,"error");return}
  editing=false;notice="已保存 · "+str(r,"title");refresh()
 }
 func binding(_ k:String)->Binding<String>{Binding(get:{draft[k] ?? ""},set:{draft[k]=$0})}
 @ViewBuilder func jump(_ path:String,_ title:String)->some View{
  if let url=URL(string:path),["https","http","codex"].contains(url.scheme ?? "") {Link(title,destination:url)}
  else if path.hasPrefix("/") { Button(title){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])} }
 }
 func parse(){
  if editing && record["id"] == nil {notice="请重新打开记录";return}
  let text=(editing ? change:quick).trimmingCharacters(in:.whitespacesAndNewlines)
  guard !text.isEmpty else{return}
  var args:Row=["op":"quick","text":text]
  if editing {args["id"]=record["id"];args["rev"]=record["rev"]}
  let r=Desk.request(args) as? Row ?? [:]
  guard r["id"] != nil else{notice=str(r,"error");return}
  if !editing {quick="";adding=false;tab="跟进中"}
  undo=[:];editing=false;search="";notice="已记录 · "+str(r,"status")+"   "+summary(r);refresh()
 }
 func summary(_ c:Row)->String{
  var parts=[String]()
  if let t=c["lastEvent"] {parts.append(stamp(t))}
  for k in ["project","source","owner","missing","next","reason","due","follow"] {
   let value=str(c,k)
   if !value.isEmpty && !(k=="reason" && value=="未见回执，待核对") {parts.append((["owner":"执行人 ","due":"截止 ","follow":"跟进 ","missing":"尚欠 "][k] ?? "")+value)}
  }
  if let n=c["count"] as? Int,n>0 {parts.append("失败 "+String(n)+" 次")}
  return parts.joined(separator:" · ")
 }
 @State var hover:Int?
 @State var showingHistory=false
 @FocusState var focus:Int?
 let ocean=Color(0x3166CE)
 func tint(_ s:String)->Color {
  switch s {
  case "待验收":return Color(0x7255C3)
  case "异常","失败","中断":return Color(0xC44144)
  case "未见回执","待决策","未知":return Color(0xB05A15)
  case "已验收","完成","已恢复":return Color(0x17826C)
  default:return ocean
  }
 }
 func badge(_ s:String)->some View {
  Text(s).font(.system(size:11,weight:.semibold)).foregroundColor(tint(s)).padding(.horizontal,9).padding(.vertical,5).background(tint(s).opacity(0.1),in:Capsule()).fixedSize()
 }
 func action(_ c:Row)->String {
  if matches(c,"已结束"){return "重新跟进"}
  switch str(c,"status"){
  case "待验收":return "验收通过"
  case "未见回执","未知","异常":return "已核实完成"
  case "等回复","部分收到":return "已收齐，待验收"
  default:return "标记完成"
  }
 }
 func apply(_ c:Row){
  let a=action(c)
  if a=="已收齐，待验收"{draft["missing"]="";draft["follow"]="";draft["next"]="验收交付物"}
  commit(["重新跟进":"执行中","验收通过":"已验收","已收齐，待验收":"待验收"][a] ?? "完成")
 }
 var editor:some View{
  VStack(alignment:.leading,spacing:16){
   HStack{badge(str(record,"status"));Spacer()
    Button{editing=false}label:{Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(.secondary)}.keyboardShortcut(.cancelAction).help("关闭详情")
   }.buttonStyle(.plain)
   ScrollView{
    VStack(alignment:.leading,spacing:16){
     Text(str(record,"title")).font(.system(size:20,weight:.bold)).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
     Text(summary(record)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
     if !str(record,"output").isEmpty{Text(str(record,"output")).textSelection(.enabled).lineLimit(8)}
     HStack{jump(conversation(record),"打开原对话 ↗");jump(str(record,"output"),"查看成果 ↗")}.buttonStyle(.link)
     Divider()
     if !expanded {
      Text("更新进度").font(.headline)
      HStack{
       TextField("例如，乙店已交",text:$change).textFieldStyle(.plain).onSubmit{parse()}
       Button{parse()}label:{Image(systemName:"arrow.up.circle.fill").font(.title2)}.buttonStyle(.plain).disabled(change.isEmpty).help("更新")
      }.padding(10).background(ocean.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
      if !matches(record,"已结束"){
       Button{draft["follow"]=day(1);commit()}label:{Label("明天跟进",systemImage:"calendar.badge.clock")}
       Button{
        let t=draft["missing"] ?? ""
        NSPasteboard.general.clearContents();NSPasteboard.general.setString("麻烦跟进「"+str(record,"title")+"」"+(t.isEmpty ? "，请告知最新进度。":"，还欠"+t+"。"),forType:.string)
        notice="催办文案已复制"
       }label:{Label("复制催办文案",systemImage:"doc.on.doc")}
      }
     }
     Divider()
     DisclosureGroup("编辑信息",isExpanded:$expanded){
      VStack(alignment:.leading,spacing:9){
       Picker("状态",selection:binding("status")){ForEach(states,id:\.self){Text($0)}}
       ForEach(keys.indices,id:\.self){i in
        HStack{Text(labels[i]).font(.caption).frame(width:70,alignment:.leading);TextField(["due","follow"].contains(keys[i]) ? "YYYY-MM-DD":"可选",text:binding(keys[i])).textFieldStyle(.roundedBorder)}
       }
      }.padding(.top,8)
     }
     DisclosureGroup("更新记录",isExpanded:$showingHistory){
      ForEach(history.indices,id:\.self){i in
       let h=history[i],d=h["data"] as? Row ?? [:]
       HStack{VStack(alignment:.leading){Text(str(d,"status"));Text(String(str(h,"time").dropFirst(5).prefix(11)).replacingOccurrences(of:"T",with:" ")+" · "+str(h,"actor")).foregroundStyle(.secondary).font(.caption)};Spacer();if i>0{Button("恢复此版"){commit(seq:h["seq"] as? Int)}}}.padding(.top,8)
      }
     }
    }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
   }
   HStack{
    if expanded {Button("保存修改"){commit()}.buttonStyle(.borderedProminent)}
    else if !change.isEmpty{Button("更新进度"){parse()}.buttonStyle(.borderedProminent)}
    else {
     Button(action(record)){apply(record)}.buttonStyle(.borderedProminent)
     Spacer()
     Menu("更多"){
      Button("提交验收"){commit("待验收")}
      Button("重新跟进"){commit("执行中")}
      Button("仅取消本机跟进"){commit("取消跟进")}
     }.fixedSize()
    }
   }.controlSize(.large)
  }.padding(20).frame(width:322).background(Color(nsColor:.controlBackgroundColor))
 }
 let sections=["跟进中","今天跟进","待决策","待验收","等谁","异常","收件","已结束","全部","AI 监控"]
 @State var undo:Row=[:]
 @State var adding=false
 func name(_ s:String)->String{["跟进中":"待我处理","等谁":"等回复","异常":"需核对","收件":"收件箱","全部":"全部任务"][s] ?? s}
 func select(_ s:String){tab=s;search="";editing=false;notice="";adding=false}
 func direct(_ c:Row,_ later:Bool){
  guard let id=c["id"],let rev=c["rev"] else{return}
  let patch=later ? ["follow":day(1)]:["status":str(c,"status")=="待验收" ? "已验收":"完成"]
  let r=Desk.request(["op":"update","id":id,"rev":rev,"fields":patch]) as? Row ?? [:]
  guard let newRev=r["rev"] else{notice=str(r,"error");undo=[:];refresh();return}
  undo=["op":"restore","id":id,"rev":newRev,"seq":rev]
  notice=(later ? "明天再看 · ":"已完成 · ")+str(c,"title")
  refresh()
 }
 func revert(){
  let response=Desk.request(undo) as? Row ?? [:]
  notice=response["id"] == nil ? str(response,"error"):"已撤销"
  undo=[:];refresh()
 }
 var filters:some View{
  Menu{
   ForEach(sections,id:\.self){s in Button(name(s)){select(s)}}
   Divider()
   Button("刷新"){refresh()}
   Button("备份工作库"){let r=Desk.request(["op":"backup"]) as? Row ?? [:];notice=str(r,"path")+str(r,"error");undo=[:]}
   Button("自动登记说明"){NSWorkspace.shared.open(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/hub/使用说明.txt"))}
  }label:{Image(systemName:"ellipsis.circle").font(.title3)}.menuStyle(.borderlessButton).fixedSize().help("筛选与设置")
 }
 func conversation(_ c:Row)->String {
  let url=str(c,"link")
  if !url.isEmpty{return url}
  guard let b=Desk.board,!b.preview else{return ""}
  return b.routes[str(c,"eventID")]?.url?.absoluteString ?? ""
 }
 func line(_ c:Row,_ index:Int,_ priority:Bool)->some View{
  let monitor=tab=="AI 监控",id=c["id"] as? Int ?? -index-1,s=str(c,"status")
  let selected=editing && activeCard==id
  return HStack(spacing:12){
   Button{
    if monitor {if let url=URL(string:str(c,"link")),url.scheme=="codex"{NSWorkspace.shared.open(url)}}
    else{showingHistory=false;edit(c)}
   }label:{
    HStack(spacing:13){
     if priority{Text("0"+String(index+1)).font(.system(size:15,weight:.bold,design:.rounded)).foregroundStyle(ocean).frame(width:30,height:32).background(ocean.opacity(0.08),in:RoundedRectangle(cornerRadius:8))}
     else{Circle().fill(tint(s)).frame(width:7,height:7).padding(.horizontal,5)}
     VStack(alignment:.leading,spacing:5){
      Text(str(c,"title")).font(.system(size:14,weight:.semibold)).lineLimit(2).multilineTextAlignment(.leading)
      Text(monitor ? "Codex · "+stamp(c["at"]):summary(c)).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
     }
     Spacer(minLength:0);badge(s)
    }.contentShape(Rectangle())
   }.buttonStyle(.plain).help(str(c,"title"))
   if !editing && !monitor {
    jump(conversation(c),matches(c,"异常") ? "去核对 ↗":"原对话 ↗").buttonStyle(.link)
    if !matches(c,"已结束"){
     if s=="待验收" || s=="收件"{Button(s=="待验收" ? "验收通过":"完成"){direct(c,false)}.buttonStyle(.bordered).disabled(loading)}
     if str(c,"follow")<=day() && (str(c,"due").isEmpty || str(c,"due")>day()){
      Button{direct(c,true)}label:{Image(systemName:"clock.arrow.circlepath").padding(5)}.buttonStyle(.plain).help("明天再看").accessibilityLabel("明天再看").disabled(loading)
     }
    }
   }
   else {Image(systemName:monitor ? "arrow.up.right":"chevron.right").font(.caption).foregroundStyle(.secondary).allowsHitTesting(false)}
  }.padding(.horizontal,12).padding(.vertical,13)
  .background(ocean.opacity(selected ? 0.12:hover==id ? 0.06:0),in:RoundedRectangle(cornerRadius:10))
  .onHover{hover=$0 ? id:nil}
 }
 var listing:some View{
  let today=tab=="跟进中" && search.isEmpty
  let source=tab=="AI 监控" ? chats:cards.filter{matches($0,tab=="跟进中" && !search.isEmpty ? "全部":tab)}
  let rows=source.filter{c in search.isEmpty || c.values.contains{($0 as? String)?.localizedCaseInsensitiveContains(search)==true}}
  let sorted=today ? rows.filter{rank($0)>0}.sorted{rank($0)>rank($1)}:rows
  let best=today ? Array(sorted.prefix(3)):[]
  let rest=Array(sorted.dropFirst(best.count))
  return ScrollView{
   VStack(alignment:.leading,spacing:2){
    if !best.isEmpty{

     ForEach(best.indices,id:\.self){i in line(best[i],i,true);Divider()}
    }

    ForEach(rest.indices,id:\.self){i in line(rest[i],i,false);Divider()}
    if sorted.isEmpty && !loading{VStack(spacing:12){Image(systemName:search.isEmpty ? "checkmark.circle":"magnifyingglass").font(.largeTitle);Text(today ? "现在没有需要你处理的事" : search.isEmpty ? "这里暂时没有任务":"没有匹配的任务")}.foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.top,72)}
   }.padding(.trailing,8)
  }.id(tab)
 }
 var heading:some View{
  HStack(spacing:6){
   Image(systemName:"water.waves").foregroundColor(ocean).font(.title2.bold())
   if editing {Text(name(tab)).font(.headline)}
   else{
    ForEach(["跟进中","全部","AI 监控","处理结果","小组件设置"],id:\.self){s in
     Button{select(s)}label:{Text(s=="全部" ? "工作台账":name(s)).font(.headline).foregroundColor(tab==s ? ocean:.secondary).padding(.horizontal,10).padding(.vertical,7).background(ocean.opacity(tab==s ? 0.1:0),in:Capsule())}
    }
    if !["跟进中","全部","AI 监控","处理结果","小组件设置"].contains(tab){Text(name(tab)).foregroundColor(ocean)}
   }
   Spacer()
   if loading{ProgressView().controlSize(.small)}
   if !editing && tab != "处理结果" && tab != "小组件设置" {
    HStack{Image(systemName:"magnifyingglass");TextField("搜索",text:$search).textFieldStyle(.plain).focused($focus,equals:2);if !search.isEmpty{Button{search=""}label:{Image(systemName:"xmark.circle.fill")}}}.padding(8).frame(width:120).background(.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:9))
    Button{adding.toggle();focus=adding ? 1:nil}label:{Image(systemName:adding ? "minus.circle":"plus.circle.fill").font(.title).foregroundColor(ocean)}.keyboardShortcut("n").help("记一件事")
    filters
   }
  }.buttonStyle(.plain)
 }
 var body:some View{
  HStack(spacing:0){

   VStack(alignment:.leading,spacing:16){
    heading

    if adding && !editing {
     HStack(spacing:10){
      Image(systemName:"plus.circle").foregroundColor(ocean)
      TextField("记一件事，例如明天找小王跟进照片",text:$quick).textFieldStyle(.plain).focused($focus,equals:1).onSubmit{parse()}
      Button("记下"){parse()}.buttonStyle(.borderedProminent).disabled(quick.isEmpty)
     }.padding(10).background(ocean.opacity(0.055),in:RoundedRectangle(cornerRadius:11))
    }
    if !notice.isEmpty{HStack{Text(notice).lineLimit(2);Spacer();if !undo.isEmpty {Button("撤销"){revert()}.foregroundColor(ocean)};Button{notice="";undo=[:]}label:{Image(systemName:"xmark")}}.buttonStyle(.plain).foregroundColor(.secondary)}
    if tab=="小组件设置",let b=Desk.board { WidgetPreferences(board:b) } else if tab=="处理结果",let b=Desk.board { ResultList(board:b) } else { listing }
    if tab=="AI 监控" {HStack{Image(systemName:"clock");Text("定时监测 \(feed["monitored"] as? Int ?? 0) 项 · "+stamp(feed["updatedAt"]));Spacer();Text("Codex · 近 24 小时")}.font(.caption).foregroundStyle(.secondary)}
    if tab != "小组件设置",let issues=feed["issues"] as? [String],!issues.isEmpty{Text(issues.joined(separator:" · ")).font(.caption).foregroundStyle(.orange)}
   }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.textBackgroundColor))
   if editing{Divider();editor}
  }.frame(minWidth:820,minHeight:520).tint(ocean).onAppear{refresh()}
   .onReceive(NotificationCenter.default.publisher(for:Notification.Name("HarborChanged"))){_ in if !editing {refresh()}}
   .onReceive(NotificationCenter.default.publisher(for:Notification.Name("HarborNavigate"))){n in
    if !editing,let target=n.object as? String {select(target);refresh()}
   }
   .onReceive(Timer.publish(every:30,on:.main,in:.common).autoconnect()){_ in if !loading && !editing && Desk.window?.isVisible==true {refresh()}}
 }
}

private struct ResultList:View {
 @ObservedObject var board:Board
 var body:some View {
    ScrollView{
        if board.log.isEmpty {Text("暂无处理结果").padding()}
        ForEach(board.log){r in
            Button{board.openResult(r)}label:{
                HStack{
                    VStack(alignment:.leading,spacing:6){
                        Text(r.title).font(.headline)
                        Text((r.retry ? "重试":"核对")+" · "+board.formatted(r.scheduled)+" · "+r.info.detail).foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(r.info.label)
                    Image(systemName:"arrow.up.right")
                }.padding().contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
        }
    }.frame(maxWidth:.infinity,maxHeight:.infinity).onAppear{board.seeResults()}
 }
}
