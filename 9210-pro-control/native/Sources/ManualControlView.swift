import SwiftUI

private enum ManualFunction:String,CaseIterable,Identifiable {
    case load="插枪头"
    case unload="卸枪头"
    case aspirate="吸液"
    case dispense="放液"
    case mix="混匀"
    case segmented="分段下降吸液"
    case reset="复位"
    var id:String { rawValue }
    var symbol:String {
        switch self {
        case .load:return StudioActionSymbol.name(for:1)
        case .unload:return StudioActionSymbol.name(for:2)
        case .aspirate,.dispense,.mix:return StudioActionSymbol.name(for:liquidEvent ?? 0)
        case .segmented:return StudioActionSymbol.name(for:9)
        case .reset: return "arrow.counterclockwise"
        }
    }
    var liquidEvent:Int? {
        switch self {
        case .aspirate: return 3
        case .dispense: return 4
        case .mix: return 5
        default: return nil
        }
    }
}

struct ManualControlView:View {
    @Environment(\.studioAccent) private var accent
    @ObservedObject var model:AppModel
    @ObservedObject var bluetooth:BluetoothController
    @AppStorage("manualNavigationWidth") private var leftWidth=220.0
    @State private var showSpeeds=false
    @State private var selectedFunction:ManualFunction? = .load
    var settings:ManualControlSettings { model.manualControls }
    var tables:[JSONObject] { model.manualControlTables }
    var plates:[JSONObject] { model.workspace.worktable(settings.tableID).array("WorkTablets") }

    private var validationError:String? {
        let preview:Result<CompiledStep,Error>
        switch selectedFunction ?? .load {
        case .load,.unload:
            preview=Result { try model.compiler.compileManualTip(event:selectedFunction == .unload ? 2 : 1,settings:settings) }
        case .aspirate,.dispense,.mix:
            guard let event=selectedFunction?.liquidEvent else { return "请选择移液操作" }
            preview=model.manualLiquidPreview(event)
        case .reset,.segmented:return nil
        }
        if case .failure(let error)=preview { return error.localizedDescription }
        return nil
    }

