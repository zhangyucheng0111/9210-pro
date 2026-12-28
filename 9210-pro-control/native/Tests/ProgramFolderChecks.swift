import Foundation

/// Exercise library operations and both JSON formats entirely in memory.
@main struct ProgramFolderChecks {
    private static func fixture() -> Workspace {
        let table: JSONObject = ["id": 1, "Model": 1, "_macHeadRange": 20, "NickName": "Test",
                                 "WorkTablets": [["Number": 1]]]
        let programs = ["p1", "p2", "p3"].map { id in
            Program(id: id, name: id, range: 20, worktableID: 1, steps: [Step.blank(7)],
                    raw: ["solutionId": id, "name": id, "range": 20, "worktable_id": 1])
        }
        return Workspace(tables: ["WorkTable": [table]], programs: programs, source: "synthetic")
    }

    private static func check(_ ok: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try ok() else { throw ControlError.invalid("FAILED: " + message) }
    }

    private static func reject(_ message: String, _ action: () throws -> Void) throws {
        do { try action() }
        catch ControlError.invalid { return }
        throw ControlError.invalid("FAILED (accepted): " + message)
    }

    private static func siblings(_ w: Workspace, _ parent: String?) -> [String] {
        w.programFolders.filter { $0.parentID == parent }.map(\.id)
    }

    private static func edits() throws {
        var w = fixture()
        let baseline = try fingerprint(w.saved)
        let first = try w.createProgramFolder("First")
        let second = try w.createProgramFolder("Second")
        let one = try w.createProgramFolder("  Run   A  ", parentID: first)
        let two = try w.createProgramFolder("Run B", parentID: first)
        let other = try w.createProgramFolder("Other", parentID: second)
        try check(siblings(w, nil) == [first, second] && siblings(w, first) == [one, two], "two levels")
        try check(w.moveProgram("p1", toFolder: one), "assign a child program")
        try check(w.moveProgram("p2", toFolder: first), "assign a direct program")
        try check(w.moveProgram("p3", toFolder: two), "assign another child program")
        let beforeInvalid = try fingerprint(w.saved)
        try reject("duplicate at root") { _ = try w.createProgramFolder("run a") }
        try reject("duplicate under different parent") { _ = try w.createProgramFolder("Run A", parentID: second) }
        try reject("rename across levels") { try w.renameProgramFolder(one, to: "FIRST") }
        try reject("third level") { _ = try w.createProgramFolder("Grandchild", parentID: one) }
        try reject("missing parent") { _ = try w.createProgramFolder("Missing", parentID: "missing") }
        try check(!w.moveProgramFolder(first, toParent: first), "self-parent")
        try check(!w.moveProgramFolder(first, toParent: one), "cycle")
        try check(!w.moveProgramFolder(first, toParent: second), "cannot nest a parent with children")
        try check(!w.moveProgramFolder(one, toParent: other), "cannot nest under a child")
        try check(!w.moveProgramFolder(one, toParent: "missing"), "missing destination")
        try check(!w.reorderProgramFolder(first, relativeTo: other, after: false), "invalid depth via reorder")
        try check(!w.reorderProgramFolder(one, relativeTo: one, after: true), "self drop")
        try check(try fingerprint(w.saved) == beforeInvalid, "failed operations are atomic")

        try check(w.reorderProgramFolder(two, relativeTo: one, after: false), "move before sibling")
        try check(siblings(w, first) == [two, one], "sibling order")
        try check(w.reorderProgramFolder(one, relativeTo: other, after: true), "drop after another parent's child")
        try check(siblings(w, second) == [other, one] && siblings(w, first) == [two], "adopt anchor parent")
        try check(w.reorderProgramFolder(one, relativeTo: second, after: false), "promote by dropping at root")
        try check(siblings(w, nil) == [first, one, second], "root order after promotion")
        try check(w.moveProgramFolder(one, toParent: second), "move root into parent")
        try check(w.moveProgramFolder(one, toParent: nil), "move child to root")
        try check(siblings(w, nil).contains(one), "explicit promotion")
        try check(w.moveProgramFolder(one, toParent: first), "move back")
        try check(w.reorderProgramFolder(second, relativeTo: first, after: false), "reorder whole parents")
        try check(siblings(w, nil) == [second, first] && siblings(w, second) == [other], "children stay with parent")
        try check(w.programFolderAssignments == ["p1": one, "p2": first, "p3": two], "assignments follow folders")
        let saved = w.saved
        let roots = saved.array("programFolders").filter { [first, second].contains($0.text("id")) }
        try check(roots.count == 2 && roots.allSatisfy { $0["parentID"] == nil }, "root JSON stays compatible")
        guard let decoded = try jsonObject(jsonData(saved)) as? JSONObject else {
            throw ControlError.invalid("Invalid workspace JSON")
        }
        let restored = try Workspace.restore(decoded)
        try check(restored.programFolders == w.programFolders, "workspace preserves IDs, hierarchy and order")
        try check(restored.programFolderAssignments == w.programFolderAssignments, "workspace preserves assignments")

        try check(w.removeProgramFolder(one), "remove child")
        try check(w.programFolderAssignments == ["p1": first, "p2": first, "p3": two], "move child programs up")
        try check(w.removeProgramFolder(first), "remove parent")
        try check(w.programFolderAssignments == ["p3": two], "direct programs return to root")
        try check(siblings(w, nil).contains(two) && siblings(w, second) == [other], "promote only affected children")
        try check(w.removeProgramFolder(two) && w.removeProgramFolder(second) && w.removeProgramFolder(other), "clear folders")
        try check(try fingerprint(w.saved) == baseline, "programs, steps, tables and settings unchanged")
    }

