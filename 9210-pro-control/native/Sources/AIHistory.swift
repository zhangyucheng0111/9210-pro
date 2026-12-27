import Foundation

/// Persist only the visible transcript. Never serialize providers, requests,
/// raw tool output, program snapshots, or executable edits.
struct AIHistory {
    struct Message:Identifiable,Codable {
        var id=UUID()
        let user:Bool
        let text:String
        var activity=false
    }
    struct Thread:Identifiable,Codable {
        let id:UUID
        var updated=Date()
        let scope:AIContext
        let messages:[Message]
        var options=[String]()
        var programID:String?
        var programName:String?
        var selection:Set<String>?
        var interrupted=false
        var pending=false

        var title:String {
            String((messages.first(where:\.user)?.text ?? "对话").prefix(80)).replacingOccurrences(of:"\n",with:" ")
        }
        func hit(_ term:String)->Message? {
            messages.first { $0.text.localizedStandardContains(term) }
        }
        func matches(_ term:String)->Bool {
            term.isEmpty || programName?.localizedStandardContains(term)==true || hit(term) != nil
        }
        func preview(_ term:String)->String {
            let match=term.isEmpty ? nil : hit(term)
            guard let message=match ?? messages.last(where:{ !$0.activity }) else { return "" }
            // Format before truncation so that the excerpt never splits a Markdown delimiter.
            let text=message.user ? message.text : AIReplyMarkdown(message.text).plain
            if match != nil,let range=text.localizedStandardRange(of:term) {
                let start=text.index(range.lowerBound,offsetBy:-10,limitedBy:text.startIndex) ?? text.startIndex
                return (start==text.startIndex ? "" : "…")+String(text[start...].prefix(90))
            }
            return String(text.prefix(90))
        }
        @MainActor func fits(_ model:AppModel)->Bool {
            switch scope {
            case .library,.chat:return true
            case .program:return programID != nil && programID==model.selection
            case .selection:return programID != nil && programID==model.selection && selection==model.chosenStepIDs
            }
        }
    }
    private let root:URL
    init(directory:URL) { root=directory.appendingPathComponent("AIHistory",isDirectory:true) }
    private func file(_ id:UUID)->URL { root.appendingPathComponent(id.uuidString+".json") }

    func save(_ thread:Thread) throws {
        guard thread.messages.contains(where:\.user) else { return }
        let fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let url=file(thread.id)
        try JSONEncoder().encode(thread).write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    func remove(_ id:UUID) throws { try FileManager.default.removeItem(at:file(id)) }

    func list() throws -> (threads:[Thread],skipped:Int) {
        let fm=FileManager.default
        guard fm.fileExists(atPath:root.path) else { return ([],0) }
        let files=try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        var threads=[Thread](),skipped=0
        for url in files where url.pathExtension=="json" {
            guard let data=try? Data(contentsOf:url),let record=try? JSONDecoder().decode(Thread.self,from:data),
                  url.lastPathComponent==file(record.id).lastPathComponent,
                  Set(record.messages.map(\.id)).count==record.messages.count else { skipped+=1;continue }
            threads.append(record)
        }
        return (threads.sorted { $0.updated > $1.updated },skipped)
    }
}
