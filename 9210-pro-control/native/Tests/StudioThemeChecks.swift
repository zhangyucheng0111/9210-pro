import AppKit
import SwiftUI

// Read the actual NSColor values. Contrast is only meaningful for opaque pairs.
private struct Swatch {
    let hex:Int
    let luminance:Double
    let lab:SIMD3<Double>

    init(_ color:NSColor) throws {
        guard let rgb=color.usingColorSpace(.sRGB),rgb.alphaComponent==1 else {
            throw ControlError.invalid("Expected an opaque sRGB color")
        }
        let channels=[Double(rgb.redComponent),Double(rgb.greenComponent),Double(rgb.blueComponent)]
        hex=channels.reduce(0) { ($0<<8) | Int(($1*255).rounded()) }
        // WCAG relative luminance from linear sRGB.
        let linear=channels.map { $0<=0.04045 ? $0/12.92 : pow(($0+0.055)/1.055,2.4) }
        let r=linear[0],g=linear[1],b=linear[2]
        luminance=0.2126*r+0.7152*g+0.0722*b

        // Oklab distance catches near-duplicate accents even when RGB differs.
        let l=cbrt(0.4122214708*r+0.5363325363*g+0.0514459929*b)
        let m=cbrt(0.2119034982*r+0.6806995451*g+0.1073969566*b)
        let s=cbrt(0.0883024619*r+0.2817188376*g+0.6299787005*b)
        lab=SIMD3(0.2104542553*l+0.7936177850*m-0.0040720468*s,
                  1.9779984951*l-2.4285922050*m+0.4505937099*s,
                  0.0259040371*l+0.7827717662*m-0.8086757660*s)
    }

    func contrast(_ other:Swatch)->Double {
        (max(luminance,other.luminance)+0.05)/(min(luminance,other.luminance)+0.05)
    }
}

