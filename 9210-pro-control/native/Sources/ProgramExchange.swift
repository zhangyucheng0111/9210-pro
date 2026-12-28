import Foundation

/// A program export carries only the selected programs, their folders and their
/// board combinations. Liquid calibration and global device settings stay local.
extension Workspace {
    private static let programArchiveFormat="9210-mac-programs-v1"

    func exportPrograms(_ ids:Set<String>) throws -> Data {
        let selected=programs.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { throw ControlError.invalid("请先选择要导出的程序") }

        var worktables:[JSONObject]=[]
        var seenTables=Set<Int>()
        for program in selected where seenTables.insert(program.worktableID).inserted {
            var table=worktable(program.worktableID)
            guard table.integer("Model")==1 else { throw ControlError.invalid("「\(program.name)」的板位组合不存在") }
            if table["_macHeadRange"]==nil { table["_macHeadRange"]=(try? resolvedTableHeadRange(program.worktableID)) ?? 0 }
            worktables.append(table)
        }
        let selectedIDs=Set(selected.map(\.id))
        let assignments=programFolderAssignments.filter { selectedIDs.contains($0.key) }
        let folders=try Self.archiveFolders(programFolders,referenced:Set(assignments.values))
        return try jsonData([
            "format":Self.programArchiveFormat,
            "programs":selected.map(\.saved),
            "programFolders":folders.map(\.saved),
            "programFolderAssignments":assignments,
            "worktables":worktables
        ])
    }

    struct ProgramImport {
        let ids:[String]
        let addedTableNames:[String]
    }

    /// Apply the whole archive together after all references are resolved.
    mutating func importPrograms(_ data:Data) throws -> ProgramImport {
        guard let archive=try jsonObject(data) as? JSONObject,
              archive["format"] as? String==Self.programArchiveFormat,
              let entries=archive["programs"] as? [JSONObject],!entries.isEmpty,
              let worktables=archive["worktables"] as? [JSONObject],
              let folders=archive["programFolders"] as? [JSONObject],
              let assignments=archive["programFolderAssignments"] as? [String:String] else {
            throw ControlError.invalid("请选择从「导出所选程序」生成的 9210 程序 JSON")
        }

        var sourceIDs=Set<String>()
        let incoming=try entries.map { entry -> Program in
            guard let id=entry["id"] as? String,!id.isEmpty,sourceIDs.insert(id).inserted,
                  entry["name"] is String,entry["raw"] is JSONObject,
                  entry.integer("worktableID")>0,[20,1000].contains(entry.integer("range")),
                  let steps=entry["steps"] as? [JSONObject],steps.count<=10000,
                  steps.allSatisfy({ $0["raw"] is JSONObject }) else {
                throw ControlError.invalid("导出文件内有无效的程序或步骤")
            }
            return Program.restore(entry)
        }

        var result=self
        var availableTables:[Int:JSONObject]=[:]
        for table in worktables {
            let id=table.integer("id")
            guard id>0,table.integer("Model")==1,[0,20,1000].contains(table.integer("_macHeadRange",-1)),
                  let plates=table["WorkTablets"] as? [JSONObject],!plates.isEmpty,plates.count<=48,
                  plates.enumerated().allSatisfy({ $0.element.integer("Number")==$0.offset+1 }),
                  availableTables.updateValue(table,forKey:id)==nil else {
                throw ControlError.invalid("导出文件内有无效或重复的板位组合")
            }
        }
        var tableIDs:[Int:Int]=[:]
        var addedTableNames:[String]=[]
        for program in incoming where tableIDs[program.worktableID]==nil {
            let id=program.worktableID
            guard let table=availableTables[id] else { throw ControlError.invalid("「\(program.name)」缺少板位组合") }
            let match=try result.importProgramTable(table)
            tableIDs[id]=match.id
            if let name=match.addedName { addedTableNames.append(name) }
        }

        guard assignments.keys.allSatisfy(sourceIDs.contains) else {
            throw ControlError.invalid("导出文件内有无效的程序文件夹引用")
        }
        let folderIDs=try result.importProgramFolders(folders,referenced:Set(assignments.values))

        var importedIDs:[String]=[]
        var names=Set(result.programs.map { $0.name.lowercased() })
        let defaultSpeeds=result.defaultMotionSpeeds
        for var program in incoming {
            let originalID=program.id
            guard let tableID=tableIDs[program.worktableID] else { throw ControlError.invalid("无法导入板位组合") }
            let base=program.name.trimmingCharacters(in:.whitespacesAndNewlines)
            program.name=Self.availableImportName(base.isEmpty ? "未命名程序" : base,used:&names)
            program.id=UUID().uuidString
            program.steps=program.steps.map { $0.copied() }
            program.worktableID=tableID
            program.raw["solutionId"]=program.id
            program.raw["name"]=program.name
            program.raw["worktable_id"]=tableID
            program.raw["range"]=program.range
            program.orderConfirmed=false
            program.origin="Mac 程序导入"
            for (type,value) in defaultSpeeds where program.motionSpeeds[type]==nil { program.motionSpeeds[type]=value }
            result.programs.append(program)
            if let folder=assignments[originalID] { result.programFolderAssignments[program.id]=folderIDs[folder] }
            importedIDs.append(program.id)
        }
        self=result
        return ProgramImport(ids:importedIDs,addedTableNames:addedTableNames)
    }

