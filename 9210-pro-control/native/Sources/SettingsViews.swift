import SwiftUI

let parameterLabels:[String:String]=[
    "XPos":"X 位置 (mm)","YPos":"Y 位置 (mm)","ZPos":"Z 位置 (mm)","ZGradientPos":"完成后抬升 Z (mm)","ImbPos":"移液轴位置 (mm)",
    "AgainstZ":"靠壁 Z (mm)","AgainstXLeft":"靠左壁 X (mm)","AgainstXRight":"靠右壁 X (mm)","AdherentZ":"贴壁 Z (mm)","AdherentXLeft":"贴左壁 X (mm)","AdherentXRight":"贴右壁 X (mm)",
    "Name":"名称","Code":"型号代码","Factory":"厂家","Volume":"容量 (µL)","HoleRow":"行数","HoleColum":"列数","XSpacing":"X 孔距 (mm)","YSpacing":"Y 孔距 (mm)","XOffset":"X 偏移 (mm)","YOffset":"Y 偏移 (mm)","HoleDiameter":"孔径 (mm)","WellDiameter":"孔径 (mm)","LengthNum":"长度 (mm)","WidthNum":"宽度 (mm)","HeightNum":"高度 (mm)","DepthNum":"深度 (mm)","SupplyType":"耗材类型","ChannelNum":"通道数","StandardHeight":"标准高度 (mm)",
    "liquid_type":"液体名称","range":"量程 (µL)","model":"设备型号","parameter1":"曲线参数 1","parameter2":"曲线参数 2","liquid_id":"液体 ID","type":"类型","module":"量程 (µL)","trapping_type":"吸排类型","nature":"补偿方向 (0加/1减)","start_imbibing":"起始体积 (µL)","end_imbibing":"结束体积 (µL)","compensation":"补偿量 (µL)",
    "xCoefficient":"X 轴系数","yCoefficient":"Y 轴系数","zCoefficient":"Z 轴系数","imbCoefficient":"移液轴系数","xScrewPitch":"X 轴导程","yScrewPitch":"Y 轴导程","zScrewPitch":"Z 轴导程","imbScrewPitch":"移液轴导程","imbProportion":"移液换算比例","imbZero":"移液零位","imbLimitPos":"移液轴限位","xLimitPos":"X 限位","yLimitPos":"Y 限位","zLimitPos":"Z 设备限位参数",
    "loadSecondSpacing":"装头第二段距离","unLoadSpacing":"卸头距离","shockPlate":"震荡板位","shockModuleNumber":"震荡模块编号","trapPlate":"排液板位","unLoadPlate":"卸头板位","dosage":"默认量程","axis":"轴编号","axisName":"轴名称",
    "xFixedStep":"X 点动距离","yFixedStep":"Y 点动距离","zFixedStep":"Z 点动距离","imbibingFixedStep":"移液轴点动距离"
]
func fieldLabel(_ key:String)->String {
    let manualLabels=["xAccSpeed":"手动定位 X 加速度","xSpeed":"手动定位 X 速度","yAccSpeed":"手动定位 Y 加速度","ySpeed":"手动定位 Y 速度","zAccSpeed":"手动定位 Z 加速度","zSpeed":"手动定位 Z 速度"]
    if let label=manualLabels[key] { return label }
    if let type=ProgramSpeed.types.first(where:{ ProgramSpeed.configKeys[$0]==key }) { return "新程序 "+(ProgramSpeed.labels[type] ?? type)+" 默认档" }
    if let label=parameterLabels[key] { return label }
    let prefixes=[("zLoadSecond","装头第二段"),("zUnLoad","卸头"),("imbibing","吸液"),("mixAsp","混匀吸液"),("mixTrap","混匀排液"),("blow","吹样"),("trap","排液"),("x","X 轴"),("y","Y 轴"),("z","Z 轴")]
    for (prefix,name) in prefixes where key.hasPrefix(prefix) {
        let suffix=String(key.dropFirst(prefix.count))
        if let unit=["Gear":"速度档","AccSpeed":"加速度","Speed":"速度","JogSpeed":"点动速度"][suffix] { return name+unit }
    }
    return key
}

