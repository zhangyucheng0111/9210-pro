import Foundation
import AppKit

/// Only the running app writes its workspace. Requests contain program archives,
/// never paths for the app to open, device commands or executable content.
struct ProgramRequest: Codable {
    enum Operation:String,Codable { case check, `import`, updateSteps="update-steps" }
    let operation:Operation
    let archive:Data
    var original:Data? = nil
    var deadline:Date = Date().addingTimeInterval(20)
}

extension AppModel {
    func receivePrograms(_ request:ProgramRequest,undoable:Bool=false) throws -> JSONObject {
        guard !manualControlsLocked,!isResetting,!programLibraryLocked else {
            throw ControlError.invalid("工作站正在操作或暂停中，请在结束后重试")
        }
        guard request.deadline > Date() else { throw ControlError.invalid("请求已过期") }
        var next=workspace
        let result=try next.importPrograms(request.archive)
        var changedIDs=result.ids
        if request.operation == .updateSteps {
            // Refuse stale edits, a different table, or a file targeting a namesake.
            guard result.ids.count==1,let imported=next.programs.last,
                  let archive=try jsonObject(request.archive) as? JSONObject,
                  let id=archive.array("programs").first?["id"] as? String,
                  let index=workspace.programs.firstIndex(where:{ $0.id==id }),
                  let original=request.original,let base=try jsonObject(original) as? JSONObject,
                  try fingerprint(base)==fingerprint(jsonObject(workspace.exportPrograms([id]))) else {
                throw ControlError.invalid("原程序、文件夹或板位已变化，请重新导出单个程序")
            }
            let old=workspace.programs[index]
            guard archive.array("programs").first?.text("name")==old.name,
                  imported.worktableID==old.worktableID,imported.range==old.range,
                  next.programFolderAssignments[imported.id]==workspace.programFolderAssignments[id],
                  imported.motionSpeeds==old.motionSpeeds,
                  !imported.steps.isEmpty else {
                throw ControlError.invalid("更新只支持同一程序的非空步骤，不能更换程序名称、量程、速度、文件夹或板位")
            }
            // Keep existing row identities for in-place edits. The normal import
            // path already allocated fresh IDs for inserted or duplicated rows.
            let originals=Set(old.steps.map(\.id))
            var used=Set<String>()
            var steps=imported.steps
            for (i,row) in archive.array("programs")[0].array("steps").enumerated() {
                let rowID=row.text("id")
                if originals.contains(rowID),used.insert(rowID).inserted { steps[i].id=rowID }
            }
            next=workspace
            next.programs[index].steps=steps
            next.programs[index].orderConfirmed=false
            changedIDs=[id]
        }
        let ids=Set(changedIDs)
        let compiler=Compiler(workspace:next,schema:schema)
        let summary=try next.programs.filter { ids.contains($0.id) }.map { p -> JSONObject in
            let actions=try compiler.compile(p)
            return ["id":p.id,"name":p.name,"steps":p.steps.count,"actions":actions.count,
                    "folder":next.programFolders.first(where:{ $0.id==next.programFolderAssignments[p.id] })?.name ?? ""]
        }
        var reply:JSONObject=["ok":true,"operation":request.operation.rawValue,
                              "programs":summary,"addedTables":result.addedTableNames]
        if request.operation != .check {
            guard request.deadline > Date() else { throw ControlError.invalid("请求已过期，未保存") }
            if let backup=try commitProgramImport(next,selecting:changedIDs[0],backup:request.operation == .updateSteps,undoable:undoable) {
                reply["backup"]=backup.lastPathComponent
            }
            notice=request.operation == .updateSteps ? "已更新程序步骤" : "已导入 \(summary.count) 个程序"
        }
        return reply
    }
}

/// An unguessable per-launch Mach port, published only to this user. The lock
/// also prevents two copies serving the same workspace. No network listener.
@MainActor final class LocalProgramImport {
    private static weak var model:AppModel?
    private static var port:CFMessagePort?
    private static var descriptor:Int32 = -1
    private static let limit=16*1024*1024
    private static func marker(_ directory:URL)->URL { directory.appendingPathComponent(".program-import-port") }

    fileprivate static func reply(_ message:Int32,_ payload:CFData?) -> Unmanaged<CFData>? {
        let reply:JSONObject
        do {
            guard message==1,let payload,CFDataGetLength(payload)<=limit,let model else {
                throw ControlError.invalid("无效的本地请求")
            }
            let request=try JSONDecoder().decode(ProgramRequest.self,from:payload as Data)
            reply=try model.receivePrograms(request)
        } catch { reply=["ok":false,"error":error.localizedDescription] }
        guard let data=try? JSONSerialization.data(withJSONObject:reply) else { return nil }
        return Unmanaged.passRetained(data as CFData)
    }

