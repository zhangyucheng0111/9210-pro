import SwiftUI

struct AILibraryReview:View {
    @ObservedObject var model:AppModel
    let batch:AILibraryAgent
    let save:()->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioAccent) private var accent
    @State private var confirm=false
    @State private var selected=0
    private var updates:Int { batch.items.filter(\.existing).count }
    private func folder(_ name:String)->String { name.isEmpty ? "根目录" : name }

    var body:some View {
        let item=batch.items[selected]
        VStack(alignment:.leading,spacing:12) {
            Text("核对程序库修改").font(.title2.weight(.semibold))
            Text("新建 \(batch.items.count-updates) 个，更新 \(updates) 个 · 已通过本机编译检查").foregroundStyle(.secondary)
            if batch.items.count>1 {
                Picker("查看程序",selection:$selected) {
                    ForEach(batch.items.indices,id:\.self) { i in Text(batch.items[i].title).tag(i) }
                }
            }
            VStack(alignment:.leading,spacing:6) {
                Text(item.title).font(.headline).foregroundStyle(accent.ink)
                let table=batch.tableName(item.program.worktableID)
                let creating = !item.folder.isEmpty && !batch.library.programFolders.contains(where:{ $0.name==item.folder })
                Text("\(creating ? "新文件夹 " : "")\(folder(item.folder))   /   \(table)   ·   \(item.program.range) µL")
                if let source=item.sourceName { Text("复制自「\(source)」").foregroundStyle(.secondary) }
                if item.existing {
                    let original=item.draft.original
                    Text("原位置  \(folder(batch.folder(of:original))) / \(original.name)").foregroundStyle(.secondary)
                }
                Text("\(item.program.steps.count) 个步骤 · \(item.actions) 个执行动作").font(.callout).monospacedDigit()
            }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(accent.canvas,in:RoundedRectangle(cornerRadius:10))
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    let changes=item.draft.changes
                    if changes.isEmpty { Text("程序步骤保持不变。").foregroundStyle(.secondary) }
                    ForEach(changes) { change in
                        VStack(alignment:.leading,spacing:6) {
                            Text(change.title).fontWeight(.medium).foregroundStyle(change.before != nil && change.after==nil ? Color.red : accent.ink)
                            Text(verbatim:change.detail).monospacedDigit().textSelection(.enabled)
                            if change.before != nil || change.after != nil {
                                DisclosureGroup("完整参数") {
                                    if let before=change.before { raw("修改前",before) }
                                    if let after=change.after { raw("修改后",after) }
                                }.font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                    }
                }.padding(.trailing,8)
            }.id(item.id)
            Divider()
            Text(updates==0 ? "只会添加新程序，已有程序保持不变。保存不会启动工作站。" : "确认后将备份工作区并一次保存全部修改。保存不会启动工作站。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("返回调整") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(updates==0 ? "确认新建 \(batch.items.count) 个程序" : "确认保存全部…") {
                    if updates==0 { save() } else { confirm=true }
                }.buttonStyle(.borderedProminent).disabled(model.manualControlsLocked || model.isResetting || !model.workspaceLoadedSafely)
            }
        }.padding(22).frame(width:550,height:596)
        .confirmationDialog("备份并保存这 \(batch.items.count) 个程序？",isPresented:$confirm,titleVisibility:.visible) {
            Button("备份并保存") { save() }
        } message:{
            Text("将更新 "+batch.items.filter(\.existing).map { "「\($0.draft.original.name)」" }.joined(separator:"、"))
        }
    }
    private func raw(_ label:String,_ step:Step)->some View {
        VStack(alignment:.leading) {
            Text(label).bold()
            Text(verbatim:pretty(step.raw)).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
