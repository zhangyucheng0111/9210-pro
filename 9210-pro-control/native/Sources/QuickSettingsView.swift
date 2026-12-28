import SwiftUI

struct QuickSettingsView:View {
    @Environment(\.studioAccent) private var accent
    @ObservedObject var model:AppModel
    @State var draft:QuickRecipe
    let save:(QuickRecipe)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var parameters=false
    @State private var issue=""
    private var tables:[JSONObject] { QuickRecipe.tables(in:model.workspace) }
    private var plates:[JSONObject] { draft.plates(in:model.workspace) }
    private var liquids:[JSONObject] {model.workspace.tables["LiquidParameters"] as? [JSONObject] ?? []}
    var body:some View {
        VStack(spacing:0){
            HStack {
                Text("模板设置").font(StudioTypography.paneTitle)
                Spacer()
                Text(draft.kind.title+"  ·  20 µL").foregroundStyle(.secondary)
            }.padding(.horizontal,22).padding(.vertical,15)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    HStack(spacing:16){
                        Text("模板名称").font(StudioTypography.row)
                        TextField("模板名称",text:$draft.name).studioInput()
                    }
                    Picker("设置",selection:$parameters) {
                        Text("板位与耗材").tag(false)
                        Text("参数与速度").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                    if parameters { parameterPanel }
                    else { deckPanel }
                }.padding(.horizontal,22).padding(.vertical,14)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).font(StudioTypography.metadata).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,22).padding(.bottom,10) }
            Divider()
            HStack(spacing:12) {
                Button("另存为新模板"){commit(copy:true)}.buttonStyle(StudioButtonStyle())
                    .disabled(model.manualControlsLocked)
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction).buttonStyle(StudioButtonStyle())
                Button("保存设置"){commit(copy:false)}.buttonStyle(StudioButtonStyle(primary:true))
                    .disabled(model.manualControlsLocked)
            }.padding(.horizontal,22).padding(.vertical,12)
        }
        .frame(width:714,height:min(708,max(540,(NSScreen.main?.visibleFrame.height ?? 800)-104)))
        .background(accent.surface)
        .onChange(of:draft){_,_ in issue=""}
    }
    private var deckPanel:some View {
        VStack(alignment:.leading,spacing:10){
            HStack(spacing:12){
                Text("板位组合").font(StudioTypography.row)
                Picker("板位组合",selection:Binding(get:{draft.tableID},set:{draft.selectTable($0,in:model.workspace)})){
                    if !tables.contains(where:{$0.integer("id")==draft.tableID}) {
                        Text("请选择 20 µL 板位组合").tag(draft.tableID)
                    }
                    ForEach(tables,id:\.selfID){table in
                        Text(QuickRecipe.tableName(table)).tag(table.integer("id"))
                    }
                }.labelsHidden()
                Text("来自「位置 / 底板」").font(StudioTypography.metadata).foregroundStyle(.secondary)
            }
            QuickDeckMap(plates:plates,tips:draft.tips,source:draft.sourceSlot,target:draft.target,unload:draft.unload,column:draft.column,compact:true)
                .id(draft.tableID)
            ForEach(draft.kind.roles,id:\.self) { role in
                HStack(spacing:14){
                    Text(role.rawValue).font(StudioTypography.row).frame(width:72,alignment:.leading)
                    rolePicker(role).frame(maxWidth:.infinity)
                    if role == .source {
                        Picker("八联排所在列",selection:$draft.column) {
                            ForEach(1...12,id:\.self){Text("第 \($0) 列").tag($0)}
                        }.labelsHidden().frame(width:126)
                    } else {
                        Text(location(role)).font(StudioTypography.metadata).foregroundStyle(.secondary).frame(width:126,alignment:.trailing)
                    }
                }.frame(minHeight:26)
            }
            TextField("给操作人的摆放说明（选填）",text:$draft.note).studioInput().accessibilityLabel("摆放说明")
            Text("按台面中已保存的耗材和坐标运行。枪头盒需为 8 × 12，名称含 Tip、枪头或吸头。更换组合后请核对各板位。")
                .font(StudioTypography.metadata).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func location(_ role:QuickRole)->String {
        if role == .target {return "A1–H12"}
        if role == .tips {return draft.isStrip ? "满盒 · 12 → 1 列":"满盒 · 整板装头"}
        return draft.isStrip ? "空盒 · 1 → 12 列":"空盒 · 整板卸头"
    }
    private func rolePicker(_ role:QuickRole)->some View {
        let choices=plates.filter{role.accepts($0)}
        return Picker(role.rawValue+"板位",selection:Binding(get:{draft[role]},set:{draft[role]=$0})){
            if !choices.contains(where:{$0.plateID==draft[role]}) {
                Text(choices.isEmpty ? "没有匹配的耗材":"请选择板位").tag(draft[role])
            }
            ForEach(choices,id:\.plateID) { plate in
                Text("T\(plate.plateID)  ·  "+plate.object("Material").text("Name")+"   ·   Z "+plate.text("ZPos")+" mm").tag(plate.plateID)
            }
        }.labelsHidden()
    }
    private func gear(_ title:String,_ value:Binding<Int>)->some View {
        Picker(title,selection:value) {
            ForEach(1...10,id:\.self){Text("\($0) 档").tag($0)}
        }.labelsHidden().frame(width:106).accessibilityLabel(title)
    }
    private var parameterPanel:some View {
        VStack(alignment:.leading,spacing:13){
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:7) {
                    QuickSmallNumber(label:draft.kind.amountLabel,value:$draft.defaults.volume,unit:"µL",rule:QuickInput.doseRule)
                    Toggle("允许修改体积",isOn:$draft.allowVolume)
                }
                VStack(alignment:.leading,spacing:7) {
                    QuickSmallNumber(label:draft.kind.countLabel,value:$draft.defaults.cycles,unit:"次",rule:QuickInput.countRule(draft.kind))
                    Toggle("允许修改次数",isOn:$draft.allowCycles)
                }
                if draft.isStrip {
                    QuickSmallNumber(label:"每次混匀量",value:$draft.mixVolume,unit:"µL",rule:QuickInput.doseRule)
                }
                Spacer(minLength:0)
            }
            HStack(spacing:10) {
                Picker("液体",selection:$draft.liquidID) {
                    if !liquids.contains(where:{$0.liquidID==draft.liquidID}) { Text("请选择液体").tag(draft.liquidID) }
                    ForEach(liquids,id:\.liquidID){row in Text(row.text("liquid_type")).tag(row.liquidID)}
                }.frame(maxWidth:230)
                Spacer()
                if draft.isStrip {
                    Text("吸液");gear("吸液速度",$draft.aspirate)
                    Text("排液");gear("排液速度",$draft.dispense)
                }
            }
            Divider()
            HStack {
                Text("混匀速度").font(StudioTypography.section)
                Spacer()
                Picker("默认速度",selection:$draft.defaults.speed) {
                    ForEach(QuickSpeed.allCases,id:\.self){Text($0.rawValue).tag($0)}
                }.frame(width:162)
            }
            HStack(spacing:8){
                ForEach(QuickSpeed.allCases,id:\.self){speed in
                    VStack(alignment:.leading,spacing:6) {
                        Text(speed.rawValue).font(StudioTypography.section)
                        HStack {Text("吸液");gear(speed.rawValue+"混匀吸液",Binding(get:{draft[speed].aspirate},set:{draft[speed].aspirate=$0}))}
                        HStack {Text("排液");gear(speed.rawValue+"混匀排液",Binding(get:{draft[speed].dispense},set:{draft[speed].dispense=$0}))}
                    }.padding(10).frame(maxWidth:.infinity).studioPanel()
                }
            }
            Divider()
            HStack(spacing:18){
                Toggle("混匀后吹样 1 µL",isOn:$draft.defaults.blow).toggleStyle(.switch).controlSize(.small)
                QuickSmallNumber(label:"吹样前上抬",value:$draft.defaults.lift,unit:"mm",rule:.decimal(min:0)).disabled(!draft.defaults.blow)
                QuickSmallNumber(label:"吹样前等待",value:$draft.defaults.wait,unit:"秒",rule:.decimal(min:0,max:DeferredBlowout.maximumWait)).disabled(!draft.defaults.blow)
            }
            Text("更改只保存在快捷模板中。通用速度取自当前设备设置。")
                .font(StudioTypography.metadata).foregroundStyle(.secondary)
        }
    }
    private func commit(copy:Bool){
        do {
            var result=draft
            result.name=ProgramFolder.cleanName(draft.name)
            result.note=draft.note.trimmingCharacters(in:.whitespacesAndNewlines)
            if copy { result.id=UUID() }
            if !result.defaults.blow {result.defaults.lift="0";result.defaults.wait="0"}
            result.deckStamp=try result.stamp(in:model.workspace)
            try result.plan(in:model.workspace,input:result.defaults).check(model.compiler)
            try save(result)
        } catch {issue=error.localizedDescription}
    }
}
