import Foundation

// These templates are independent of the program library. Only the deck reference
// and the editable defaults are stored. Coordinates always come from Workspace.
enum QuickKind:String,Codable,CaseIterable {
    case strip, mix
    var title:String { self == .strip ? "Master Mix 分装" : "96 孔板混匀" }
    var amountLabel:String { self == .strip ? "每孔分液量" : "每孔混匀量" }
    var countLabel:String { self == .strip ? "分液后混匀" : "混匀次数" }
    var roles:[QuickRole] { self == .strip ? [.tips,.source,.target,.unload] : [.tips,.target,.unload] }
}

enum QuickRole:String,CaseIterable {
    case tips="新枪头", source="8 联排", target="目标板", unload="卸头位"
    var rack:Bool { self == .tips || self == .unload }
    func accepts(_ plate:JSONObject)->Bool {
        let material=plate.object("Material")
        let name=material.text("Name").trimmingCharacters(in:.whitespacesAndNewlines)
        let tip=["tip","枪头","吸头"].contains { name.localizedCaseInsensitiveContains($0) }
        guard !name.isEmpty,material.integer("HoleRow")==8,material.integer("HoleColum")==12,
              material.number("XSpacing")>0,material.number("YSpacing")>0,
              plate.number("ZPos")>0 else { return false }
        return rack == tip
    }
}

enum QuickSpeed:String,Codable,CaseIterable {
    case slow="缓慢",medium="中等",fast="快速"
}
struct QuickGears:Codable,Equatable {
    var aspirate:Int
    var dispense:Int
    init(_ gear:Int){aspirate=gear;dispense=gear}
    var valid:Bool { (1...10).contains(aspirate) && (1...10).contains(dispense) }
}

struct QuickInput:Codable,Equatable {
    var volume="3"
    var cycles="3"
    var speed=QuickSpeed.medium
    var blow=true
    var lift="0"
    var wait="0"

    static let doseRule=NumericRule.decimal(min:0.001,max:20)
    static func countRule(_ kind:QuickKind)->NumericRule { .integer(min:kind == .strip ? 0:1,max:255) }
    var mixing:Bool { exactIntegerValue(cycles) != 0 }
    var useBlow:Bool { mixing && blow }
    static func decimal(_ input:String, rule:NumericRule) -> Double? {
        guard let v=rule.value(input),v.isFinite,abs(v)<=1e6,
              (v*1000).rounded()/1000==v else { return nil }
        return v
    }
    var dose:Double? { Self.decimal(volume,rule:Self.doseRule) }
    func problem(_ k:QuickKind)->String? {
        guard let dose else { return "\(k.amountLabel)须大于 0 且不超过 20 µL，最多三位小数" }
        if k == .strip && dose*12>200 { return "每管需分出 \(formatNumber(dose*12)) µL，超过 200 µL" }
        guard Self.countRule(k).intValue(cycles) != nil else { return "混匀次数须为 \(k == .strip ? 0:1)–255 的整数" }
        if useBlow {
            guard Self.decimal(lift,rule:.decimal(min:0)) != nil else { return "吹样前上抬须为非负数，最多三位小数" }
            guard Self.decimal(wait,rule:.decimal(min:0,max:DeferredBlowout.maximumWait)) != nil else { return "吹样前等待须为 0–65.535 秒，最多三位小数" }
        }
        return nil
    }
}

struct QuickRecipe:Codable,Identifiable,Equatable {
    var id=UUID()
    var name:String
    var kind:QuickKind
    var tableID:Int
    var tips=0,source=0,target=0,unload=0,column=1
    var note=""
    var deckStamp=""
    var defaults=QuickInput()
    var allowVolume=true,allowCycles=true
    var mixVolume="6"
    var slow=QuickGears(2),medium=QuickGears(4),fast=QuickGears(9)
    var aspirate=5,dispense=1
    var liquidID=1
    var isStrip:Bool { kind == .strip }
    var sourceSlot:Int? { isStrip ? source:nil }