    private static func grouping() throws {
        var w = fixture()
        let a = try w.createProgramFolder("A")
        let b = try w.createProgramFolder("B")
        let c = try w.createProgramFolder("C")
        try check(w.moveProgram("p1", toFolder: a) && w.moveProgram("p2", toFolder: b), "group fixture")
        let root = try w.createProgramFolder("Group", including: [a, b])
        try check(w.groupableFolders.map(\.id) == [c], "only ungrouped roots can be grouped")
        try check(siblings(w, root) == [a, b], "group keeps original child order")
        try check(w.programFolderChoices.first { $0.id == a }?.title == "Group / A", "show full path")
        try check(w.moveProgram("p3", toFolder: root), "add a direct program after grouping")
        try check(w.programIDs(inFolder: root) == ["p1", "p2", "p3"] &&
                  w.programIDs(inFolder: a) == ["p1"], "parent selection includes children once")
        let before = try fingerprint(w.saved)
        try reject("partially invalid selection") { _ = try w.createProgramFolder("Nested", including: [c, root]) }
        try reject("subgroup") { _ = try w.createProgramFolder("Nested", parentID: root, including: [c]) }
        try check(try fingerprint(w.saved) == before, "failed grouping leaves all folders in place")
        var copy = fixture()
        let imported = try copy.importPrograms(w.exportPrograms(w.programIDs(inFolder: root)))
        guard let group = copy.programFolders.first(where: { $0.name == "Group" }) else {
            throw ControlError.invalid("FAILED: missing imported parent")
        }
        try check(copy.programIDs(inFolder: group.id) == Set(imported.ids) && imported.ids.count == 3,
                  "import both direct and child programs when children precede their parent")
        try check(copy.programFolders.filter { $0.parentID == group.id }.map(\.name) == ["A", "B"],
                  "import keeps sibling order and excludes empty unrelated folders")
    }

    private static func recovery() throws {
        var raw = fixture().saved
        raw["programFolders"] = [
            ["id": "child", "name": "Child", "parentID": "root"],
            ["id": "root", "name": "Legacy"],
            ["id": "deep", "name": "Deep", "parentID": "child"],
            ["id": "orphan", "name": "Orphan", "parentID": "missing"],
            ["id": "self", "name": "Self", "parentID": "self"],
            ["id": "x", "name": "X", "parentID": "y"],
            ["id": "y", "name": "Y", "parentID": "x"]
        ]
        raw["programFolderAssignments"] = ["p1": "deep", "p2": "child", "p3": "missing"]
        let w = try Workspace.restore(raw)
        try check(siblings(w, "root") == ["child"], "resolve forward parent reference")
        try check(Set(siblings(w, nil)) == ["root", "deep", "orphan", "self", "x", "y"], "clear bad parent links")
        try check(w.programFolderAssignments == ["p1": "deep", "p2": "child"], "keep programs in repaired folders")
        try check(try Workspace.restore(w.saved).programFolders == w.programFolders, "recovery is stable")
    }