    static func start(_ target:AppModel) throws {
        guard port==nil else { return }
        try FileManager.default.createDirectory(at:target.dataDirectory,withIntermediateDirectories:true)
        let fd=open(marker(target.dataDirectory).path,O_WRONLY|O_CREAT|O_EXLOCK|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else { throw ControlError.invalid("本地导入接口已被占用或不可写") }
        defer { if descriptor != fd { close(fd) } }
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==getuid(),info.st_nlink==1,
              info.st_mode & S_IFMT == S_IFREG,fchmod(fd,0o600)==0 else {
            throw ControlError.invalid("本地导入接口文件权限异常")
        }
        let name="local.9210.import."+UUID().uuidString
        guard let local=CFMessagePortCreateLocal(nil,name as CFString,programPortCallback,nil,nil) else { throw ControlError.invalid("无法创建本地程序导入接口") }
        guard ftruncate(fd,0)==0,name.withCString({write(fd,$0,name.utf8.count)})==name.utf8.count else {
            CFMessagePortInvalidate(local)
            throw ControlError.invalid("无法登记本地程序导入接口")
        }
        model=target
        port=local
        descriptor=fd
        CFMessagePortSetDispatchQueue(local,.main)
    }
    static func stop() {
        if let port { CFMessagePortInvalidate(port) }
        if descriptor>=0 { _=ftruncate(descriptor,0);close(descriptor) }
        port=nil;descriptor = -1;model=nil
    }

    static func client(_ arguments:[String]) -> Int32 {
        let usage="9210ctl [--workspace DIR] check FILE | import FILE | update-steps ORIGINAL FILE"
        do {
            var args=arguments
            var dir=AppModel.defaultDataDirectory
            if args.first=="--workspace",args.count>=2 {
                dir=URL(fileURLWithPath:args[1],isDirectory:true)
                args.removeFirst(2)
            }
            if args==["--help"] { print(usage);return 0 }
            guard let verb=args.first,let op=ProgramRequest.Operation(rawValue:verb),
                  args.count==(op == .updateSteps ? 3 : 2) else { throw ControlError.invalid(usage) }
            func readFile(_ path:String) throws -> Data {
                let url=URL(fileURLWithPath:path)
                let values=try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
                guard values.isRegularFile==true,let size=values.fileSize,size<=limit else {
                    throw ControlError.invalid("请选择大小合适的普通 JSON 文件")
                }
                return try Data(contentsOf:url)
            }
            let request=ProgramRequest(operation:op,archive:try readFile(args.last!),
                                       original:op == .updateSteps ? try readFile(args[1]) : nil)
            let body=try JSONEncoder().encode(request)
            guard body.count<=limit else { throw ControlError.invalid("编码后请求超过 16 MiB，请分批导入") }
            guard let name=try? String(contentsOf:marker(dir),encoding:.utf8),
                  name.hasPrefix("local.9210.import."),let remote=CFMessagePortCreateRemote(nil,name as CFString) else {
                throw ControlError.invalid("请先打开对应工作区的 9210 Pro Control 1.0.8 或更高版本")
            }
            var response:Unmanaged<CFData>?
            let status=CFMessagePortSendRequest(remote,1,body as CFData,3,30,CFRunLoopMode.defaultMode.rawValue,&response)
            guard status==kCFMessagePortSuccess,let data=response?.takeRetainedValue() as Data?,
                  let reply=try jsonObject(data) as? JSONObject else {
                throw ControlError.invalid("未收到导入结果，请先核对程序库，避免重复导入")
            }
            print(String(decoding:data,as:UTF8.self))
            return reply["ok"] as? Bool == true ? 0 : 1
        } catch {
            let errorData=try? JSONSerialization.data(withJSONObject:["ok":false,"error":error.localizedDescription])
            print(String(decoding:errorData ?? Data(),as:UTF8.self))
            return 1
        }
    }
}

private func programPortCallback(_ port:CFMessagePort?,_ message:Int32,_ payload:CFData?,
                                 _ context:UnsafeMutableRawPointer?) -> Unmanaged<CFData>? {
    MainActor.assumeIsolated { LocalProgramImport.reply(message,payload) }
}