    subscript(role:QuickRole)->Int {
        get { switch role {case .tips:return tips;case .source:return source;case .target:return target;case .unload:return unload} }
        set { switch role {case .tips:tips=newValue;case .source:source=newValue;case .target:target=newValue;case .unload:unload=newValue} }
    }
    subscript(speed:QuickSpeed)->QuickGears {
        get { switch speed {case .slow:return slow;case .medium:return medium;case .fast:return fast} }
        set { switch speed {case .slow:slow=newValue;case .medium:medium=newValue;case .fast:fast=newValue} }
    }
    static func tables(in workspace:Workspace)->[JSONObject] {
        (workspace.tables["WorkTable"] as? [JSONObject] ?? []).filter {
            $0.integer("Model")==1 && (try? workspace.resolvedTableHeadRange($0.integer("id")))==20
        }
    }
    static func tableName(_ t:JSONObject)->String {
        t.text("NickName",t.text("MatrixName","未命名"))+" · #"+t.text("id","—")
    }
    func plates(in w:Workspace)->[JSONObject] {
        w.worktable(tableID).array("WorkTablets").sorted { $0.integer("Number")<$1.integer("Number") }
    }
    func stamp(in w:Workspace)throws->String {
        let list=plates(in:w)
        return try fingerprint(["id":tableID,"count":list.count,"roles":kind.roles.map { role in
            list.first { $0.integer("Number")==self[role] } ?? [:]
        }] as JSONObject)
    }
    mutating func selectTable(_ id:Int,in w:Workspace) {
        tableID=id
        let list=plates(in:w)
        func candidate(_ role:QuickRole,_ number:Int)->Int {
            list.contains { $0.integer("Number")==number && role.accepts($0) } ? number:0
        }
        tips=candidate(.tips,1)
        unload=candidate(.unload,5)
        source=isStrip ? candidate(.source,3):0
        target=candidate(.target,6)
        deckStamp=""
    }
    static func seed(_ kind:QuickKind,in w:Workspace)->Self {
        let list=tables(in:w)
        let standard=list.filter { $0.text("NickName")=="20-split" }
        let preferred=standard.first ?? list.first
        var t=Self(name:kind.title,kind:kind,tableID:0)
        if kind == .mix { t.defaults.volume="6" }
        t.selectTable(preferred?.integer("id") ?? 0,in:w)
        // Only auto-bind the known layout. A different table or an unfamiliar
        // consumable must be reviewed once in template settings.
        let plates=t.plates(in:w)
        func material(_ slot:Int)->String {
            plates.first{$0.integer("Number")==slot}?.object("Material").text("Name") ?? ""
        }
        if standard.count==1,t.tips==1,t.unload==5,t.target==6,material(6).contains("板"),
           kind == .mix || (t.source==3 && material(3).contains("管")) {
            t.deckStamp=(try? t.stamp(in:w)) ?? ""
        }
        return t
    }
    var route:String {
        isStrip ? "T\(source) 第 \(column) 列（A\(column)–H\(column)） → T\(target) 整板" : "T\(target) · A1–H12 整板原位混匀"
    }
    func validate(in w:Workspace,input:QuickInput,checkStamp:Bool=true)throws {
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw ControlError.invalid("请输入模板名称")}
        guard (try? w.resolvedTableHeadRange(tableID))==20 else {throw ControlError.invalid("请在模板设置中选择有效的 20 µL 板位组合")}
        let list=plates(in:w)
        guard w.worktable(tableID).array("WorkTablets").enumerated().allSatisfy({$0.element.integer("Number")==$0.offset+1}) else {
            throw ControlError.invalid("请在「位置 / 底板」检查板位编号和顺序")
        }
        var used=Set<Int>()
        for role in kind.roles {
            let number=self[role]
            guard number>0,let plate=list.first(where:{$0.integer("Number")==number}),role.accepts(plate) else {
                throw ControlError.invalid("请为\(role.rawValue)选择已配置的 8 × 12 \(role.rack ? "枪头盒":"板位")")
            }
            guard used.insert(number).inserted else {throw ControlError.invalid("T\(number) 重复使用，请为每种用途选择不同板位")}
        }
        if checkStamp {
            guard !deckStamp.isEmpty else {throw ControlError.invalid("请先在模板设置中核对板位与耗材并保存")}
            let now=try stamp(in:w)
            guard deckStamp==now else {throw ControlError.invalid("板位或耗材已经变化，请打开模板设置核对并保存")}
        }
        guard !isStrip || (1...12).contains(column) else {throw ControlError.invalid("八联排列号应为 1–12")}
        guard slow.valid,medium.valid,fast.valid,(1...10).contains(aspirate),(1...10).contains(dispense) else {throw ControlError.invalid("移液和混匀速度档应为 1–10")}
        guard (w.tables["LiquidParameters"] as? [JSONObject] ?? []).filter({$0.integer("liquid_id")==liquidID}).count==1 else {throw ControlError.invalid("请在模板中选择有效的液体")}
        if let issue=input.problem(kind) {throw ControlError.invalid(issue)}
        if isStrip && input.mixing && QuickInput.decimal(mixVolume,rule:QuickInput.doseRule)==nil {
            throw ControlError.invalid("模板混匀量须大于 0 且不超过 20 µL，最多三位小数")
        }
    }
    func plan(in w:Workspace,input draft:QuickInput)throws->QuickPlan {
        var input=draft
        if !allowVolume { input.volume=defaults.volume }
        if !allowCycles { input.cycles=defaults.cycles }
        try validate(in:w,input:input)
        guard let count=QuickInput.countRule(kind).intValue(input.cycles) else {throw ControlError.invalid("混匀次数无效")}
        let gears=self[input.speed]
        let liquid=(w.tables["LiquidParameters"] as? [JSONObject])?.first { $0.integer("liquid_id")==liquidID }?.text("liquid_type") ?? ""
        var program=Program.blank(name:"快捷 · "+name,range:20,table:tableID)
        program.origin="快捷运行"
        program.motionSpeeds=try w.checkedDefaultMotionSpeeds()
        var steps=[Step]()
        // The controller takes a rectangular starting address. Only the loaded
        // tips act. With one column, pick from right to left, discharge left to right.
        func append(_ event:Int,_ slot:Int,_ col:Int) {
            var step=Step.blank(event)
            var raw=WellAddress.set(step.raw,row:0,column:col,rows:8,columns:12)
            raw["plate_number"]=slot
            raw["solution_id"]=program.id
            raw["liquid_id"]=liquidID;raw["liquid_type"]=liquid
            if event==3 || event==4 {
                raw["dose"]=input.volume
                raw["speed"]=event==3 ? aspirate:dispense
            } else if event==5 {
                raw["dose"]=isStrip ? mixVolume:input.volume
                raw["mix_times"]=count
                raw["mix_imb_speed"]=gears.aspirate
                raw["mix_trap_speed"]=gears.dispense
                if input.useBlow {
                    var aux=[JSONObject]()
                    Step.addAuxiliary(4,to:&aux,range:20)
                    aux[0][DeferredBlowout.liftKey]=input.lift
                    aux[0][DeferredBlowout.waitKey]=input.wait
                    raw["auxiliary_functions"]=aux
                }
            }
            step.raw=raw;step.sourceIndex=steps.count
            steps.append(step)
        }
        for c in 0..<(isStrip ? 12:1) {
            append(1,tips,isStrip ? 11-c:0)
            if isStrip { append(3,source,column-1);append(4,target,c) }
            if count>0 { append(5,target,c) }
            append(2,unload,c)
        }
        program.steps=steps
        if !input.useBlow {input.blow=false;input.wait="0";input.lift="0"}
        let metadata:JSONObject=["template":try jsonObject(JSONEncoder().encode(self)),
                                 "parameters":try jsonObject(JSONEncoder().encode(input)),
                                 "route":route,"table":Self.tableName(w.worktable(tableID)),
                                 "columnsPerPass":isStrip ? 1:12]
        return QuickPlan(program:program,metadata:metadata)
    }
}

