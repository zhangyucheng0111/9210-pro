import SwiftUI

struct PlateMap:View {
    let plates:[JSONObject]
    @Binding var selection:Int
    var compact=false
    @Environment(\.studioAccent) private var accent
    @State private var page=0

    private let pageSize=8
    private let columns=Array(repeating:GridItem(.flexible(minimum:0),spacing:8),count:4)
    private var tileHeight:CGFloat { compact ? 48 : 98 }

    var body:some View {
        let ordered=plates.sorted { $0.plateID<$1.plateID }
        let lastPage=max(0,ordered.count-1)/pageSize
        let current=min(page,lastPage)
        let visible=ordered.dropFirst(current*pageSize).prefix(pageSize)
        VStack(alignment:.leading,spacing:compact ? 8 : 14) {
            HStack(spacing:8) {
                Label("板位图",systemImage:"square.grid.2x2").font(StudioTypography.section)
                Spacer(minLength:4)
                if lastPage>0 {
                    Button { page=current-1 } label:{ Image(systemName:"chevron.left").frame(width:28,height:26) }
                        .disabled(current==0).accessibilityLabel("上一页板位")
                    Text("\(current+1) / \(lastPage+1)").font(StudioTypography.metadata).monospacedDigit()
                    Button { page=current+1 } label:{ Image(systemName:"chevron.right").frame(width:28,height:26) }
                        .disabled(current==lastPage).accessibilityLabel("下一页板位")
                } else if !compact {
                    Text("\(ordered.count) 个板位").font(StudioTypography.metadata).foregroundStyle(Style.secondaryInk)
                }
            }.buttonStyle(StudioChoiceStyle(selected:false))
            Group {
                if ordered.isEmpty {
                    Text("暂无板位").font(StudioTypography.body).foregroundStyle(Style.secondaryInk)
                        .frame(maxWidth:.infinity,minHeight:tileHeight)
                } else {
                    LazyVGrid(columns:columns,spacing:8) {
                        ForEach(visible,id:\.plateID) { plate in
                            tile(plate)
                        }
                    }
                }
            }.frame(minHeight:compact || lastPage>0 ? 2*tileHeight+8 : nil,alignment:ordered.isEmpty ? .center : .top)
        }
        .onChange(of:ordered.map(\.plateID),initial:true) { _,numbers in
            page=(numbers.firstIndex(of:selection) ?? 0)/pageSize
        }
        .onChange(of:selection) { _,number in
            page=(ordered.firstIndex { $0.plateID==number } ?? 0)/pageSize
        }
    }

    private func tile(_ plate:JSONObject)->some View {
        let number=plate.plateID
        let selected=number==selection
        let material=plate.object("Material")
        let name=material.text("Name")
        let title=name.isEmpty ? "未设耗材" : name
        let caption=compact ? title : title.split(separator:" ",maxSplits:1).joined(separator:"\n")
        let shape=RoundedRectangle(cornerRadius:compact ? 10 : 13)
        return Button {
            if !selected { selection=number }
        } label:{
            VStack(spacing:compact ? 3 : 4) {
                Text("T\(number)").font(.system(size:compact ? 14 : 15,weight:.semibold,design:.rounded))
                    .frame(maxWidth:.infinity)
                if !compact {
                    PlatePattern(rows:material.integer("HoleRow"),columns:material.integer("HoleColum"))
                        .frame(height:30).foregroundStyle(selected ? accent.ink : Style.secondaryInk)
                        .accessibilityHidden(true)
                }
                Text(caption).font(StudioTypography.caption).lineLimit(compact ? 1 : 2).minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center).frame(height:compact ? 14 : 28)
                    .foregroundStyle(selected ? accent.ink : Style.secondaryInk)
            }
            .padding(.horizontal,compact ? 7 : 3).frame(maxWidth:.infinity).frame(height:tileHeight)
            .background(selected ? Color.clear : accent.canvas,in:shape)
            .overlay(shape.strokeBorder(selected ? accent.fill : Style.line,lineWidth:selected ? 1.6 : 0.8))
            .overlay(alignment:.topTrailing) {
                if selected {
                    Image(systemName:"checkmark.circle.fill").font(.system(size:compact ? 13 : 10)).padding(compact ? 6 : 4)
                        .foregroundStyle(accent.ink).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }.buttonStyle(StudioChoiceStyle(selected:selected))
            .accessibilityLabel("T\(number) · \(title)").accessibilityAddTraits(selected ? .isSelected : [])
            .help("T\(number) · \(title)")
    }
}

private struct PlatePattern:View {
    let rows:Int
    let columns:Int
    var body:some View {
        Canvas { context,size in
            guard (1...48).contains(rows),(1...48).contains(columns) else { return }
            let pitch=min(size.width/CGFloat(columns),size.height/CGFloat(rows))
            let diameter=min(14,pitch*0.63)
            var wells=Path()
            for row in 0..<rows {
                for column in 0..<columns {
                    let centerX=size.width/2+(CGFloat(column)-CGFloat(columns-1)/2)*pitch
                    let centerY=size.height/2+(CGFloat(row)-CGFloat(rows-1)/2)*pitch
                    wells.addEllipse(in:CGRect(x:centerX-diameter/2,y:centerY-diameter/2,width:diameter,height:diameter))
                }
            }
            context.fill(wells,with:.foreground)
        }.opacity(0.72)
    }
}

struct PlateSelectionLabel:View {
    let plates:[JSONObject]
    let number:Int
    @Environment(\.studioAccent) private var accent
    var body:some View {
        if let plate=plates.first(where:{ $0.plateID==number }) {
            let name=plate.object("Material").text("Name")
            Text("T\(number) · \(name.isEmpty ? "未设耗材" : name)")
                .font(StudioTypography.row).foregroundStyle(accent.ink).lineLimit(1).help(name)
        } else {
            Text("请选择板位").font(StudioTypography.row).foregroundStyle(Style.secondaryInk)
        }
    }
}

struct ManualPlateLayout<Parameters:View>:View {
    let plates:[JSONObject]
    @Binding var selection:Int
    let wide:Bool
    let locked:Bool
    var error:String?
    @ViewBuilder let parameters:()->Parameters

    var body:some View {
        let layout=wide ? AnyLayout(HStackLayout(alignment:.top,spacing:16)) : AnyLayout(VStackLayout(alignment:.leading,spacing:16))
        layout {
            VStack(alignment:.leading,spacing:14) {
                PlateMap(plates:plates,selection:$selection,compact:!wide).disabled(locked)
                if let error {
                    Label(error,systemImage:"exclamationmark.circle").font(StudioTypography.metadata)
                        .foregroundStyle(.red).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(wide ? 14 : 18)
                .frame(minWidth:wide ? 304 : nil,maxWidth:wide ? 352 : .infinity).studioPanel()
            parameters().frame(maxWidth:.infinity,alignment:.leading)
                .padding(18).frame(minWidth:wide ? 478 : nil,maxWidth:.infinity).studioPanel()
        }.frame(maxWidth:.infinity,alignment:.topLeading)
    }
}
