import SwiftUI

struct WidgetPreferences:View {
    @ObservedObject var board:Board
    @AppStorage("glassRGB") private var rgb=0xFFFFFF
    @AppStorage("glassTransparency") private var transparency=40.0
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @AppStorage("widgetWhiteText") private var whiteText=false
    private let colors=[0xFFFFFF,0xE1E4E9,0xFFEDCD,0xFFD9D4,0xFAD6ED,0xDED5FF,0xC3DEFF,0xBFECDC]
    private let names=["玻璃白","银灰","奶油","蜜桃","樱粉","淡紫","天蓝","薄荷"]
    private func order(_ ids:[Int]){
        board.tabOrder=ids
        UserDefaults.standard.set(ids,forKey:"widgetTabOrder")
    }
    private func art(_ on:Bool){
        board.scheduleArt=on
        UserDefaults.standard.set(!on,forKey:"hideScheduleArt")
    }
    private func move(_ id:Int,_ delta:Int){
        var ids=board.tabOrder
        guard let i=ids.firstIndex(of:id),ids.indices.contains(i+delta) else{return}
        ids.swapAt(i,i+delta)
        order(ids)
    }
    private var palette:some View {
        HStack(spacing:8){
            ForEach(colors.indices,id:\.self){i in
                Button{rgb=colors[i]}label:{
                    Circle().fill(Color(UInt32(colors[i]))).frame(width:32,height:32)
                        .overlay(Circle().stroke(.black.opacity(0.13)))
                        .overlay{if rgb==colors[i]{Image(systemName:"checkmark").foregroundColor(.black)}}
                }.buttonStyle(.plain).help(names[i]).accessibilityLabel(names[i])
            }
        }
    }
    private var appearance:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{Text("底色").font(.headline);Spacer();Text(names[colors.firstIndex(of:rgb) ?? 0]).foregroundStyle(.secondary)}
            palette
            HStack{Text("透明度").font(.headline);Spacer();Text(String(Int(transparency))+"%").monospacedDigit()}
            Slider(value:$transparency,in:0...100,step:1).accessibilityLabel("背景透明度").disabled(reduced)
            if reduced {Text("系统已开启「降低透明度」").foregroundStyle(.secondary)}
            HStack{
                Text("文字颜色").font(.headline)
                Spacer()
                Picker("文字颜色",selection:$whiteText){
                    Text("黑字").tag(false)
                    Text("白字").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:160)
            }
            Divider()
            Toggle("显示定时任务插图",isOn:Binding(get:{board.scheduleArt},set:art)).toggleStyle(.switch)
            Spacer()
            Button("恢复玻璃白"){rgb=0xFFFFFF;transparency=40}
        }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var ordering:some View {
        VStack(alignment:.leading,spacing:12){
            Text("标签顺序").font(.headline)
            Text("启动时打开第一项").foregroundStyle(.secondary)
            ForEach(board.tabOrder,id:\.self){id in
                HStack{
                    Text(Board.tabs[id]);Spacer()
                    Button("上移"){move(id,-1)}.disabled(board.tabOrder.first==id)
                    Button("下移"){move(id,1)}.disabled(board.tabOrder.last==id)
                }.frame(height:34)
            }
            Spacer()
            Button("恢复默认顺序"){order(Array(Board.tabs.indices))}
        }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        ScrollView{
            VStack(alignment:.leading,spacing:18){
                Text("修改会立即显示在桌面小组件上，并自动保存。").foregroundStyle(.secondary)
                HStack(spacing:16){
                    appearance.background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:16))
                    ordering.background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:16))
                }.frame(height:362)
            }.padding(.top,10)
        }
    }
}
