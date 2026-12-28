import SwiftUI

struct ProgramDeckButton:View {
    let model:AppModel
    @State private var preview:ProgramDeck?

    var body:some View {
        Button {
            guard let program=model.program else { return }
            preview=ProgramDeck(program:program,workspace:model.workspace)
        } label:{ Label("板位图",systemImage:"square.grid.2x2") }
        .help("查看当前程序的板位、耗材和动作起点")
        .popover(item:$preview) { deck in ProgramDeckView(deck:deck) }
    }
}

struct ProgramDeckView:View {
    let deck:ProgramDeck
    @Environment(\.studioAccent) private var accent
    @Environment(\.dismiss) private var dismiss
    @State private var page=0
    @State private var selected:Int?
    private let pageSize=8
    private let columns=Array(repeating:GridItem(.flexible(minimum:0),spacing:7),count:4)

    var body:some View {
        let pages=(deck.slots.count+pageSize-1)/pageSize
        let visible=deck.slots.dropFirst(page*pageSize).prefix(pageSize)
        let focus=visible.first { $0.id==selected } ?? visible.first(where:\.used) ?? visible.first
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:10) {
                Text("程序板位图").font(StudioTypography.paneTitle)
                Text(deck.tableName).font(StudioTypography.row).foregroundStyle(accent.ink)
                    .lineLimit(1).truncationMode(.middle).help(deck.tableName)
                Spacer(minLength:0)
                if pages>1 {
                    Button { page-=1 } label:{ Image(systemName:"chevron.left") }
                        .disabled(page==0).accessibilityLabel("上一页板位")
                    Text("\(page+1) / \(pages)").font(StudioTypography.metadata).monospacedDigit()
                    Button { page+=1 } label:{ Image(systemName:"chevron.right") }
                        .disabled(page+1>=pages).accessibilityLabel("下一页板位")
                }
                Button { dismiss() } label:{ Image(systemName:"xmark.circle.fill").font(.system(size:17)).foregroundStyle(.secondary) }
                    .accessibilityLabel("关闭板位图").keyboardShortcut(.cancelAction)
            }.buttonStyle(.plain)
            Text(deck.programName).font(StudioTypography.metadata).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(deck.programName)
            if let warning=deck.warning {
                Label(warning,systemImage:"exclamationmark.triangle").lineLimit(2)
                    .font(StudioTypography.metadata).foregroundStyle(.red).help(warning)
            }
            if let focus {
                LazyVGrid(columns:columns,spacing:7) {
                    ForEach(visible) { slot in
                        tile(slot,focused:slot.id==focus.id)
                    }
                }
                Text(focus.detail).font(StudioTypography.metadata).lineLimit(2).help(focus.detail)
                    .frame(maxWidth:.infinity,minHeight:32,alignment:.topLeading)
                Text(accent.isDark ? "点选板位查看用途。亮色孔标示动作起点，实际覆盖取决于装头情况。"
                                   : "点选板位查看用途。深色孔标示动作起点，实际覆盖取决于装头情况。")
                    .font(StudioTypography.caption).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width:518,alignment:.leading)
            .background(accent.isDark ? accent.surface : .clear)
    }

    private func tile(_ slot:ProgramDeck.Slot,focused:Bool)->some View {
        let shape=RoundedRectangle(cornerRadius:10)
        return Button { selected=slot.id } label:{
            VStack(spacing:4) {
                Text("T\(slot.id)").font(StudioTypography.section).monospacedDigit()
                diagram(slot).frame(height:32)
                Text(slot.title).font(StudioTypography.metadata).lineLimit(1).minimumScaleFactor(0.85)
                Text(slot.issue ?? slot.usage).font(StudioTypography.caption).lineLimit(1)
                    .foregroundStyle(slot.issue != nil ? Color.red : slot.used ? accent.ink : accent.secondary)
            }.padding(.horizontal,5).frame(maxWidth:.infinity).frame(height:102)
                .foregroundStyle(slot.used ? Style.ink : accent.secondary)
                .background(slot.used ? accent.selection : accent.canvas,in:shape)
                .overlay(shape.strokeBorder(focused ? accent.ink : Style.line,lineWidth:focused ? 1.5 : 0.7))
                .contentShape(shape)
        }.buttonStyle(.plain).help(slot.detail)
            .accessibilityLabel(slot.detail).accessibilityAddTraits(focused ? .isSelected : [])
    }

    @ViewBuilder private func diagram(_ slot:ProgramDeck.Slot)->some View {
        if (1...48).contains(slot.rows),(1...48).contains(slot.columns) {
            let ink=accent.ink
            Canvas { context,size in
                let pitch=min(size.width/CGFloat(slot.columns),size.height/CGFloat(slot.rows))
                let x=(size.width-CGFloat(slot.columns)*pitch)/2
                var wells=Path(),starts=Path()
                for row in 0..<slot.rows {
                    for col in 0..<slot.columns {
                        let cell=CGRect(x:x+CGFloat(col)*pitch,y:CGFloat(row)*pitch,width:pitch,height:pitch)
                        let side=min(14,pitch*0.62)
                        let dot=CGRect(x:cell.midX-side/2,y:cell.midY-side/2,width:side,height:side)
                        if slot.starts.contains(row*slot.columns+col) { starts.addEllipse(in:dot) }
                        else { wells.addEllipse(in:dot) }
                    }
                }
                context.fill(wells,with:.color(accent.secondary.opacity(0.35)))
                context.fill(starts,with:.color(ink))
                if accent.isDark { context.stroke(starts,with:.color(ink),lineWidth:min(0.6,pitch*0.15)) }
            }.accessibilityHidden(true)
        } else {
            Image(systemName:"minus").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}