    private static func exchange() throws {
        var source = fixture()
        let root = try source.createProgramFolder("Project")
        let child = try source.createProgramFolder("Series", parentID: root)
        let sibling = try source.createProgramFolder("Excluded", parentID: root)
        try check(source.moveProgram("p1", toFolder: child) && source.moveProgram("p2", toFolder: sibling), "export fixture")
        let archive = try source.exportPrograms(["p1"])
        guard let raw = try jsonObject(archive) as? JSONObject else { throw ControlError.invalid("Invalid archive") }
        let folders = raw.array("programFolders")
        try check(Set(folders.map { $0.text("id") }) == [root, child], "include ancestors but not siblings")
        try check(folders.first { $0.text("id") == child }?.text("parentID") == root, "archive includes parent ID")
        try check(raw.array("programs").map { $0.text("id") } == ["p1"], "export only requested program")

        var target = fixture()
        let old = try fingerprint(target.saved)
        var broken = raw
        broken["programFolders"] = folders.filter { $0.text("id") != root }
        try reject("archive missing parent") { _ = try target.importPrograms(jsonData(broken)) }
        try check(try fingerprint(target.saved) == old, "failed import leaves local data untouched")
        let result = try target.importPrograms(archive)
        guard let id = result.ids.first, let assigned = target.programFolderAssignments[id],
              let importedChild = target.programFolders.first(where: { $0.id == assigned }),
              let importedRoot = target.programFolders.first(where: { $0.id == importedChild.parentID }) else {
            throw ControlError.invalid("FAILED: import lost folder hierarchy")
        }
        try check(target.programFolders.count == 2 && importedRoot.name == "Project" && importedRoot.parentID == nil
                  && importedChild.name == "Series", "restore both levels")
        let repeated = try target.importPrograms(archive)
        try check(target.programFolders.count == 2 && repeated.ids.count == 1 &&
                  repeated.ids.allSatisfy { target.programFolderAssignments[$0] == assigned }, "reuse matching path")
        let imported = Set(result.ids + repeated.ids)
        try check(imported.count == 2 && imported.isDisjoint(with: ["p1", "p2", "p3"]), "fresh program IDs")
        for id in imported { _ = target.removeProgram(id, archive: false) }
        _ = target.removeProgramFolder(importedRoot.id)
        _ = target.removeProgramFolder(importedChild.id)
        try check(try fingerprint(target.saved) == old, "import leaves local programs and parameters intact")

        var conflict = fixture()
        let existingRoot = try conflict.createProgramFolder("Series")
        let existingChild = try conflict.createProgramFolder("Project", parentID: existingRoot)
        try check(conflict.moveProgram("p2", toFolder: existingChild), "conflicting local tree")
        let added = try conflict.importPrograms(archive)
        guard let newID = added.ids.first, let newFolder = conflict.programFolderAssignments[newID],
              let newChild = conflict.programFolders.first(where: { $0.id == newFolder }),
              let newRoot = conflict.programFolders.first(where: { $0.id == newChild.parentID }) else {
            throw ControlError.invalid("FAILED: import merged folders at different levels")
        }
        let names = conflict.programFolders.map { $0.name.lowercased() }
        try check(names.count == 4 && Set(names).count == 4, "unique names for both cross-level collisions")
        try check(newChild.id != existingChild && newRoot.id != existingRoot && newRoot.parentID == nil, "new hierarchy")
        try check(siblings(conflict, existingRoot) == [existingChild] && conflict.programFolderAssignments["p2"] == existingChild,
                  "preserve existing hierarchy and assignment")
    }

    static func main() throws {
        try edits()
        try grouping()
        try recovery()
        try exchange()
        print("Program folder checks passed (editing, recovery, archive round trips and collisions)")
    }
}
