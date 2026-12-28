import SwiftUI
import AppKit

struct QuickRunView:View {
    @ObservedObject var model:AppModel
    @Environment(\.studioAccent) private var accent
    @State private var catalog:QuickCatalog?
    @State private var input=QuickInput()
    @State private var setting:QuickRecipe?
    @State private var preview:Program?
    @State private var wellView=false
    @State private var advanced=false
    @State private var loadError:String?
    @State private var lastColumns:Int?
    @State private var lastStatus=""
    @State private var showHistory=false
    private var url:URL { model.dataDirectory.appendingPathComponent("quick-templates.json") }
    private var busy:Bool { model.manualControlsLocked }
    private var running:Bool { model.isRunningQuick }
    private var hardware:Bool { model.mode=="hardware" }
    private var recipe:QuickRecipe? { catalog?.current }

    var body:some View {
        Group {
            if let t=recipe {
                GeometryReader { geometry in
                    let compact=geometry.size.height<710
                    let extra=max(0,min(120,(geometry.size.height-630)*0.68))
                    VStack(spacing:0) {
                        header(t)
                            .padding(.horizontal,24).padding(.vertical,compact ? 12:18)
                        VStack(spacing:0) {
                            HStack(spacing:0) {
                                ScrollView {
                                    parameters(t,spacing:15+extra/15).padding(.horizontal,22).padding(.vertical,compact ? 15:22)
                                }.frame(width:min(446,geometry.size.width*0.37))
                                Divider()
                                ScrollView {
                                    diagrams(t,extra:extra).padding(.horizontal,24).padding(.vertical,compact ? 15:22)
                                }.frame(maxWidth:.infinity)
                            }
                            Divider()
                            actionBar(t).padding(.horizontal,22).padding(.vertical,compact ? 12:16)
                        }
                        .studioPanel().padding(.horizontal,20).padding(.bottom,16)
                    }.frame(maxWidth:1320).frame(maxWidth:.infinity)
                }
            } else if let message=loadError {
                ContentUnavailableView("无法读取快捷模板",systemImage:"exclamationmark.triangle",description:Text(message))
            } else { ProgressView() }
        }
        .background(accent.worktop)
        .onAppear { if catalog==nil {load()} }
        .onChange(of:model.workspaceIdentity) { _,_ in
            setting=nil;preview=nil;showHistory=false;catalog=nil;load()
        }
        .onChange(of:input) { _,_ in if !running {lastColumns=nil} }
        .onChange(of:model.isRunningQuick) { was,now in
            if was && !now,let result=model.quickRunResult {
                lastColumns=result.complete ? 12:0
                lastStatus=result.message
                if !result.complete {wellView=false}
            }
        }
        .sheet(item:$setting) { draft in
            QuickSettingsView(model:model,draft:draft) { updated in
                guard !busy,var folder=catalog else {throw ControlError.invalid("设备忙，请稍后再保存模板")}
                var item=updated
                if item.id != draft.id && item.name==draft.name {
                    item.name=folder.copyName(for:draft.name)
                }
                try folder.save(item,to:url)
                catalog=folder;choose(item);setting=nil
            }.studioTheme(accent)
        }
        .sheet(item:$preview) { p in QuickPlanView(program:p).studioTheme(accent) }
        .sheet(isPresented:$showHistory) { QuickHistoryView(directory:model.dataDirectory.appendingPathComponent("runs")).studioTheme(accent) }
    }