struct PositionSettingsView:View {
    @Environment(\.studioAccent) private var accent
    @ObservedObject var model:AppModel
    @ObservedObject var bluetooth:BluetoothController
    @State private var tableID=8
    @State private var plateNumber=1
    @State private var materialID=0
    @State private var showPlateJSON=false
    @State private var showNewTable=false
    @State private var editingTableName=false
    @State private var showPlungerSettings=false
    @State private var pendingDeletion:DeckDeletion?
    private enum DeckDeletion {
        case table(id:Int,name:String),plate(tableID:Int,number:Int)
        var name:String { switch self { case .table(_,let name):return name;case .plate(_,let n):return "T\(n)" } }
        var message:String {
            switch self {
            case .table:return "组合及其板位设置将被移除。"
            case .plate:return "此板位将被移除，后续板位会重新编号。"
            }
        }
    }
    @State private var newTableName="新板位组合"
    @State private var newTableRange=20
    @State private var newTableCount=8
    @State private var newTableSelection=1
    @State private var calibrationDrafts:[String:PlateCalibrationDraft]=[:]
    @State private var isVisible=false
    @AppStorage("positionListWidth") private var sidebarWidth=510.0
    @State private var plateHeaderWidth:CGFloat?
    var tables:[JSONObject] { (model.workspace.tables["WorkTable"] as? [JSONObject] ?? []).filter { $0.integer("Model")==1 } }
    var table:JSONObject { model.workspace.worktable(tableID) }
    var plates:[JSONObject] { table.array("WorkTablets") }
    var plate:JSONObject { plates.first { $0.integer("Number")==plateNumber } ?? [:] }
    var draftKey:String { "\(tableID):\(plateNumber)" }
    var calibrationPlate:JSONObject { calibrationDrafts[draftKey]?.merging(into:plate) ?? plate }
    var hasCalibrationChanges:Bool { calibrationDrafts[draftKey]?.hasChanges ?? false }
    var materials:[JSONObject] { model.workspace.tables["Consumables"] as? [JSONObject] ?? [] }
    let coordinates=["XPos","YPos","ZPos","ZGradientPos"]
    private func combinationControls(compact:Bool)->some View {
        VStack(alignment:.leading,spacing:compact ? 8 : 14) {
            HStack(spacing:8) {
                Text("底板组合").font(StudioTypography.paneTitle)
                Spacer()
                Button { showNewTable=true } label:{ Label("新建",systemImage:"plus") }.help("新建组合")
                Button { copyTable() } label:{ Label("复制",systemImage:"doc.on.doc") }.disabled(table.isEmpty).help("复制组合")
                Button(role:.destructive) { requestTableDeletion() } label:{ Image(systemName:"trash") }
                    .accessibilityLabel("删除组合").help("删除组合").disabled(table.isEmpty)
            }.buttonStyle(StudioButtonStyle(compact:true))
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:6) {
                    Text("当前组合").foregroundStyle(Style.secondaryInk)
                    HStack(spacing:10) {
                        Picker("板位组合",selection:Binding(get:{ tableID },set:{ selectTable($0) })) {
                            ForEach(tables,id:\.selfID) { table in Text(tableLabel(table)).tag(table.integer("id")) }
                        }.labelsHidden()
                        Button { editingTableName=true } label:{ Image(systemName:"pencil").frame(width:26,height:24) }
                            .buttonStyle(StudioChoiceStyle(selected:editingTableName))
                            .disabled(table.isEmpty).accessibilityLabel("修改组合名称").help("修改组合名称")
                            .popover(isPresented:$editingTableName) {
                                VStack(alignment:.leading,spacing:12) {
                                    Text("组合名称").font(StudioTypography.section)
                                    TextField("组合名称",text:tableName).studioInput(width:260)
                                        .onSubmit { editingTableName=false }
                                    HStack {
                                        Text("修改自动保存").font(StudioTypography.caption).foregroundStyle(Style.secondaryInk)
                                        Spacer()
                                        Button("完成") { editingTableName=false }.buttonStyle(StudioButtonStyle(compact:true))
                                    }
                                }.padding(16).frame(width:292)
                            }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                VStack(alignment:.leading,spacing:6) {
                    Text("移液头").foregroundStyle(Style.secondaryInk)
                    Picker("组合移液头",selection:Binding(get:{ model.workspace.tableHeadRange(tableID) ?? 0 },set:{ range in editSettings { try $0.setTableHeadRange(tableID,range:range) } })) {
                        Text("未指定").tag(0);Text("20 µL").tag(20);Text("1000 µL").tag(1000)
                    }.labelsHidden().disabled(table.isEmpty)
                }.frame(width:116,alignment:.leading)
            }.font(StudioTypography.metadata).tint(accent.isDark ? accent.indicator : Style.ink)
        }.padding(.horizontal,18).padding(.vertical,compact ? 9 : 18)
    }
    private var tableName:Binding<String> {
        Binding(get:{ table.text("NickName",table.text("MatrixName")) },set:{ value in
            model.updateSettings { workspace in
                var rows=workspace.tables["WorkTable"] as? [JSONObject] ?? []
                guard let index=rows.firstIndex(where:{ $0.integer("id")==tableID }) else { return }
                rows[index]["NickName"]=value
                workspace.tables["WorkTable"]=rows
            }
        })
    }
    private func plateBadge(_ number:Int,selected:Bool,large:Bool=false)->some View {
        Text("T\(number)").font(.system(size:large ? 18 : 12,weight:.semibold,design:.rounded))
            .foregroundStyle(selected ? Color.white : Style.graphite)
            .frame(width:large ? 46 : 36,height:large ? 42 : 25)
            .background(selected ? (accent.isDark ? accent.button : accent.ink) : accent.canvas,in:RoundedRectangle(cornerRadius:large ? 13 : 8))
    }
    private func plateColumns(_ item:JSONObject?,selected:Bool=false,height:CGFloat=34)->some View {
        HStack(spacing:8) {
            if let item {
                plateBadge(item.plateID,selected:selected)
                let name=item.object("Material").text("Name")
                HStack(spacing:4) {
                    Text(name.isEmpty ? "未设耗材" : name).lineLimit(1).help(name)
                        .foregroundStyle(name.isEmpty ? Style.secondaryInk : Style.ink)
                    if calibrationDrafts["\(tableID):\(item.plateID)"]?.hasChanges == true {
                        Image(systemName:"pencil").foregroundStyle(accent.ink).accessibilityLabel("位置草稿未保存")
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            } else {
                Text("板位").frame(width:36)
                Text("耗材").frame(maxWidth:.infinity,alignment:.leading)
            }
            ForEach(coordinates,id:\.self) { key in
                let title=key=="ZGradientPos" ? "抬升 Z" : String(key.prefix(1))
                let value=item?.text(key,"0") ?? title
                Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
                    .frame(width:56,alignment:.trailing)
                    .help(item==nil ? fieldLabel(key) : "\(title)  \(value) mm")
            }
        }.font(item==nil ? .system(size:12,weight:.semibold) : selected ? StudioTypography.row : StudioTypography.body)
            .padding(.horizontal,12).frame(height:height)
    }
    private var plateList:some View {
        GeometryReader { area in
            plateSidebar(compact:area.size.height<720)
        }
    }
    private func plateSidebar(compact:Bool)->some View {
        let positions=plates
        return VStack(alignment:.leading,spacing:0) {
            combinationControls(compact:compact)
            StudioRule()
            HStack(spacing:8) {
                Text("板位").font(StudioTypography.paneTitle)
                Text("\(positions.count)").font(StudioTypography.row).foregroundStyle(Style.secondaryInk)
                Spacer()
                Text("已保存坐标 · mm").font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
            }.padding(.horizontal,18).padding(.top,compact ? 8 : 18).padding(.bottom,compact ? 6 : 12)
            plateColumns(nil,height:compact ? 28 : 34).foregroundStyle(Style.secondaryInk)
                .frame(maxWidth:positions.isEmpty ? nil : plateHeaderWidth)
                .background(accent.canvas,in:RoundedRectangle(cornerRadius:10)).padding(.horizontal,10)
            GeometryReader { area in
                let height=max(compact ? 27 : 32,min(47,floor(area.size.height/CGFloat(max(8,positions.count)))-3))
                StudioSelectionList(items:positions.map(\.plateID),selection:plateNumber,select:selectPlate) { number,selected in
                    if let item=positions.first(where:{ $0.plateID==number }) {
                        VStack(spacing:0) {
                            Button { selectPlate(number) } label:{ plateColumns(item,selected:selected,height:height) }
                                .buttonStyle(StudioChoiceStyle(selected:selected))
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            StudioRule().padding(.horizontal,10).opacity(selected || number==plateNumber-1 || number==positions.last?.plateID ? 0 : 1)
                        }.padding(.vertical,1)
                            .onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ width in
                                if number==positions.first?.plateID && width>0 { plateHeaderWidth=width }
                            }
                    }
                }
            }.padding(.horizontal,10).padding(.top,3)
                .overlay { if positions.isEmpty { Text("暂无板位").foregroundStyle(.secondary) } }
            if !positions.isEmpty {
                PlateMap(plates:positions,selection:Binding(get:{ plateNumber },set:selectPlate),compact:true)
                    .padding(.horizontal,18).padding(.vertical,compact ? 8 : 14)
            }
            StudioRule()
            HStack(spacing:8) {
                Button { addPlate() } label:{ Label("添加板位",systemImage:"plus") }.disabled(table.isEmpty)
                Button(role:.destructive) { requestPlateDeletion() } label:{ Text("删除 T\(plateNumber)…") }.disabled(plate.isEmpty)
                Spacer()
                ContextSaveControls(model:model,title:"保存组合与耗材")
                    .help("组合与耗材会自动保存。位置草稿请使用“保存位置”。")
            }.buttonStyle(StudioButtonStyle(compact:true)).padding(.horizontal,18).padding(.vertical,compact ? 8 : 12)
        }.background(accent.surface).disabled(model.isRunning || model.manualBusy || model.isStopping)
    }
    private var plateHeading:some View {
        HStack(spacing:12) {
            plateBadge(plateNumber,selected:true,large:true)
            VStack(alignment:.leading,spacing:4) {
                let material=plate.object("Material").text("Name")
                Text(material.isEmpty ? "未设耗材" : material).font(StudioTypography.paneTitle).lineLimit(1).help(material)
                Label(hasCalibrationChanges ? "位置草稿未保存" : "位置已保存",systemImage:hasCalibrationChanges ? "pencil" : "checkmark.circle")
                    .font(StudioTypography.metadata).foregroundStyle(hasCalibrationChanges ? accent.ink : Style.secondaryInk)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button("还原草稿") { calibrationDrafts.removeValue(forKey:draftKey) }
                .buttonStyle(StudioButtonStyle()).disabled(!hasCalibrationChanges)
            Button("保存位置") { saveCalibration() }.buttonStyle(StudioButtonStyle(primary:true)).disabled(!hasCalibrationChanges)
                .accessibilityLabel("保存 T\(plateNumber) 位置")
        }.padding(.horizontal,18).padding(.vertical,15)
    }
    private var plateDetails:some View {
        GeometryReader { area in
            let sideBySide=area.size.width>=600
            let layout=sideBySide ? AnyLayout(HStackLayout(alignment:.top,spacing:14)) : AnyLayout(VStackLayout(alignment:.leading,spacing:14))
            if plate.isEmpty {
                ContentUnavailableView("请选择板位",systemImage:"square.grid.2x2")
            } else {
                VStack(spacing:0) {
                    plateHeading.frame(maxWidth:1056)
                    ScrollView {
                        VStack(spacing:14) {
                            layout {
                                positionCoordinates
                                positionJog
                            }.fixedSize(horizontal:false,vertical:true)
                            materialPanel
                            presets
                        }.frame(maxWidth:1020).padding(.horizontal,16).padding(.bottom,16)
                            .frame(maxWidth:.infinity)
                    }
                }.disabled(model.isRunning || model.manualBusy || model.isStopping)
            }
        }.background(accent.worktop)
    }
    private var materialPanel:some View {
        HStack(spacing:10) {
            Label("板位耗材",systemImage:"square.stack").font(StudioTypography.section).fixedSize()
            Picker("选择耗材",selection:$materialID) {
                Text("请选择耗材").tag(0)
                ForEach(materials,id:\.consumableID) { material in Text(material.text("Name")).tag(material.integer("consumable_id")) }
            }.labelsHidden().tint(accent.isDark ? accent.indicator : Style.ink).frame(maxWidth:280,alignment:.leading)
            Spacer(minLength:0)
            Button("应用到 T\(plateNumber)") {
                if let material=materials.first(where:{ $0.integer("consumable_id")==materialID }) {
                    model.updateSettings { $0.assignMaterial(material,tableID:tableID,number:plateNumber) }
                }
            }.disabled(materialID==0)
            Button("清空",role:.destructive) { model.updateSettings { $0.updatePlate(tableID:tableID,number:plateNumber) { $0["Material"]=JSONObject() } } }
                .accessibilityLabel("清空 T\(plateNumber) 耗材")
        }.buttonStyle(StudioButtonStyle(compact:true)).padding(16).studioPanel()
    }
    private var presets:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("预设位置",systemImage:"slider.horizontal.3").font(StudioTypography.section)
                Spacer()
                Button("完整参数草稿…") { showPlateJSON=true }.buttonStyle(StudioButtonStyle(compact:true))
            }
            StudioRule()
                DisclosureGroup("贴壁 / 靠壁坐标") { VStack(spacing:8) { ForEach(["AgainstZ","AgainstXLeft","AgainstXRight","AdherentZ","AdherentXLeft","AdherentXRight"],id:\.self) { key in plateField(key) } }.padding(.top,8) }
                StudioRule()
                DisclosureGroup("更多 Z 高度") {
                    VStack(spacing:8) {
                        ForEach(Array(calibrationPlate.array("zMorePosBean").enumerated()),id:\.offset) { i,row in
                            HStack {
                                TextField("名称",text:heightBinding(i,"name")).studioInput(width:160)
                                ValidatedNumericField("mm",text:heightBinding(i,"pos"),rule:.decimal(min:0)).frame(width:80).accessibilityLabel("更多 Z 高度 \(i+1)")
                                Button { updateHeight { if $0.indices.contains(i) { $0.remove(at:i) } } } label:{ Image(systemName:"minus.circle") }
                            }
                        }
                        Button("新增高度") { updateHeight { $0.append(["id":($0.map { $0.integer("id") }.max() ?? 0)+1,"name":"高度 \($0.count+1)","pos":calibrationPlate.text("ZPos","0"),"isSelect":false]) } }
                        Text("可在步骤参数中选择这些 Z 高度。").font(StudioTypography.caption).foregroundStyle(.secondary)
                    }.padding(.top,8)
                }
        }.font(StudioTypography.body).padding(16).studioPanel()
    }
    var body:some View {
        LiveTwoColumns(leftWidth:$sidebarWidth,minimum:480,rightMinimum:430,label:"调整板位列表与参数栏宽度",left:plateList,right:plateDetails)
        .onAppear {
            isVisible=true
            restoreRememberedSelection()
            readCurrentPositionIfIdle()
        }.onDisappear { isVisible=false;showPlungerSettings=false }
        .onChange(of:draftKey) { showPlungerSettings=false }
        .onChange(of:bluetooth.ready) { _,ready in if ready { readCurrentPositionIfIdle() } }
        .onChange(of:model.mode) { _,_ in showPlungerSettings=false;readCurrentPositionIfIdle() }
        .onChange(of:model.workspaceIdentity) { _,_ in
            // Imported workspaces may reuse table IDs and plate numbers.
            // Their coordinates must never inherit a previous workspace's draft.
            calibrationDrafts.removeAll();materialID=0;showPlateJSON=false;editingTableName=false;showPlungerSettings=false
            restoreRememberedSelection()
            readCurrentPositionIfIdle()
        }
        .alert("删除「\(pendingDeletion?.name ?? "")」？",isPresented:Binding(get:{ pendingDeletion != nil },set:{ if !$0 { pendingDeletion=nil } }),presenting:pendingDeletion) { request in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { applyDeletion(request) }
        } message:{ request in Text(request.message) }
        .sheet(isPresented:$showNewTable) {
            VStack(alignment:.leading,spacing:16) {
                Text("新建板位组合").font(.title2)
                TextField("组合名称",text:$newTableName).studioInput(width:300)
                Picker("移液头量程",selection:$newTableRange) { Text("20 µL").tag(20);Text("1000 µL").tag(1000) }
                HStack {
                    Text("板位数").font(StudioTypography.row)
                    Button { newTableCount-=1 } label:{ Image(systemName:"minus") }
                        .disabled(newTableCount==0).accessibilityLabel("减少板位")
                    Text("\(newTableCount)").monospacedDigit().frame(width:24)
                    Button { newTableCount+=1 } label:{ Image(systemName:"plus") }
                        .disabled(newTableCount==48).accessibilityLabel("增加板位")
                    Spacer()
                    Button("从零开始") { newTableCount=0 }.disabled(newTableCount==0)
                }.buttonStyle(StudioButtonStyle(compact:true))
                .onChange(of:newTableCount) { previous,count in
                    newTableSelection=count>previous ? count : min(count,newTableSelection)
                }
                PlateMap(plates:(0..<newTableCount).map { ["Number":$0+1] },selection:$newTableSelection,compact:true)
                    .frame(minHeight:138,alignment:.top).padding(14).studioPanel()
                Text(newTableCount==0 ? "用「＋」添加第一个板位后即可创建组合。" : "点选创建后要编辑的板位。新板位的坐标均为 0，需要分别设置坐标和耗材。")
                    .font(StudioTypography.caption).foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
                HStack {
                    Spacer();Button("取消") { showNewTable=false }
                    Button("创建") { createTable() }.disabled(newTableCount==0 || newTableName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width:440)
        }
        .sheet(isPresented:$showPlateJSON) {
            JSONEditor(title:"T\(plateNumber) 参数草稿 · 应用后仍需保存此板位位置",initial:pretty(calibrationPlate),onSave:{ text in
                do { guard let object=try jsonObject(Data(text.utf8)) as? JSONObject,object.integer("Number")==plateNumber else { throw ControlError.invalid("板位需要 JSON 对象且板位编号保持一致") };updateCalibration { $0.replace(with:object) };showPlateJSON=false } catch { model.error=error.localizedDescription }
            },onCancel:{ showPlateJSON=false })
        }
    }
    private var positionCoordinates:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("板位坐标",systemImage:"scope").font(StudioTypography.section)
                Spacer()
                Text("mm").font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
            }.frame(height:28)
            VStack(spacing:0) {
                ForEach(coordinates,id:\.self) { key in
                    plateField(key)
                    StudioRule()
                }
            }
            Picker("孔行 Y 方向",selection:Binding(get:{ (calibrationPlate["_macFirstRow"] as? Bool ?? (plateNumber<=plates.count/2)) ? 1 : 0 },set:{ value in updateCalibration { $0.set("_macFirstRow",value:value==1) } })) {
                Text("行号增加，Y 减小").tag(1);Text("行号增加，Y 增大").tag(0)
            }.tint(accent.isDark ? accent.indicator : Style.ink)
            Button {
                let values=model.positionMM;guard values.count==4 else { return }
                updateCalibration { draft in for (i,key) in ["XPos","YPos","ZPos"].enumerated() { draft.set(key,value:formatNumber(values[i])) } }
            } label:{ Label("用当前 X / Y / Z 填入草稿",systemImage:"square.and.arrow.down").frame(maxWidth:.infinity) }
                .buttonStyle(StudioButtonStyle()).disabled(model.mode != "hardware" || !bluetooth.ready || model.positionMM.count != 4 || model.manualFault != nil)
            StudioRule()
            VStack(alignment:.leading,spacing:7) {
                Text("移动目标  ·  X \(plate.text("XPos"))   Y \(plate.text("YPos"))   Z 0 mm")
                    .font(StudioTypography.caption).monospacedDigit().foregroundStyle(Style.secondaryInk)
                if hasCalibrationChanges {
                    Text("移动仍使用已保存的 X、Y 坐标。").font(StudioTypography.caption).foregroundStyle(accent.ink)
                }
                Button { model.moveToPlate(tableID:tableID,number:plateNumber) } label:{
                    Label("移动到 T\(plateNumber) 上方",systemImage:"location").frame(maxWidth:.infinity)
                }.buttonStyle(StudioButtonStyle())
                    .disabled(plate.isEmpty || model.manualBusy || model.isStopping || bluetooth.busy || (model.mode=="hardware" && !bluetooth.ready))
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(16).studioPanel()
    }
    private var positionJog:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(model.mode=="simulation" ? "模拟位置 · mm" : "当前位置 · mm",systemImage:"move.3d").font(StudioTypography.section)
                Spacer()
                Button { model.query(true) } label:{ Label("读取位置",systemImage:"arrow.clockwise") }
                    .buttonStyle(StudioButtonStyle(compact:true))
                    .disabled(model.mode != "hardware" || !bluetooth.ready || bluetooth.busy || model.manualBusy || model.isStopping)
            }
            StudioAxisReadout(values:model.positionMM)
            HStack {
                Text("点动").font(StudioTypography.section)
                Spacer()
                Text("距离 · mm").font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
            }.padding(.top,4)
            VStack(spacing:0) {
                StudioRule()
                jogRow("X","xFixedStep",1,2,"左","右")
                StudioRule()
                jogRow("Y","yFixedStep",17,18,"前","后")
                StudioRule()
                jogRow("Z","zFixedStep",33,34,"上","下")
                StudioRule()
            }
            VStack(alignment:.leading,spacing:6) {
                Text("每次移动后自动核对坐标。读取位置不会改写板位。")
                Label("Z 最大位置不受设备限位参数约束。",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(Style.graphite)
            }.font(StudioTypography.caption).foregroundStyle(Style.secondaryInk).fixedSize(horizontal:false,vertical:true)
            if !model.manualStatus.isEmpty { Text(model.manualStatus).font(StudioTypography.caption) }
            if let fault=model.manualFault { Text(fault).font(StudioTypography.caption).foregroundStyle(.red) }
            DisclosureGroup("额外设置 · 移液轴",isExpanded:$showPlungerSettings) {
                VStack(spacing:10) {
                    let positions=model.positionMM
                    let reference=plate.text("ImbPos","未设置")
                    VStack(spacing:8) {
                        plungerValue(model.mode=="simulation" ? "模拟位置" : "当前位置",positions.count==4 ? formatNumber(positions[3])+" mm" : "未读取")
                        plungerValue("零位参考",model.workspace.plungerZeroReference+" mm")
                        plungerValue("T\(plateNumber) 板位参考",Double(reference).map { formatNumber($0)+" mm" } ?? reference).help(reference)
                    }.padding(12).background(accent.canvas,in:RoundedRectangle(cornerRadius:10))
                    Text("零位仅供参考。点动按下方距离移动柱塞。")
                        .font(StudioTypography.caption).foregroundStyle(Style.secondaryInk).frame(maxWidth:.infinity,alignment:.leading)
                    jogRow("移液轴","imbibingFixedStep",49,50,"吸","排")
                }.font(StudioTypography.metadata).monospacedDigit().padding(.top,8)
            }.font(StudioTypography.row)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(16).studioPanel()
    }
    private func plungerValue(_ title:String,_ value:String)->some View {
        HStack {
            Text(title).foregroundStyle(Style.secondaryInk)
            Spacer()
            Text(value).fontWeight(.medium)
        }.accessibilityElement(children:.combine)
    }
    private func jogRow(_ axis:String,_ key:String,_ first:Int,_ second:Int,_ firstTitle:String,_ secondTitle:String)->some View {
        let distance=Binding(get:{ model.workspace.config.text(key) },set:{ value in
            model.updateTables { tables in
                var config=tables.object("ZWorkConfig")
                config[key]=value
                tables["ZWorkConfig"]=config
            }
        })
        return HStack(spacing:8) {
            Text(axis).font(StudioTypography.row).frame(width:42,alignment:.leading)
            ValidatedNumericField("距离",text:distance,rule:.decimal(min:Double.leastNonzeroMagnitude))
                .multilineTextAlignment(.trailing).monospacedDigit().frame(minWidth:54,maxWidth:100).accessibilityLabel(axis+" 点动距离")
            Text("mm").font(StudioTypography.caption).foregroundStyle(Style.secondaryInk)
            Spacer(minLength:0)
            Button { model.jog(direction:first,distance:distance.wrappedValue) } label:{ Text(firstTitle).frame(width:26) }
                .accessibilityLabel(axis+" 点动"+firstTitle)
            Button { model.jog(direction:second,distance:distance.wrappedValue) } label:{ Text(secondTitle).frame(width:26) }
                .accessibilityLabel(axis+" 点动"+secondTitle)
        }.buttonStyle(StudioButtonStyle(compact:true)).frame(minHeight:44)
            .disabled(model.manualControlsLocked || (model.mode=="hardware" && !bluetooth.ready))
    }
    func heightBinding(_ i:Int,_ key:String)->Binding<String> { Binding(get:{ let rows=calibrationPlate.array("zMorePosBean");return rows.indices.contains(i) ? rows[i].text(key) : "" },set:{ value in updateHeight { if $0.indices.contains(i) { $0[i][key]=value } } }) }
    func updateHeight(_ change:(inout [JSONObject])->Void) {
        var rows=calibrationPlate.array("zMorePosBean");change(&rows)
        updateCalibration { $0.set("zMorePosBean",value:rows) }
    }
    func plateField(_ key:String)->some View {
        let titles=["XPos":"X 位置","YPos":"Y 位置","ZPos":"Z 位置","ZGradientPos":"完成后抬升至 Z"]
        return HStack(spacing:8) {
            Text(titles[key] ?? fieldLabel(key)).font(StudioTypography.row).frame(maxWidth:.infinity,alignment:.leading)
            ValidatedNumericField("未设置",text:Binding(get:{ calibrationPlate.text(key) },set:{ value in updateCalibration { $0.set(key,value:value.isEmpty ? nil : value) } }),rule:.decimal(min:0,allowEmpty:!coordinates.contains(key)))
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width:106).accessibilityLabel(fieldLabel(key))
        }.frame(minHeight:44)
    }
    func tableLabel(_ table:JSONObject)->String {
        let range=table.integer("_macHeadRange")
        return table.text("NickName",table.text("MatrixName","组合 \(table.integer("id"))"))+" · "+([20,1000].contains(range) ? "\(range) µL" : "量程未指定")
    }
    func editSettings(_ change:(inout Workspace) throws ->Void) {
        var failure:Error?
        model.updateSettings { workspace in do { try change(&workspace) } catch { failure=error } }
        if let failure=failure { model.error=failure.localizedDescription }
    }
    func updateCalibration(_ change:(inout PlateCalibrationDraft)->Void) {
        guard !plate.isEmpty,!model.manualControlsLocked else { return }
        var draft=calibrationDrafts[draftKey] ?? PlateCalibrationDraft(plate:plate,tableID:tableID)
        change(&draft);calibrationDrafts[draftKey]=draft
    }
    func saveCalibration() {
        guard let draft=calibrationDrafts[draftKey],draft.hasChanges,!model.manualControlsLocked else { return }
        var failure:Error?
        model.updateSettings { workspace in
            do { try workspace.savePlateCalibration(draft,tableID:tableID,number:plateNumber) }
            catch { failure=error }
        }
        if let failure=failure { model.error=failure.localizedDescription;return }
        calibrationDrafts.removeValue(forKey:draftKey);model.save()
    }
    func readCurrentPositionIfIdle() {
        guard isVisible,model.mode=="hardware",bluetooth.ready,!bluetooth.busy,!model.manualControlsLocked else { return }
        model.query(true)
    }
    func rememberSelection() {
        guard !plate.isEmpty,!model.manualControlsLocked else { return }
        let stored=model.workspace.tables["_macPositionSelection"] as? JSONObject ?? [:]
        if stored.integer("tableID")==tableID,stored.integer("plateNumber")==plateNumber,
           stored.object("plateByTable").integer(String(tableID))==plateNumber { return }
        let selection=PositionSettingsSelection(tableID:tableID,plateNumber:plateNumber)
        model.rememberPositionSelection(selection)
    }
    func restoreRememberedSelection() {
        let remembered=model.workspace.positionSettingsSelection()
        tableID=remembered.tableID;plateNumber=remembered.plateNumber
        // Record a valid first display too, before a later manual-page change
        // can alter the legacy fallback. Already remembered selections are a no-op.
        rememberSelection()
    }
    func selectTable(_ id:Int,plateNumber requested:Int?=nil) {
        let remembered=model.workspace.positionSettingsSelection(tableID:id)
        tableID=remembered.tableID
        plateNumber=requested.flatMap { n in plates.contains(where:{ $0.integer("Number")==n }) ? n : nil } ?? remembered.plateNumber
        materialID=0;rememberSelection()
    }
    func selectPlate(_ number:Int) {
        guard number != plateNumber || materialID != 0 else { return }
        plateNumber=number;materialID=0;rememberSelection()
    }
    func copyTable() {
        var copied:Int?
        model.updateSettings { copied=$0.copyTable(tableID) }
        if let copied=copied { selectTable(copied) }
    }
    func createTable() {
        var created:Int?
        editSettings { created=try $0.createTable(name:newTableName,range:newTableRange,plateCount:newTableCount) }
        if let created=created { selectTable(created,plateNumber:newTableSelection);showNewTable=false }
    }
    func clearCalibrationDrafts(tableID:Int) { calibrationDrafts=calibrationDrafts.filter { !$0.key.hasPrefix("\(tableID):") } }
    func addPlate() {
        var added:Int?
        editSettings { added=try $0.addTablePlate(tableID) }
        if let added=added { selectPlate(added) }
    }
    private func requestTableDeletion() {
        if let issue=model.workspace.tableRemovalIssue(tableID) { model.error=issue;return }
        pendingDeletion = .table(id:tableID,name:table.text("NickName",table.text("MatrixName","板位组合")))
    }
    private func requestPlateDeletion() {
        if let issue=model.workspace.plateRemovalIssue(tableID:tableID,number:plateNumber) { model.error=issue;return }
        pendingDeletion = .plate(tableID:tableID,number:plateNumber)
    }
    private func applyDeletion(_ request:DeckDeletion) {
        guard !model.manualControlsLocked else { return }
        switch request {
        case .plate(let id,let number):
            guard id==tableID,number==plateNumber else { return }
            let previousCount=plates.count
            editSettings { try $0.removeTablePlate(tableID:id,number:number,archive:false) }
            if plates.count != previousCount { clearCalibrationDrafts(tableID:id);selectPlate(min(number,plates.count)) }
        case .table(let id,_):
            guard id==tableID else { return }
            editSettings { try $0.removeTable(id,archive:false) }
            if model.workspace.worktable(id).isEmpty { clearCalibrationDrafts(tableID:id);selectTable(model.workspace.positionSettingsSelection().tableID) }
        }
    }

}
extension Dictionary where Key==String,Value==Any { var consumableID:Int { integer("consumable_id") } }