    /// A parent must itself be a root. This also excludes cycles and third levels,
    /// regardless of the order of rows in the archive.
    private static func archiveFolders(_ folders:[ProgramFolder],referenced:Set<String>) throws -> [ProgramFolder] {
        let roots=Set(folders.filter { $0.parentID==nil }.map(\.id))
        let names=folders.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        guard !zip(names,names.dropFirst()).contains(where:{ $0.localizedCaseInsensitiveCompare($1) == .orderedSame }) else {
            throw ControlError.invalid("程序文件夹名称重复")
        }
        var ids=Set<String>(),required=referenced
        for folder in folders {
            guard !folder.id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,ids.insert(folder.id).inserted,
                  !folder.name.isEmpty,folder.name.count<=80 else {
                throw ControlError.invalid("程序文件夹的名称或编号无效或重复")
            }
            if let parent=folder.parentID {
                guard roots.contains(parent) else { throw ControlError.invalid("母文件夹不存在或层级无效，仅支持两层文件夹") }
                if referenced.contains(folder.id) { required.insert(parent) }
            }
        }
        guard required.isSubset(of:ids) else { throw ControlError.invalid("程序引用的文件夹不存在") }
        return folders.filter { required.contains($0.id) }
    }

    private mutating func importProgramFolders(_ rows:[JSONObject],referenced:Set<String>) throws -> [String:String] {
        let source=try rows.map { row -> ProgramFolder in
            guard let id=row["id"] as? String,let name=row["name"] as? String,
                  row["parentID"]==nil || row["parentID"] is String else {
                throw ControlError.invalid("导出文件内有无效的程序文件夹")
            }
            return ProgramFolder(id:id,name:ProgramFolder.cleanName(name),parentID:row["parentID"] as? String)
        }
        let folders=try Self.archiveFolders(source,referenced:referenced)
        var mapped=[String:String]()
        // Reserve incoming names too: a generated copy must never absorb another
        // folder named e.g. “样品 · 导入” later in the same archive.
        var reserved=(programFolders+folders).map(\.name)
        for folder in folders.filter({ $0.parentID==nil }) + folders.filter({ $0.parentID != nil }) {
            let parentID=folder.parentID.flatMap { mapped[$0] }
            guard folder.parentID==nil || parentID != nil else { throw ControlError.invalid("无法导入母文件夹") }
            var name=folder.name
            if let existing=programFolders.first(where:{ $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                if existing.parentID==parentID {
                    mapped[folder.id]=existing.id
                    continue
                }
                var suffix=1
                repeat {
                    let tail=Self.importSuffix(suffix)
                    name=ProgramFolder.cleanName(String(folder.name.prefix(80-tail.count))+tail)
                    suffix+=1
                } while reserved.contains(where:{ $0.localizedCaseInsensitiveCompare(name) == .orderedSame })
                reserved.append(name)
            }
            mapped[folder.id]=try createProgramFolder(name,parentID:parentID)
        }
        return mapped
    }

    private mutating func importProgramTable(_ table:JSONObject) throws -> (id:Int,addedName:String?) {
        func definition(_ row:JSONObject)->JSONObject {
            row.filter { !["id","NickName","MatrixName"].contains($0.key) }
        }
        let signature=try fingerprint(definition(table))
        var local=tables["WorkTable"] as? [JSONObject] ?? []
        let sourceID=table.integer("id")
        let compatible=try local.filter { try fingerprint(definition($0))==signature }
        if let match=compatible.first(where:{ $0.integer("id")==sourceID }) ?? compatible.first {
            return (match.integer("id"),nil)
        }
        guard let id=nextTableID() else { throw ControlError.invalid("板位组合编号已用尽") }
        var names=Set(local.map { $0.text("NickName",$0.text("MatrixName")).lowercased() })
        let name=Self.availableImportName(table.text("NickName",table.text("MatrixName","板位组合")),used:&names)
        var added=table
        added["id"]=id
        added["NickName"]=name
        added["MatrixName"]=name
        local.append(added)
        tables["WorkTable"]=local
        return (id,name)
    }

    private static func availableImportName(_ name:String,used:inout Set<String>)->String {
        if used.insert(name.lowercased()).inserted { return name }
        var suffix=1
        while true {
            let candidate=name+importSuffix(suffix)
            if used.insert(candidate.lowercased()).inserted { return candidate }
            suffix+=1
        }
    }

    private static func importSuffix(_ number:Int)->String {
        number==1 ? " · 导入" : " · 导入 \(number)"
    }
}
