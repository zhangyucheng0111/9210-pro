import SwiftUI

struct QuickPlanView:View {
    let program:Program
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text(program.name).font(StudioTypography.paneTitle).lineLimit(1)
                Spacer()
                Text("编译通过 · \(program.steps.count) 步").foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            ScrollView {
                LazyVStack(spacing:0){
                    ForEach(program.steps){step in
                        HStack(spacing:12){
                            Text("\(step.sourceIndex+1)").foregroundStyle(.secondary).frame(width:30,alignment:.trailing)
                            Text(step.name).frame(width:52,alignment:.leading)
                            Text(step.detail).frame(width:92,alignment:.leading)
                            Text(step.displayDose).fontWeight(.medium).frame(width:72,alignment:.trailing)
                            Text(info(step)).font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
                                .fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:0)
                        }.monospacedDigit().padding(.horizontal,14).padding(.vertical,8)
                        Divider()
                    }
                }
            }
            Divider()
            HStack{
                Text("孔号为定位起点。快捷运行不向程序库添加副本。").font(StudioTypography.metadata).foregroundStyle(.secondary)
                Spacer()
                Button("返回"){dismiss()}.buttonStyle(StudioButtonStyle()).keyboardShortcut(.cancelAction)
            }.padding(14)
        }.frame(width:650,height:540)
    }
    private func info(_ s:Step)->String {
        if s.event==3 || s.event==4 {return "\(s.raw.integer("speed")) 档"}
        if s.event==5 {
            var desc="\(s.mixTimes) 次 · 吸 \(s.raw.integer("mix_imb_speed")) 档 / 排 \(s.raw.integer("mix_trap_speed")) 档"
            if let a=s.raw.array("auxiliary_functions").first(where:{$0.integer("id")==4}) {
                if a.number(DeferredBlowout.liftKey)>0 { desc+=" · 上抬 \(a.text(DeferredBlowout.liftKey)) mm" }
                if a.number(DeferredBlowout.waitKey)>0 { desc+=" · 等待 \(a.text(DeferredBlowout.waitKey)) 秒" }
                desc+=" · 吹样 \(a.text("mDose")) µL"
            }
            return desc
        }
        return ""
    }
}

private struct QuickHistoryEntry:Identifiable,Sendable {
    let id:String
    let name:String
    let when:String
    let route:String
    let detail:String
    let state:String

    // Read only the metadata for the records view, never modify the run directory.
    static func recent(_ directory:URL)->[Self] {
        let urls=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
        var list=[Self]()
        let dates=urls.filter{$0.pathExtension=="json" && $0.lastPathComponent.hasPrefix("quick-")}.map{($0,(try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)}
        for (file,_) in dates.sorted(by:{$0.1>$1.1}) {
            if Task.isCancelled || list.count>=30 { break }
            guard let data=try? Data(contentsOf:file,options:.mappedIfSafe),
                  let entry=try? JSONDecoder().decode(Record.self,from:data) else {continue}
            let q=entry.quickRun,p=q.parameters
            let state=["complete":"已完成","running":"记录未结束","failed":"失败","uncertain":"状态待核对","stopped":"已停止"][entry.state] ?? entry.state
            let date=ISO8601DateFormatter().date(from:entry.started)?.formatted(date:.abbreviated,time:.standard) ?? entry.started
            let detail="每孔 \(p.volume) µL · 混匀 \(p.cycles) 次"+(p.mixing ? " · \(p.speed.rawValue)"+(p.blow ? " · 吹样 1 µL":""):"")
            list.append(Self(id:file.lastPathComponent,name:q.template.name,when:date,
                route:q.table+" · "+q.route+" · T\(q.template.tips) 装头 / T\(q.template.unload) 卸头",
                detail:detail,state:(entry.mode=="hardware" ? "实机":"模拟")+" · "+state+" · \(entry.completed) 步"))
        }
        return list
    }
    private struct Record:Decodable {
        let quickRun:Metadata
        let state:String,started:String,mode:String
        let completed:Int
        struct Metadata:Decodable {
            let template:QuickRecipe
            let parameters:QuickInput
            let table:String,route:String
        }
    }
}

struct QuickHistoryView:View {
    let directory:URL
    @Environment(\.dismiss) private var dismiss
    @State private var entries:[QuickHistoryEntry]?
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text("快捷运行记录").font(StudioTypography.paneTitle)
                Spacer()
                Text("最近 30 次").foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            if let entries {
                if entries.isEmpty {
                    ContentUnavailableView("暂无快捷运行记录",systemImage:"clock")
                } else {
                    List(entries) { item in
                        VStack(alignment:.leading,spacing:6) {
                            HStack { Text(item.name).font(StudioTypography.section);Spacer();Text(item.state) }
                            Text(item.route)
                            HStack { Text(item.detail);Spacer();Text(item.when) }.font(StudioTypography.metadata).foregroundStyle(.secondary)
                        }.padding(.vertical,6).textSelection(.enabled)
                    }
                }
            } else {ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)}
            Divider()
            HStack {Spacer();Button("关闭"){dismiss()}.buttonStyle(StudioButtonStyle()).keyboardShortcut(.cancelAction)}.padding(14)
        }.frame(width:670,height:490)
        .task {
            let dir=directory
            let loading=Task.detached(priority:.utility){QuickHistoryEntry.recent(dir)}
            entries=await withTaskCancellationHandler(operation:{await loading.value},onCancel:{loading.cancel()})
        }
    }
}