    var body:some View {
        let problem=validationError
        LiveTwoColumns(leftWidth:$leftWidth,minimum:180,rightMinimum:640,label:"调整手动操作列表与参数栏宽度",left:
            VStack(alignment:.leading,spacing:0) {
                Text("手动操作").font(StudioTypography.paneTitle).padding(.horizontal,16).padding(.vertical,20)
                StudioRule()
                StudioSelectionList(items:ManualFunction.allCases,selection:selectedFunction,select:{ selectedFunction=$0 }) { function,active in
                    if function == .load { Text("枪头操作").studioGroupLabel() }
                    if function == .aspirate { Text("移液操作").studioGroupLabel() }
                    if function == .reset { Text("设备").studioGroupLabel() }
                    Button { selectedFunction=function } label:{
                        HStack(spacing:10) {
                            Image(systemName:function.symbol).frame(width:18).accessibilityHidden(true)
                            Text(function.rawValue)
                        }.padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:38,alignment:.leading)
                    }.buttonStyle(StudioChoiceStyle(selected:active))
                        .accessibilityAddTraits(active ? .isSelected : [])
                }.padding(.horizontal,10).disabled(model.manualControlsLocked)
            }.background(accent.surface),
            right:
            VStack(spacing:0) {
              GeometryReader { area in
               let wide=area.size.width>=860
               ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    HStack(alignment:.firstTextBaseline,spacing:16) {
                        Text((selectedFunction ?? .load).rawValue).font(StudioTypography.pageTitle)
                        Spacer(minLength:12)
                        ContextSaveControls(model:model,title:"保存手动设置")
                            .help("保存台面、装卸头、吸排液、混匀与分段吸液设置及通用速度。")
                    }
                    HStack(spacing:12) {
                        HStack(spacing:10) {
                            Text("台面配置")
                            Picker("台面配置",selection:Binding(get:{ settings.tableID },set:{ model.setManualTable($0) })) {
                                if !tables.contains(where:{ $0.integer("id")==settings.tableID }) { Text("请选择台面").tag(settings.tableID) }
                                ForEach(tables,id:\.selfID) { table in
                                    Text(table.text("NickName","台面 \(table.integer("id"))")).tag(table.integer("id"))
                                }
                            }
                            .labelsHidden().frame(idealWidth:140,maxWidth:270,alignment:.leading).fixedSize(horizontal:true,vertical:false)
                            Text((try? model.workspace.resolvedTableHeadRange(settings.tableID)).map { "\($0) µL" } ?? "未指定移液头").font(StudioTypography.metadata).foregroundStyle(.secondary)
                        }
                        Button("通用速度…") { showSpeeds=true }.buttonStyle(StudioButtonStyle(compact:true))
                        Spacer(minLength:0)
                        Text(model.mode=="simulation" ? "模拟操作" : "实机操作").foregroundStyle(.secondary)
                    }.disabled(model.manualControlsLocked)
                    VStack(alignment:.leading,spacing:0) {
                      switch selectedFunction ?? .load {
                    case .load:
                        tipSection(event:1,wide:wide,validationError:problem)
                    case .unload:
                        tipSection(event:2,wide:wide,validationError:problem)
                    case .aspirate,.dispense,.mix:
                        if let event=selectedFunction?.liquidEvent {
                            ManualLiquidOperationView(model:model,event:event,wide:wide,validationError:problem).id(event)
                        }
                    case .segmented:
                        EmptyView()
                    case .reset:
                        Text(model.mode=="simulation" ? "模拟位置归零。" : "工作站复位后自动读取并核对零点。")
                            .font(StudioTypography.body).foregroundStyle(.secondary)
                      }
                      SegmentedAspirationView(model:model,bluetooth:bluetooth,visible:selectedFunction == .segmented,wide:wide)
                    }
                    if !model.manualStatus.isEmpty { Text(model.manualStatus).font(.callout).textSelection(.enabled) }
                    if let fault=model.manualFault,model.mode=="hardware" { Text(fault).font(.callout).foregroundStyle(.red) }
                    if model.mode=="hardware",!bluetooth.ready { Text("连接工作站后可执行实机操作。").font(StudioTypography.caption).foregroundStyle(.secondary) }
                }
                .font(StudioTypography.body).padding(24).frame(maxWidth:1020,alignment:.leading).frame(maxWidth:.infinity,alignment:.center)
               }
              }
              if selectedFunction != .segmented {
                  Divider()
                  fixedExecutionBar(valid:problem==nil)
              }
            }.frame(minWidth:640).background(accent.worktop)
        )
        .groupBoxStyle(StudioGroupBoxStyle())
        .sheet(isPresented:$showSpeeds) { ManualSpeedsSheet(model:model) }
    }

    private func tipSection(event:Int,wide:Bool,validationError:String?)->some View {
        let number=event==1 ? settings.loadPlate : settings.unloadPlate
        let plate=plates.first { $0.integer("Number")==number } ?? [:]
        let selection=Binding(get:{ number },set:{ model.setManualPlate(event:event,number:$0) })
        return ManualPlateLayout(plates:plates,selection:selection,wide:wide,locked:model.manualControlsLocked,error:validationError) {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    Label("位置与孔位",systemImage:"square.grid.3x3").font(StudioTypography.section).fixedSize()
                    Spacer(minLength:0)
                    PlateSelectionLabel(plates:plates,number:number)
                }
                if !plate.object("Material").isEmpty {
                    StudioRule()
                    positionSelector(event:event,material:plate.object("Material")).disabled(model.manualControlsLocked)
                    if plate.object("Material").integer("HoleRow")>1 || plate.object("Material").integer("HoleColum")>1 {
                        Text("点击起始孔会选中它右下方的区域，设置自动保存。")
                            .font(StudioTypography.caption).foregroundStyle(Style.secondaryInk)
                    }
                }
                StepFields(raw:Binding(get:{ settings.tipStep(event:event).raw },set:{ raw in
                    model.setManualTipLift(event:event,enabled:raw.array("auxiliary_functions").contains { $0.integer("id")==5 })
                }),plates:plates,liquids:[],manual:true)
                    .disabled(model.manualControlsLocked)
                StudioRule()
                Text(event==1 ? "使用手动通用速度中的 X／Y／Z 和装头第二段参数。" : "使用手动通用速度中的 X／Y／Z 和卸头参数。退头速度已编码，机械响应取决于固件。")
                    .font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private func fixedExecutionBar(valid:Bool)->some View {
        let canExecute=valid && !model.manualControlsLocked && (model.mode != "hardware" || (bluetooth.ready && !bluetooth.uncertain && model.manualFault==nil))
        return HStack(spacing:16) {
            Text("执行").font(.system(size:13,weight:.semibold))
            Spacer(minLength:12)
            Button(model.isStopping ? "正在停止…" : "停止",role:.destructive) { model.stop() }
                .disabled(!model.manualBusy || model.isStopping)
            switch selectedFunction ?? .load {
            case .load,.unload:
                let event=selectedFunction == .unload ? 2 : 1
                let title=event==1 ? "插枪头" : "卸枪头"
                Button("\(model.mode=="simulation" ? "模拟" : "执行")\(title)") { model.executeManualTip(event) }
                    .buttonStyle(StudioButtonStyle(primary:true))
                    .disabled(!canExecute)
            case .aspirate,.dispense,.mix:
                let function=selectedFunction ?? .aspirate
                let event=function.liquidEvent ?? 3
                Button("\(model.mode=="simulation" ? "模拟" : "执行")\(function.rawValue)") { model.executeManualLiquid(event) }
                    .buttonStyle(StudioButtonStyle(primary:true))
                    .disabled(!canExecute)
            case .reset:
                Button(model.mode=="simulation" ? "模拟复位" : "执行复位") { model.resetDevice() }
                    .buttonStyle(StudioButtonStyle(primary:true)).disabled(!model.canReset)
            case .segmented:
                EmptyView()
            }
        }
        .padding(.horizontal,24).padding(.vertical,16)
        .frame(maxWidth:1020,alignment:.leading).frame(maxWidth:.infinity,alignment:.center)
        .background(accent.surface)
    }

    private func positionSelector(event:Int,material:JSONObject)->some View {
        let rows=max(1,min(material.integer("HoleRow",1),48))
        let columns=max(1,min(material.integer("HoleColum",1),48))
        let row=event==1 ? settings.loadRow : settings.unloadRow
        let column=event==1 ? settings.loadColumn : settings.unloadColumn
        let valid=(0..<rows).contains(row) && (0..<columns).contains(column)
        let selectedRow=(0..<rows).contains(row) ? row : 0
        let selectedColumn=(0..<columns).contains(column) ? column : 0
        let count=(0..<columns).contains(column) ? columns-column : 0
        return VStack(alignment:.leading,spacing:12) {
            if rows>1 || columns>1 {
                HStack(alignment:.top,spacing:12) {
                    VStack(alignment:.leading,spacing:8) {
                        Text("排数（列）").font(StudioTypography.metadata).foregroundStyle(.secondary)
                        Picker("排数（列）",selection:Binding(get:{ count },set:{ model.setManualPosition(event:event,row:selectedRow,column:columns-$0) })) {
                            if count==0 { Text("重新选择").tag(0) }
                            ForEach(1...columns,id:\.self) { Text("\($0) 排").tag($0) }
                        }.labelsHidden().frame(width:120,alignment:.leading)
                    }.frame(width:132,alignment:.leading)
                    VStack(alignment:.leading,spacing:8) {
                        Text("起始行").font(StudioTypography.metadata).foregroundStyle(.secondary)
                        Picker("起始行",selection:Binding(get:{ row },set:{ model.setManualPosition(event:event,row:$0,column:selectedColumn) })) {
                            if !(0..<rows).contains(row) { Text("重新选择").tag(row) }
                            ForEach(0..<rows,id:\.self) { Text(WellAddress.rowLabel($0)).tag($0) }
                        }.labelsHidden().frame(width:100,alignment:.leading)
                    }.frame(width:112,alignment:.leading)
                    VStack(alignment:.leading,spacing:8) {
                        Text("起始列").font(StudioTypography.metadata).foregroundStyle(.secondary)
                        Picker("起始列",selection:Binding(get:{ column },set:{ model.setManualPosition(event:event,row:selectedRow,column:$0) })) {
                            if !(0..<columns).contains(column) { Text("重新选择").tag(column) }
                            ForEach(0..<columns,id:\.self) { Text(String($0+1)).tag($0) }
                        }.labelsHidden().frame(width:100,alignment:.leading)
                    }.frame(width:112,alignment:.leading)
                    Spacer(minLength:0)
                }
                ScrollView(.horizontal) {
                    WellGrid(rows:rows,columns:columns,row:row,column:column,cellSize:24,select:{ r,c in model.setManualPosition(event:event,row:r,column:c) })
                }.frame(maxWidth:24+Double(columns)*28).frame(height:28+Double(rows)*28)
                    .padding(10).background(accent.canvas,in:RoundedRectangle(cornerRadius:14))
                    .frame(maxWidth:.infinity)
                if valid {
                    Text("起点 \(WellAddress.label(row:row,column:column)) → \(WellAddress.label(row:rows-1,column:columns-1)) · \(count) 排 · \((rows-row)*count) 孔")
                        .font(StudioTypography.caption).monospacedDigit()
                } else {
                    Text("当前孔位超出所选耗材，请重新选择。").font(StudioTypography.caption).foregroundStyle(.red)
                }
            } else {
                HStack {
                    Text("孔位 A1 · 1 排").font(StudioTypography.caption).monospacedDigit()
                    if !valid { Button("恢复 A1") { model.setManualPosition(event:event,row:0,column:0) } }
                }
            }
        }
    }
}
