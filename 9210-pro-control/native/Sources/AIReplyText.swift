import SwiftUI

/// Only the display layer consumes Markdown. History, retry and the model
/// context always retain the original message.
struct AIReplyMarkdown {
    struct Block {
        var text=AttributedString()
        var heading=0
        var marker=""
        var depth=0
        var quoted=false
        var code=false
        var separator=false
        var table=[[AttributedString]]()
    }
    private(set) var blocks=[Block]()

    init(_ source:String) {
        guard let parsed=try? AttributedString(markdown:source,options:.init(
            interpretedSyntax:.full,failurePolicy:.returnPartiallyParsedIfPossible
        )),!parsed.characters.isEmpty else {
            blocks=[Block(text:AttributedString(source))]
            return
        }
        var previousItem:Int?,tableID:Int?,rowID:Int?
        let checkLabels=source.contains("**") && !source.contains("\\*")
        // Foundation returns adjacent block contents with no separating
        // characters. Use its block identities to preserve their boundaries.
        for (intent,range) in parsed.runs[\.presentationIntent] {
            var block=Block()
            var item:Int?,ordinal=0
            let parts=intent?.components ?? []
            for part in parts {
                switch part.kind {
                case .header(let level):block.heading=level
                case .listItem(let number) where item==nil:
                    item=part.identity
                    ordinal=number
                case .unorderedList,.orderedList:
                    if block.depth==0,item != previousItem {
                        block.marker=part.kind == .orderedList ? "\(ordinal)." : "•"
                    }
                    block.depth+=1
                case .blockQuote:block.quoted=true
                case .thematicBreak:block.separator=true
                case .codeBlock:
                    block.code=true
                default:break
                }
            }
            block.text=Self.inline(parsed[range],checkLabels:checkLabels && !block.code)
            if block.code,block.text.characters.last=="\n" { block.text.characters.removeLast() }
            previousItem=item
            if let cell=parts.first,case .tableCell(let column)=cell.kind,parts.count>=3 {
                let row=parts[1].identity,table=parts[2].identity
                if tableID != table { blocks.append(Block());tableID=table }
                let i=blocks.count-1
                if rowID != row { blocks[i].table.append([]);rowID=row }
                let j=blocks[i].table.count-1
                while blocks[i].table[j].count<column { blocks[i].table[j].append(AttributedString()) }
                blocks[i].table[j].append(block.text)
            } else { blocks.append(block) }
        }
    }

    private static func inline(_ part:AttributedSubstring,checkLabels:Bool)->AttributedString {
        var result=AttributedString()
        for run in part.runs {
            if run.inlinePresentationIntent?.contains(.softBreak)==true {
                result+=AttributedString("\n")
                continue
            }
            var span=AttributedString(part[run.range])
            span.presentationIntent=nil
            // CommonMark leaves **说明：**正文 literal without a space
            // after the colon. Limit this fix to unstyled, non-code text.
            if checkLabels,run.inlinePresentationIntent==nil,run.imageURL==nil,run.link==nil,span.characters.contains("*") {
                let text=String(span.characters)
                var start=text.startIndex
                for label in text.matches(of:#/\*\*([^\s*][^*\n]*[：。！？；])\*\*(?=[\p{L}\p{N}])/#) {
                    result+=AttributedString(text[start..<label.range.lowerBound])
                    var bold=AttributedString(label.1)
                    bold.inlinePresentationIntent = .stronglyEmphasized
                    result+=bold
                    start=label.range.upperBound
                }
                if start != text.startIndex {
                    result+=AttributedString(text[start...])
                    continue
                }
            }
            // Never load remote images or dispatch model-provided app URLs.
            span.imageURL=nil
            if let url=span.link,!["http","https"].contains(url.scheme?.lowercased() ?? "") { span.link=nil }
            result+=span
        }
        return result
    }

    var plain:String {
        blocks.map { block in
            if block.table.isEmpty { return String(block.text.characters) }
            return block.table.flatMap { $0 }.map { String($0.characters) }.joined(separator:" ")
        }.joined(separator:" ")
    }
}

struct AIReplyText:View,Equatable {
    let source:String
    @Environment(\.studioAccent) private var accent
    init(_ source:String) { self.source=source }
    static func ==(lhs:Self,rhs:Self)->Bool { lhs.source==rhs.source }

    var body:some View {
        let blocks=AIReplyMarkdown(source).blocks
        VStack(alignment:.leading,spacing:0) {
            ForEach(blocks.indices,id:\.self) { i in
                let block=blocks[i]
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    if block.depth>0 {
                        Text(verbatim:block.marker).monospacedDigit().foregroundStyle(accent.ink)
                            .frame(minWidth:12,alignment:.trailing)
                    }
                    content(block)
                        .padding(.leading,block.quoted ? 10 : 0)
                        .overlay(alignment:.leading) {
                            if block.quoted { Capsule().fill(accent.fill.opacity(0.55)).frame(width:3) }
                        }
                }
                .padding(.leading,CGFloat(min(8,max(0,block.depth-1)))*18)
                .padding(.top,i==0 ? 0 : (block.depth>0 ? 4 : 10))
            }
        }.lineSpacing(3).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private func content(_ block:AIReplyMarkdown.Block)->some View {
        if block.separator { Divider() }
        else if block.code {
            Text(block.text).font(.system(.callout,design:.monospaced))
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(10).background(accent.canvas,in:RoundedRectangle(cornerRadius:7))
        } else if block.heading>0 {
            Text(block.text).font(block.heading==1 ? .title2 : block.heading==2 ? .title3 : .headline).bold()
        } else if !block.table.isEmpty {
            Grid(alignment:.topLeading,horizontalSpacing:12,verticalSpacing:6) {
                ForEach(block.table.indices,id:\.self) { row in
                    GridRow {
                        ForEach(block.table[row].indices,id:\.self) { col in
                            Text(block.table[row][col]).fontWeight(row==0 ? .semibold : .regular)
                        }
                    }
                    if row==0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
        } else { Text(block.text) }
    }
}