struct SpeedSettingsView:View {
    @ObservedObject var model:AppModel
    @Environment(\.studioAccent) private var accent
    @State private var selected="XSpeed"
    @State private var page="speeds"
    @State private var parameterGroup="X 轴"
    @State private var editPlunger=false
    @AppStorage("speedNavigationWidth") private var leftWidth=220.0
    let names=["XSpeed":"X 轴","YSpeed":"Y 轴","ZSpeed":"Z 轴","LoadSecondSpeed":"装头第二段","UnLoadSpeed":"退头","AspSpeed":"吸液","TrapSpeed":"排液","MixAspSpeed":"混匀吸液","MixTrapSpeed":"混匀排液","BlowSpeed":"吹样"]
    let positioningSpeedKeys=["xAccSpeed","xSpeed","yAccSpeed","ySpeed","zAccSpeed","zSpeed"]
    let preservedKeys=SpeedTable.legacyKeys+["axis","axisName","dosage","trapPlate","unLoadPlate","id","zLimitPos"]
    private let plungerGroup="额外设置 · 移液轴"
    var groups:[JSONObject] { model.workspace.tables["SpeedConfig"] as? [JSONObject] ?? [] }
    var rows:[JSONObject] { groups.first { $0.text("SpeedType")==selected }?.array("SpeedList") ?? [] }
    private var speedSections:[(name:String,types:[String])] {
        let definitions=[("定位轴",["XSpeed","YSpeed","ZSpeed"]),("液体操作",["AspSpeed","TrapSpeed","MixAspSpeed","MixTrapSpeed","BlowSpeed"]),("枪头操作",["LoadSecondSpeed","UnLoadSpeed"])]
        let known=Set(definitions.flatMap { $0.1 })
        var sections=definitions.map { (name:$0.0,types:$0.1.filter { type in groups.contains { $0.text("SpeedType")==type } }) }.filter { !$0.types.isEmpty }
        let other=groups.map { $0.text("SpeedType") }.filter { !known.contains($0) }
        if !other.isEmpty { sections.append((name:"其他速度",types:other)) }
        return sections
    }
    private var parameterGroups:[(name:String,keys:[String],readOnly:Bool)] {
        let definitions:[(String,[String])]=[
            ("X 轴",["xCoefficient","xScrewPitch","xLimitPos","xFixedStep"]),
            ("Y 轴",["yCoefficient","yScrewPitch","yLimitPos","yFixedStep"]),
            ("Z 轴",["zCoefficient","zScrewPitch","zFixedStep"]),
            ("装头与卸头",["loadSecondSpacing","unLoadSpacing"]),
            ("新程序默认档位",ProgramSpeed.types.compactMap { ProgramSpeed.configKeys[$0] }),
            ("附件",["shockPlate","shockModuleNumber"]),
            (plungerGroup,["imbCoefficient","imbScrewPitch","imbProportion","imbLimitPos","imbibingFixedStep"])
        ]
        var remaining=Set(model.workspace.config.keys.filter { $0 != "imbZero" && !preservedKeys.contains($0) && !positioningSpeedKeys.contains($0) })
        var result:[(name:String,keys:[String],readOnly:Bool)]=[]
        for (name,ordered) in definitions {
            let keys=ordered.filter { remaining.contains($0) }
            if !keys.isEmpty { result.append((name,keys,false));remaining.subtract(keys) }
        }
        if !remaining.isEmpty { result.append(("其他参数",remaining.sorted(),false)) }
        let positioning=positioningSpeedKeys.filter { model.workspace.config[$0] != nil }
        if !positioning.isEmpty { result.append(("定位速度保留值",positioning,true)) }
        let preserved=preservedKeys.filter { model.workspace.config[$0] != nil }
        if !preserved.isEmpty { result.append(("原 APP 保留值",preserved,true)) }
        return result
    }
    private var selectedParameters:(name:String,keys:[String],readOnly:Bool)? { parameterGroups.first { $0.name==parameterGroup } ?? parameterGroups.first }
    var body:some View {
        LiveTwoColumns(leftWidth:$leftWidth,minimum:200,rightMinimum:432,label:"调整设置列表与参数栏宽度",left:navigation,right:Group {
            if page=="speeds" { speedDetail }
            else { parameterDetail }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).background(accent.worktop))
        .disabled(model.manualControlsLocked)
        .onChange(of:page) { editPlunger=false }
        .onChange(of:parameterGroup) { editPlunger=false }
        .onChange(of:model.workspaceIdentity) { editPlunger=false }
        .onDisappear { editPlunger=false }
        .onAppear { if !groups.contains(where:{ $0.text("SpeedType")==selected }) { selected=groups.first?.text("SpeedType") ?? "" } }
    }
    private var navigation:some View {
        VStack(alignment:.leading,spacing:0) {
            Text("速度与设备参数").font(StudioTypography.paneTitle).padding([.horizontal,.top],16)
            Picker("设置内容",selection:$page) { Text("速度表").tag("speeds");Text("设备参数").tag("parameters") }
                .pickerStyle(.segmented).labelsHidden().padding(14)
            StudioRule()
            if page=="speeds" {
                let sections=speedSections
                StudioSelectionList(items:sections.flatMap(\.types),selection:selected,select:{ selected=$0 }) { type,active in
                    if let section=sections.first(where:{ $0.types.first==type }) {
                        Text(section.name).studioGroupLabel()
                    }
                    Button { selected=type } label:{
                        HStack(spacing:10) {
                            Image(systemName:speedSymbol(type)).frame(width:18).accessibilityHidden(true)
                            Text(names[type] ?? type)
                        }.padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:37,alignment:.leading)
                    }.buttonStyle(StudioChoiceStyle(selected:active)).accessibilityAddTraits(active ? .isSelected : [])
                }.padding(.horizontal,10)
            } else {
                let groups=parameterGroups
                StudioSelectionList(items:groups.map(\.name),selection:selectedParameters?.name,select:{ parameterGroup=$0 }) { name,active in
                    Button { parameterGroup=name } label:{
                        HStack {
                            Text(name)
                            Spacer(minLength:4)
                            if groups.first(where:{ $0.name==name })?.readOnly == true || (name==plungerGroup && !editPlunger) {
                                Image(systemName:"lock").font(StudioTypography.caption).accessibilityLabel("只读")
                            }
                        }.padding(.horizontal,10).frame(minHeight:38)
                    }.buttonStyle(StudioChoiceStyle(selected:active)).accessibilityAddTraits(active ? .isSelected : [])
                }.padding(10)
            }
            StudioRule()
            Button("恢复默认栏宽") { leftWidth=220 }.buttonStyle(StudioButtonStyle(compact:true)).padding(12)
        }.frame(maxHeight:.infinity,alignment:.topLeading).background(accent.surface)
    }
    private func speedSymbol(_ type:String)->String {
        let symbols=["XSpeed":"arrow.left.and.right","YSpeed":"arrow.up.and.down","ZSpeed":"arrow.up.and.down.square","AspSpeed":"eyedropper","TrapSpeed":"drop","MixAspSpeed":"arrow.triangle.2.circlepath","MixTrapSpeed":"arrow.triangle.2.circlepath","BlowSpeed":"wind","LoadSecondSpeed":"arrow.down.to.line","UnLoadSpeed":"arrow.up.to.line"]
        return symbols[type] ?? "speedometer"
    }
    private var speedDetail:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text((names[selected] ?? selected)+"速度").font(StudioTypography.pageTitle)
                    Text("拖动滑块或直接输入整数（0–255），单位沿用设备协议。")
                        .font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
                    if selected=="UnLoadSpeed" {
                        Text("退头参数会写入指令，固件是否按设定调速尚未确认。")
                            .font(StudioTypography.metadata).foregroundStyle(accent.ink)
                    }
                }
                Spacer()
                ContextSaveControls(model:model,title:"保存速度")
            }.padding(20)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    VStack(spacing:0) {
                        HStack(spacing:22) {
                            Text("档位").frame(width:40)
                            Text("加速度").frame(maxWidth:.infinity,alignment:.trailing)
                            Text("速度").frame(maxWidth:.infinity,alignment:.trailing)
                        }.font(StudioTypography.section).foregroundStyle(Style.secondaryInk).frame(height:42)
                        ForEach(rows,id:\.gear) { row in
                            StudioRule()
                            HStack(spacing:22) {
                                Text("\(row.gear)").font(.system(size:13,weight:.semibold,design:.rounded))
                                    .frame(width:40,height:26).background(accent.canvas,in:RoundedRectangle(cornerRadius:8))
                                speedValue(row,key:"accSpeed")
                                speedValue(row,key:"speed")
                            }.frame(height:46)
                        }
                    }.id(selected).padding(.horizontal,18).padding(.bottom,6).studioPanel()
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Image(systemName:"info.circle").accessibilityHidden(true)
                        Text(ProgramSpeed.types.contains(selected)
                             ? "新程序或重新选档时读取此表。已有程序和手动操作请在各自的“通用速度”中调整。"
                             : "吸液、排液与混匀步骤按所选档位读取此表，修改会在下次执行时生效。")
                    }.font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
                        .fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
                }.padding(.horizontal,20).padding(.bottom,20)
            }
        }.frame(maxWidth:900,maxHeight:.infinity,alignment:.top)
    }
    private func speedValue(_ row:JSONObject,key:String)->some View {
        let type=selected,gear=row.gear
        let label="\(names[type] ?? type) 第\(gear)档 \(key=="accSpeed" ? "加速度" : "速度")"
        let text=Binding<String>(get:{
            groups.first { $0.speedType==type }?.array("SpeedList").first { $0.gear==gear }?.text(key) ?? ""
        },set:{ value in
            guard selected==type else { return }
            model.updateTables { tables in
                var all=tables["SpeedConfig"] as? [JSONObject] ?? []
                guard let group=all.firstIndex(where:{ $0.speedType==type }) else { return }
                var list=all[group].array("SpeedList")
                guard let index=list.firstIndex(where:{ $0.gear==gear }) else { return }
                list[index][key]=value
                all[group]["SpeedList"]=list
                tables["SpeedConfig"]=all
            }
        })
        return SpeedValueEditor(text:text,label:label,tint:key=="speed" ? accent.fill : (accent.isDark ? accent.secondary : Style.secondaryInk))
    }
    @ViewBuilder private var parameterDetail:some View {
        if let group=selectedParameters {
            VStack(alignment:.leading,spacing:0) {
                HStack { Text(group.name).font(StudioTypography.paneTitle);Spacer();if !group.readOnly { ContextSaveControls(model:model,title:"保存参数") } }.padding([.top,.horizontal],22)
                if group.name==plungerGroup {
                    HStack {
                        Label("零位参考  \(model.workspace.plungerZeroReference) mm",systemImage:"lock").monospacedDigit()
                        Spacer()
                        Toggle("允许编辑参数",isOn:$editPlunger).toggleStyle(.switch)
                    }.font(StudioTypography.metadata).padding(.horizontal,22).padding(.vertical,16)
                } else {
                    Text(group.readOnly ? "原值保留 · 只读" : "设备参数").font(StudioTypography.caption).foregroundStyle(.secondary).padding(.horizontal,22).padding(.top,8).padding(.bottom,16)
                }
                if group.readOnly {
                    ScrollView {
                        VStack(alignment:.leading,spacing:0) {
                            Text(group.name=="定位速度保留值"
                                 ? "当前固件不采用这些定位速度字段；板位定位与 Z 回零使用固件固定速度。"
                                 : "这些原 APP 字段不参与当前指令。Z 限位为设备维护原值，不作为 Mac 的 Z 行程限制。")
                                .font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk).padding(.bottom,14)
                            ForEach(group.keys,id:\.self) { key in
                                StudioRule()
                                HStack { Text(fieldLabel(key));Spacer(minLength:24);Text(model.workspace.config.text(key)).monospacedDigit() }.frame(minHeight:44).help(key)
                            }
                        }.font(StudioTypography.body).padding(18).studioPanel().padding(.horizontal,20).padding(.bottom,20)
                    }
                } else {
                    RecordFields(title:group.name,object:Binding(get:{ model.workspace.config },set:{ value in model.updateTables { $0["ZWorkConfig"]=value } }),keys:group.keys,showsTitle:false,groupsFields:false)
                        .disabled(group.name==plungerGroup && !editPlunger)
                }
            }.frame(maxWidth:900,maxHeight:.infinity,alignment:.topLeading)
        } else { Text("没有设备参数").foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity) }
    }
}