    private func load(){
        do {
            var list=try QuickCatalog.load(url,workspace:model.workspace)
            if model.workspaceLoadedSafely && !FileManager.default.fileExists(atPath:url.path) {
                try list.save(list.current,to:url)
            }
            catalog=list;choose(list.current);loadError=nil
        } catch {loadError=error.localizedDescription+"\n"+url.path}
    }
    private func choose(_ t:QuickRecipe){
        catalog?.currentID=t.id;input=t.defaults
        advanced=false;wellView=false;lastColumns=nil
    }
    private func header(_ t:QuickRecipe)->some View {
        HStack(spacing:14) {
            Menu {
                ForEach(catalog?.templates ?? []) { item in
                    Button {
                        if !busy { choose(item) }
                    } label:{
                        if t.id==item.id { Label(item.name,systemImage:"checkmark") }
                        else { Text(item.name) }
                    }
                }
            } label:{
                HStack(spacing:9) {
                    Text(t.name).font(StudioTypography.pageTitle).lineLimit(1).truncationMode(.middle).frame(maxWidth:360,alignment:.leading)
                    Image(systemName:"chevron.down").font(.system(size:14,weight:.semibold)).foregroundStyle(accent.ink)
                }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(busy)
                .help("切换快捷模板")
            Divider().frame(height:18)
            Label(QuickRecipe.tableName(model.workspace.worktable(t.tableID))+"  ·  20 µL",systemImage:"square.grid.2x2")
                .font(StudioTypography.body).foregroundStyle(accent.secondary).lineLimit(1)
            Spacer(minLength:4)
            Button { showHistory=true } label:{ Label("运行记录",systemImage:"clock.arrow.circlepath") }
                .buttonStyle(StudioButtonStyle()).disabled(busy)
            Button { setting=t } label:{ Label("模板设置",systemImage:"slider.horizontal.3") }
                .buttonStyle(StudioButtonStyle()).disabled(busy || !model.workspaceLoadedSafely)
        }
    }

    private func parameters(_ t:QuickRecipe,spacing:CGFloat)->some View {
        VStack(alignment:.leading,spacing:spacing) {
            HStack {
                Text("本次参数").font(StudioTypography.paneTitle)
                Spacer()
                Button("恢复默认"){input=t.defaults;advanced=false;lastColumns=nil}.buttonStyle(.borderless)
            }
            HStack(alignment:.top,spacing:14) {
                QuickNumber(title:t.kind.amountLabel,text:$input.volume,unit:"µL",rule:QuickInput.doseRule,increment:0.5,editable:t.allowVolume)
                QuickNumber(title:t.kind.countLabel,text:$input.cycles,unit:"次",rule:QuickInput.countRule(t.kind),increment:1,editable:t.allowCycles)
            }
            if input.mixing {
                VStack(alignment:.leading,spacing:7) {
                    HStack{
                        Text("混匀速度").font(StudioTypography.row)
                        Spacer()
                        if t.isStrip { Text("混匀量 \(t.mixVolume) µL · 0 次可跳过").font(StudioTypography.metadata).foregroundStyle(.secondary) }
                    }
                    HStack(spacing:3) {
                        ForEach(QuickSpeed.allCases,id:\.self){ speed in
                            Button {input.speed=speed} label:{
                                HStack(spacing:5) {
                                    if speed==input.speed {
                                        Image(systemName:"checkmark").font(.system(size:10,weight:.bold)).accessibilityHidden(true)
                                    }
                                    Text(speed.rawValue)
                                }.frame(maxWidth:.infinity).frame(height:32)
                            }.buttonStyle(StudioChoiceStyle(selected:speed==input.speed))
                                .accessibilityLabel(speed.rawValue+"混匀")
                                .accessibilityAddTraits(speed==input.speed ? .isSelected:[])
                        }
                    }.padding(3).background(accent.canvas.opacity(0.72),in:RoundedRectangle(cornerRadius:12))
                }
                HStack {
                    Text("混匀后吹样").font(StudioTypography.row)
                    Spacer()
                    Text(input.blow ? "1 µL" : "关闭").foregroundStyle(.secondary)
                    Toggle("混匀后吹样",isOn:$input.blow).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if input.blow {
                    DisclosureGroup(isExpanded:$advanced) {
                        HStack(spacing:16) {
                            QuickSmallNumber(label:"吹样前上抬",value:$input.lift,unit:"mm",rule:.decimal(min:0))
                            QuickSmallNumber(label:"吹样前等待",value:$input.wait,unit:"秒",rule:.decimal(min:0,max:DeferredBlowout.maximumWait))
                        }.padding(.top,5)
                        Text("到位后开始等待。上抬为 0 时原位等待。").font(StudioTypography.metadata).foregroundStyle(.secondary)
                    } label:{
                        HStack {
                            Text("更多参数")
                            Spacer()
                            if !advanced && (Double(input.lift) != 0 || Double(input.wait) != 0) {
                                Text("\(input.lift) mm · \(input.wait) 秒").monospacedDigit()
                            }
                        }.foregroundStyle(accent.ink)
                    }
                }
            } else if t.isStrip {
                Label("只分液，跳过混匀及其吹样。",systemImage:"info.circle").foregroundStyle(.secondary)
            }
            Divider()
            if t.isStrip {
                quantity("每管分出量",input.dose.map{formatNumber($0*12)+" µL"} ?? "—")
                quantity("全板分液量",input.dose.map{formatNumber($0*96)+" µL"} ?? "—")
                Text("按 96 孔计算，未计余量和损耗。").font(StudioTypography.metadata).foregroundStyle(.secondary)
            } else {
                quantity("处理范围","96 孔 · 原位混匀")
                Text("混匀量指每次吸排的体积。").font(StudioTypography.metadata).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).disabled(busy)
    }
    private func quantity(_ label:String,_ value:String)->some View {
        HStack {
            Text(label).foregroundStyle(accent.secondary)
            Spacer()
            Text(value).font(.system(size:16,weight:.semibold)).monospacedDigit()
        }
    }
    private func completed(_ t:QuickRecipe)->Int {
        guard model.progress<1 else {return 12}
        if !t.isStrip {return 0}
        return max(0,min(11,Int((model.progress*12+0.000001).rounded(.down))))
    }
    private func diagrams(_ t:QuickRecipe,extra:CGFloat)->some View {
        let done=running ? completed(t):lastColumns ?? 0
        let current:Int? = running && done<12 ? (t.isStrip ? min(12,model.currentIndex / (input.mixing ? 5:4)+1):0):nil
        return VStack(spacing:14+extra/14) {
            HStack(spacing:8) {
                Picker("视图",selection:$wellView) {
                    Text("台面摆放").tag(false)
                    Text(t.isStrip ? "分装预览":"混匀预览").tag(true)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
                Spacer()
                Button {prepare(false)} label:{ Label("查看程序",systemImage:"list.bullet") }
                    .buttonStyle(.borderless).disabled(busy)
            }
            if wellView {
                QuickWellMap(source:t.sourceSlot,target:t.target,column:t.column,completed:done,active:current,extra:extra)
            } else {
                QuickDeckMap(plates:t.plates(in:model.workspace),tips:t.tips,source:t.sourceSlot,target:t.target,unload:t.unload,column:t.column,compact:false,extra:extra)
            }
            VStack(spacing:5) {
                Text(t.route).font(.system(size:14,weight:.semibold)).foregroundStyle(accent.ink)
                Text(t.isStrip ? "T\(t.tips) 满盒取头（12 → 1） · T\(t.unload) 空盒卸头（1 → 12）" : "T\(t.tips) 整盒取头 · T\(t.unload) 空盒卸头")
                    .font(StudioTypography.metadata).foregroundStyle(accent.secondary)
                if !t.note.isEmpty {Text(t.note).font(StudioTypography.row).fixedSize(horizontal:false,vertical:true)}
            }.multilineTextAlignment(.center).textSelection(.enabled)
        }
    }

    private func problem(_ t:QuickRecipe)->String? {
        guard model.workspaceLoadedSafely else {return "工作区加载失败，请检查原工作区"}
        do {try t.validate(in:model.workspace,input:input);return nil}
        catch {return error.localizedDescription}
    }
    private func actionBar(_ t:QuickRecipe)->some View {
        let issue=running ? nil:problem(t)
        return HStack(spacing:14) {
            Image(systemName:issue != nil ? "exclamationmark.triangle" : running ? "waveform.path.ecg":"square.grid.3x3")
                .font(.system(size:21)).foregroundStyle(issue != nil ? Color.red:accent.ink)
            VStack(alignment:.leading,spacing:4){
                if running {
                    Text("\(model.phase) · 第 \(model.currentIndex+1) / \(model.runningStepCount) 步").fontWeight(.semibold)
                    if let step=model.activeCompiled?.step {
                        Text("\(step.name) · \(step.detail)  \(step.displayDose)").font(StudioTypography.metadata)
                    }
                } else if let issue { Text(issue).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
                else {
                    Text(lastColumns==nil ? "整板 · 96 孔" : lastStatus).fontWeight(.semibold)
                        .foregroundStyle(lastColumns==0 ? Color.red:Style.ink).fixedSize(horizontal:false,vertical:true)
                    Text("每孔 \(input.volume) µL · "+(input.mixing ? "\(input.speed.rawValue)混匀 \(input.cycles) 次 · "+(input.blow ? "吹样 1 µL":"不吹样") : "不混匀"))
                        .lineLimit(1).font(StudioTypography.metadata).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength:0)
            if running {
                ProgressView(value:model.progress).frame(width:135)
                Button(model.paused ? "继续":"暂停后续动作") {model.togglePause()}.buttonStyle(StudioButtonStyle()).disabled(model.isStopping)
                Button(role:.destructive){model.stop()} label:{Label("停止",systemImage:"stop.fill")}.buttonStyle(StudioButtonStyle()).disabled(model.isStopping)
            } else {
                if busy {Text("工作站忙").foregroundStyle(.secondary)}
                Button {prepare(true)} label:{
                    Label(hardware ? "生成并实机运行":"生成并模拟运行",systemImage:"play.fill").frame(minWidth:132)
                }.buttonStyle(StudioButtonStyle(primary:true)).disabled(busy || issue != nil)
            }
        }.frame(minHeight:40)
    }
    private func prepare(_ launch:Bool){
        guard !busy,let t=recipe else {return}
        do {
            let plan=try t.plan(in:model.workspace,input:input)
            if launch {
                model.startQuickRun(plan.program,metadata:plan.metadata)
                if model.isRunningQuick {wellView=true;lastColumns=nil}
            } else {
                try plan.check(model.compiler)
                preview=plan.program
            }
        } catch {model.error=error.localizedDescription}
    }
}

struct QuickSmallNumber:View {
    let label:String
    @Binding var value:String
    let unit:String
    let rule:NumericRule
    var body:some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).font(StudioTypography.row)
            HStack(spacing:5) {
                ValidatedNumericField(label,text:$value,rule:rule)
                Text(unit).font(StudioTypography.metadata).foregroundStyle(.secondary)
            }
        }
    }
}

struct QuickNumber:View {
    let title:String
    @Binding var text:String
    let unit:String
    let rule:NumericRule
    let increment:Double
    let editable:Bool
    @Environment(\.studioAccent) private var accent
    private func change(_ sign:Double)->some View {
        let next=((rule.value(text) ?? 0)+sign*increment)
        let label=(sign>0 ? "增加":"减少")+title
        return Button {text=formatNumber(next)} label:{
            Image(systemName:sign>0 ? "plus":"minus").frame(width:30,height:36).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent.ink)
            .accessibilityLabel(label).disabled(!rule.isValid(formatNumber(next)))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:7){
            Text(title).font(StudioTypography.row)
            HStack(spacing:4){
                if editable {change(-1);Divider().frame(height:22)}
                TextField(title,text:$text).textFieldStyle(.plain).font(.system(size:18,weight:.semibold)).monospacedDigit()
                    .multilineTextAlignment(.center).disabled(!editable).accessibilityLabel(title)
                Text(unit).font(StudioTypography.metadata).foregroundStyle(.secondary).padding(.trailing,4)
                if editable {Divider().frame(height:22);change(1)}
                else {Image(systemName:"lock.fill").foregroundStyle(.secondary).padding(.trailing,10)}
            }.frame(height:40).background(accent.canvas,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(rule.isValid(text) ? accent.ink.opacity(0.3):Color.red).allowsHitTesting(false))
        }.frame(maxWidth:.infinity)
    }
}