struct QuickPlan {
    let program:Program
    let metadata:JSONObject
    func check(_ compiler:Compiler)throws {
        let issues=compiler.workspace.preflight(program)
        guard issues.isEmpty else {throw ControlError.invalid(issues.joined(separator:"，"))}
        _=try compiler.compile(program)
    }
}

struct QuickCatalog:Codable {
    var templates:[QuickRecipe]
    var currentID:UUID
    var current:QuickRecipe {templates.first{$0.id==currentID} ?? templates[0]}
    static func builtins(_ w:Workspace)->Self {
        let list=QuickKind.allCases.map {QuickRecipe.seed($0,in:w)}
        return Self(templates:list,currentID:list[0].id)
    }
    static func load(_ url:URL,workspace:Workspace)throws->Self {
        guard FileManager.default.fileExists(atPath:url.path) else {return builtins(workspace)}
        let decoded=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        guard !decoded.templates.isEmpty,Set(decoded.templates.map(\.id)).count==decoded.templates.count,
              decoded.templates.contains(where:{$0.id==decoded.currentID}) else {throw ControlError.invalid("快捷模板文件无效")}
        return decoded
    }
    func copyName(for name:String)->String {
        let base=name+" · 副本"
        var n=1
        let names=Set(templates.map(\.name))
        while names.contains(n==1 ? base:base+" \(n)") { n+=1 }
        return n==1 ? base:base+" \(n)"
    }
    mutating func save(_ recipe:QuickRecipe,to url:URL) throws {
        var copy=self
        guard !templates.contains(where:{$0.id != recipe.id && $0.name==recipe.name}) else {throw ControlError.invalid("已有同名模板，请换一个名称")}
        if let i=copy.templates.firstIndex(where:{$0.id==recipe.id}) {copy.templates[i]=recipe}
        else {copy.templates.append(recipe)}
        copy.currentID=recipe.id
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try encoder.encode(copy).write(to:url,options:.atomic)
        self=copy
    }
}