private struct SpeedValueEditor:View {
    @Binding var text:String
    let label:String
    let tint:Color
    @State private var preview:Int?
    var body:some View {
        HStack(spacing:12) {
            SpeedSlider(text:$text,preview:$preview,label:label,tint:tint).frame(maxWidth:.infinity).frame(height:32)
            ValidatedNumericField("0",text:Binding(get:{ preview.map(String.init) ?? text },set:{ text=$0 }),rule:SpeedTable.valueRule)
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width:76).accessibilityLabel(label)
        }.frame(maxWidth:.infinity)
    }
}

private struct SpeedSlider:NSViewRepresentable {
    @Binding var text:String
    @Binding var preview:Int?
    let label:String
    let tint:Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioAccent) private var accent

    func makeNSView(context:Context)->Control {
        let slider=Control()
        slider.minValue=Double(SpeedTable.valueRange.lowerBound)
        slider.maxValue=Double(SpeedTable.valueRange.upperBound)
        slider.isContinuous=true
        slider.target=slider
        slider.action=#selector(Control.changed)
        slider.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return slider
    }
    func updateNSView(_ slider:Control,context:Context) {
        slider.isEnabled=enabled
        slider.appearance=accent.appearance
        slider.accent=accent
        slider.trackFillColor=NSColor(tint)
        slider.setAccessibilityLabel(label)
        if !slider.dragging { slider.integerValue=SpeedTable.valueRule.intValue(text) ?? 0 }
        slider.needsDisplay=true
        slider.onChange={ number,tracking in
            if tracking { preview=number;return }
            preview=nil
            guard enabled,SpeedTable.valueRule.intValue(text) != number else { return }
            text=String(number)
        }
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:Control,context:Context)->CGSize? {
        CGSize(width:proposal.width ?? 120,height:32)
    }
    final class Control:NSSlider {
        var accent=StudioAccent.standard
        private var offset:CGFloat?
        private let radius:CGFloat=8
        private var travel:CGFloat { max(1,bounds.width-2*radius) }
        private var center:CGFloat { radius+travel*doubleValue/maxValue }
        var dragging:Bool { offset != nil }
        var onChange:((Int,Bool)->Void)?
        override var acceptsFirstResponder:Bool { isEnabled }
        override func draw(_ dirtyRect:NSRect) {
            let tint=trackFillColor ?? .controlAccentColor
            let track=NSRect(x:radius,y:bounds.midY-2,width:travel,height:4)
            let rail=accent.isDark ? accent.secondaryColor.withAlphaComponent(0.25) : NSColor(white:0.9,alpha:1)
            rail.setFill()
            NSBezierPath(roundedRect:track,xRadius:2,yRadius:2).fill()
            tint.withAlphaComponent(isEnabled ? 1 : 0.4).setFill()
            NSBezierPath(roundedRect:NSRect(x:radius,y:track.minY,width:center-radius,height:4),xRadius:2,yRadius:2).fill()
            let knob=NSRect(x:center-radius,y:bounds.midY-radius,width:2*radius,height:2*radius)
            NSBezierPath(ovalIn:knob).fill()
            let inset:CGFloat=dragging ? 4 : 2
            (accent.isDark ? accent.canvasColor : NSColor.white).setFill()
            NSBezierPath(ovalIn:knob.insetBy(dx:inset,dy:inset)).fill()
        }
        @objc func changed() { onChange?(Int(doubleValue.rounded()),dragging) }
        private func track(_ event:NSEvent,finished:Bool) {
            guard let offset else { return }
            let location=convert(event.locationInWindow,from:nil).x-offset
            doubleValue=(maxValue*min(1,max(0,(location-radius)/travel))).rounded()
            if finished { self.offset=nil }
            needsDisplay=true
            changed()
        }
        override func mouseDown(with event:NSEvent) {
            guard isEnabled else { return }
            window?.makeFirstResponder(self)
            let distance=convert(event.locationInWindow,from:nil).x-center
            offset=abs(distance)<=radius ? distance : 0
            track(event,finished:false)
        }
        override func mouseDragged(with event:NSEvent) { track(event,finished:false) }
        override func mouseUp(with event:NSEvent) { track(event,finished:true) }
        override func keyDown(with event:NSEvent) {
            guard isEnabled,event.keyCode==123 || event.keyCode==124 else { super.keyDown(with:event);return }
            integerValue=min(Int(maxValue),max(0,integerValue+(event.keyCode==123 ? -1 : 1)))
            changed()
        }
    }
}

