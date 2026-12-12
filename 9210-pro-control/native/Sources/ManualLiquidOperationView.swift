import SwiftUI

/// The manual actions edit their own saved drafts while sharing the program
/// parameter editor and compiler validation. No device action is issued here.
struct ManualLiquidOperationView:View {
    @ObservedObject var model:AppModel
    let event:Int
    var wide=false
    private var table:JSONObject { model.workspace.worktable(model.manualControls.tableID) }
    private var plates:[JSONObject] { table.array("WorkTablets") }
    private var range:Int? { try? model.workspace.resolvedTableHeadRange(model.manualControls.tableID) }
    private var raw:Binding<JSONObject> {
        Binding(get:{ model.manualLiquidRaw(event) },set:{ model.setManualLiquidRaw(event,raw:$0) })
    }
    let validationError:String?
    var body:some View {
        ManualPlateLayout(plates:plates,selection:StepFields.plateSelection(raw:raw,plates:plates),
                          wide:wide,locked:model.manualControlsLocked,error:validationError) {
            StepFields(raw:raw,plates:plates,liquids:model.workspace.tables["LiquidParameters"] as? [JSONObject] ?? [],range:range ?? 20,manual:true,wellGridMaxWidth:460)
                .id(model.manualControls.tableID)
                .disabled(model.manualControlsLocked)
        }
    }
}