@main struct StudioThemeChecks {
    @MainActor static func main() throws {
        var checks=0,failures=[String]()
        func check(_ ok:Bool,_ label:String) {
            checks+=1
            if !ok { failures.append(label) }
        }
        let themes=StudioAccent.allCases
        let legacy=["frost":"雾蓝","olive":"橄榄绿","persimmon":"陶橙"]
        let light=Set(legacy.keys).union(["midnight","iris","champagne","rosewood","titanium"])
        let dark:Set<String>=["graphite","nebula","glacier","obsidian"]
        let expected=light.union(dark)
        check(themes.count==12 && Set(themes.map(\.rawValue))==expected,"theme identifiers")
        check(StudioAccent.preference=="studioAccent" && StudioAccent.standard.rawValue=="frost","preference key and default")
        let titles=themes.map { $0.title.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
        check(!titles.contains("") && Set(titles).count==themes.count,"unique nonempty names")

        // A volatile argument domain shadows any user defaults and never writes preferences.
        guard let store=UserDefaults(suiteName:"local.9210.theme-checks."+UUID().uuidString) else {
            throw ControlError.invalid("Cannot create an isolated preferences suite")
        }
        for id in expected {
            store.setVolatileDomain(["studioAccent":id],forName:UserDefaults.argumentDomain)
            let saved=store.string(forKey:StudioAccent.preference)
            let restored=saved.flatMap { StudioAccent(rawValue:$0) }
            check(restored?.rawValue==id,"restore \(id)")
            store.removeVolatileDomain(forName:UserDefaults.argumentDomain)
        }

        let white=try Swatch(.white),black=try Swatch(.black)
        // A dark background gives white higher contrast than black.
        func darkBackground(_ color:Swatch)->Bool { white.contrast(color)>black.contrast(color) }
        var accents=[(name:String,swatch:Swatch)]()
        print("Theme · accent · ink/canvas · ink/selection · ink/surface · white/button · indicator/canvas · indicator/surface")
        for theme in themes {
            let id=theme.rawValue
            let isDark=dark.contains(id)
            check(theme.isDark==isDark,"\(id) dark mode flag")
            check(theme.scheme==(isDark ? .dark:.light),"\(id) SwiftUI color scheme")
            let appearance=theme.appearance?.bestMatch(from:[.aqua,.darkAqua])
            check(appearance==(isDark ? .darkAqua:.aqua),"\(id) AppKit appearance")
            let accent=try Swatch(theme.color),ink=try Swatch(theme.inkColor)
            let button=try Swatch(theme.buttonColor),selection=try Swatch(theme.selectionColor)
            let canvas=try Swatch(theme.canvasColor)
            let surface=try Swatch(theme.surfaceColor)
            let indicator=try Swatch(theme.indicatorColor)
            let secondary=try Swatch(theme.secondaryColor)
            if let original=legacy[id] {
                check(theme.title==original,"\(id) original name")
            }
            if isDark {
                check(theme.darkToolbar,"\(id) dark toolbar flag")
                let title=try Swatch(theme.titleBarColor)
                check(darkBackground(title),"\(id) dark title bar")
                check(surface.luminance>canvas.luminance,"\(id) raised panels")
                check(indicator.contrast(selection)>=3,"\(id) indicator on selection")
                check(ink.contrast(button)>=3,"\(id) sidebar selection mark")
                check(darkBackground(canvas),"\(id) dark canvas")
                check(darkBackground(surface),"\(id) dark surface")
                check(darkBackground(selection),"\(id) dark selection")
                check(indicator.luminance>button.luminance,"\(id) brighter indicator on dark surfaces")
            } else {
                check(indicator.hex==button.hex,"\(id) light indicator matches button")
            }
            let ratios=[ink.contrast(canvas),ink.contrast(selection),ink.contrast(surface),white.contrast(button)]
            let indicators=[indicator.contrast(canvas),indicator.contrast(surface)]
            print(id,String(format:"#%06X",accent.hex),(ratios+indicators).map { String(format:"%.3f",$0) }.joined(separator:"  "))
            for (label,ratio) in zip(["ink/canvas","ink/selection","ink/surface","white/button"],ratios) {
                check(ratio>=4.5,"\(id) \(label) \(ratio) below 4.5")
            }
            for (label,ratio) in zip(["indicator/canvas","indicator/surface"],indicators) {
                check(ratio>=3,"\(id) \(label) \(ratio) below 3")
            }
            let caption=try Swatch(NSColor(theme.toolbarCaption))
            let text=try Swatch(NSColor(theme.toolbarText))
            let mark=try Swatch(NSColor(theme.toolbarMark))
            check(!theme.toolbarStops.isEmpty && !theme.actionStops.isEmpty,"\(id) gradient colors")
            for stop in theme.toolbarStops {
                let bar=try Swatch(stop)
                if isDark { check(darkBackground(bar),"\(id) dark toolbar gradient") }
                check(caption.contrast(bar)>=4.5,"\(id) toolbar status contrast")
                check(text.contrast(bar)>=4.5,"\(id) toolbar label contrast")
                check(mark.contrast(bar)>=3,"\(id) toolbar icon contrast")
            }
            for stop in theme.actionStops {
                let action=try Swatch(stop)
                check(white.contrast(action)>=4.5,"\(id) primary action gradient contrast")
            }
            for (label,background) in [("selection",selection),("canvas",canvas),("surface",surface)] {
                check(secondary.contrast(background)>=4.5,"\(id) secondary/\(label) contrast")
            }
            accents.append((id,accent))
        }
        var closest=(pair:"",distance:Double.infinity)
        for (i,a) in accents.enumerated() {
            for b in accents.prefix(i) {
                let d=a.swatch.lab-b.swatch.lab
                let distance=sqrt((d*d).sum()),pair=a.name+" / "+b.name
                check(distance>=0.02,"\(pair) nearly identical accents (Oklab \(distance))")
                if distance<closest.distance { closest=(pair,distance) }
            }
        }
        print("Closest accents",closest.pair,String(format:"Oklab distance %.4f",closest.distance))
        if !failures.isEmpty { throw ControlError.invalid(failures.joined(separator:"\n")) }
        print("PASS \(checks) studio theme checks")
    }
}