extension Dictionary where Key==String,Value==Any { var speedType:String { text("SpeedType") };var gear:Int { integer("gear") } }

struct RecordFields:View {
    let title:String
    @Binding var object:JSONObject
    let keys:[String]
    var showsTitle=true
    var groupsFields=true
    private var fieldGroups:[(title:String,keys:[String])] {
        let definitions:[(String,[String])]=[
            ("基本信息",["Name","Code","Factory","liquid_type","liquid_id","model","type","SupplyType"]),
            ("容量与通道",["Volume","range","module","ChannelNum"]),
            ("孔位与间距",["HoleRow","HoleColum","HoleDiameter","WellDiameter","XSpacing","YSpacing","XOffset","YOffset","IsStright"]),
            ("外形尺寸",["LengthNum","WidthNum","HeightNum","DepthNum","StandardHeight"]),
            ("曲线参数",["parameter1","parameter2"]),
            ("补偿设置",["trapping_type","nature","start_imbibing","end_imbibing","compensation"]),
            ("X 轴",["xCoefficient","xScrewPitch","xLimitPos","xFixedStep"]),
            ("Y 轴",["yCoefficient","yScrewPitch","yLimitPos","yFixedStep"]),
            ("Z 轴",["zCoefficient","zScrewPitch","zLimitPos","zFixedStep"]),
            ("移液轴",["imbCoefficient","imbScrewPitch","imbProportion","imbLimitPos","imbibingFixedStep"]),
            ("装头与卸头",["loadSecondSpacing","unLoadSpacing"]),
            ("新程序默认速度档",ProgramSpeed.types.compactMap { ProgramSpeed.configKeys[$0] }),
            ("附件",["shockPlate","shockModuleNumber"])
        ]
        var remaining=Set(keys),result:[(title:String,keys:[String])]=[]
        for (title,ordered) in definitions {
            let group=ordered.filter { remaining.contains($0) }
            guard !group.isEmpty else { continue }
            result.append((title,group));remaining.subtract(group)
        }
        let others=keys.filter { remaining.contains($0) }
        if !others.isEmpty { result.append((result.isEmpty ? "参数" : "其他参数",others)) }
        return result
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                if showsTitle { Text(title).font(StudioTypography.paneTitle) }
                if groupsFields {
                    ForEach(fieldGroups,id:\.title) { group in
                        fieldPanel(group.keys,heading:group.title)
                    }
                } else {
                    fieldPanel(keys,heading:nil)
                }
            }.font(StudioTypography.body).padding(.horizontal,20).padding(.bottom,20)
        }
    }
    private func fieldPanel(_ keys:[String],heading:String?)->some View {
        VStack(alignment:.leading,spacing:12) {
            if let heading {
                Text(heading).font(StudioTypography.section)
                StudioRule()
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:326),spacing:32)],spacing:12) {
                ForEach(keys,id:\.self) { key in fieldRow(key) }
            }
        }.padding(18).studioPanel()
    }
    private func fieldRow(_ key:String)->some View {
        HStack(spacing:10) {
            Text(fieldLabel(key)).frame(minWidth:100,maxWidth:.infinity,alignment:.leading)
            if let value=object[key] as? NSNumber,CFGetTypeID(value)==CFBooleanGetTypeID() {
                Toggle(fieldLabel(key),isOn:Binding(get:{ object[key] as? Bool ?? false },set:{ object[key]=$0 })).labelsHidden()
            } else if let rule=NumericRules.parameter(key:key) {
                let missingOffset=object[key]==nil && (key=="XOffset" || key=="YOffset")
                ValidatedNumericField(missingOffset ? "未设置" : "数字",text:Binding(get:{ object.text(key) },set:{ object[key]=$0 }),rule:missingOffset ? .decimal(allowEmpty:true) : rule)
                    .multilineTextAlignment(.trailing).monospacedDigit().frame(width:144).accessibilityLabel(fieldLabel(key))
            } else {
                TextField("",text:Binding(get:{ object.text(key) },set:{ object[key]=$0 })).studioInput(width:176).accessibilityLabel(fieldLabel(key))
            }
        }.frame(minHeight:30).help(key)
    }
}

