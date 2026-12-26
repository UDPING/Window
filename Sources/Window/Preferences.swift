import SwiftUI

enum TerminalTheme:String,CaseIterable {
    case harbor = "Harbor", dusk = "Dusk", graphite = "Graphite"
    var background:NSColor {
        switch self {
        case .harbor: return NSColor(rgb:0x0D1118)
        case .dusk: return NSColor(rgb:0x171421)
        case .graphite: return NSColor(rgb:0x101113)
        }
    }
    var colors:[Int] {
        switch self {
        case .harbor: return [0x223246,0xFF8989,0x80DCB2,0xF3CC83,0x85B9FF,0xC2AAFF,0x70DAEB,0xD4E2F2,
                             0x93A5BD,0xFFAB9F,0xAAEFBF,0xFFE1A5,0xA7CFFF,0xDBBDFF,0xA0ECF6,0xF7FAFF]
        case .dusk: return [0x332D44,0xFF8FA3,0x93D7AE,0xF9C492,0x9CAFFF,0xDD9DEF,0x95D8E1,0xE1DEEE,
                           0xAC9FBD,0xFFADBF,0xBAEDC1,0xFFE1BB,0xC6CCFF,0xF0C5FF,0xB9F1F7,0xFFFAFF]
        case .graphite: return [0x27282B,0xFF8880,0xA5D892,0xE8C987,0x93BBE9,0xD4A9E4,0x8BCBCC,0xDEDEDD,
                               0xA3A4A8,0xFFACA2,0xBDE8AE,0xFFE19F,0xB0D0FF,0xE7C1F5,0xABE7E8,0xFFFFFF]
        }
    }
    static var current:TerminalTheme { Self(rawValue:UserDefaults.standard.string(forKey:"terminalTheme") ?? "") ?? .harbor }
}

extension NSColor {
    convenience init(rgb:Int) {
        self.init(srgbRed:CGFloat((rgb>>16)&255)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
    }
}

enum Preferences {
    static func integer(_ key:String,_ fallback:Int,_ range:ClosedRange<Int>) -> Int {
        let value = UserDefaults.standard.object(forKey:key) as? Int ?? fallback
        return min(range.upperBound,max(value,range.lowerBound))
    }
    static func font(_ size:Int,_ name:String) -> NSFont {
        let points = CGFloat(Shell.textSize(size))
        if name == "Menlo", let font = NSFont(name:"Menlo-Regular",size:points) { return font }
        return .monospacedSystemFont(ofSize:points,weight:.regular)
    }
}

struct SettingsButton:View {
    var body:some View {
        SettingsLink { Image(systemName:"gearshape").font(.system(size:16)).frame(width:32,height:32).contentShape(Circle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Settings  ⌘,").accessibilityLabel("Settings")
    }
}

struct PreferencesView:View {
    @AppStorage("terminalTheme") private var palette = TerminalTheme.harbor.rawValue
    @AppStorage("terminalTypeface") private var face = "SF Mono"
    @AppStorage(Shell.fontKey) private var size = Shell.defaultSize
    @AppStorage("terminalSpacing") private var spacing = 116
    @AppStorage("terminalRows") private var rows = 10000
    @AppStorage("showHiddenFiles") private var hidden = false
    @AppStorage("firstActionFiles") private var files = false
    @AppStorage("connectTimeout") private var timeout = 12
    @AppStorage("keepAlive") private var interval = 15
    @AppStorage("hostColumns") private var columns = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    var theme:TerminalTheme { TerminalTheme(rawValue:palette) ?? .harbor }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Mark().frame(width:29)
                Text("Settings").font(.system(size:22,weight:.semibold)).tracking(-0.6)
                Spacer()
                Button("Reset") {
                    palette = TerminalTheme.harbor.rawValue; face = "SF Mono"; size = Shell.defaultSize
                    spacing = 116; rows = 10000; hidden = false; files = false; timeout = 12; interval = 15; columns = 0
                }.buttonStyle(QuietButton()).help("Restore preferences without changing hosts or passwords")
            }
            VStack(alignment:.leading,spacing:10) {
                HStack(spacing:0) {
                    Text("dev@studio ").foregroundStyle(Color(nsColor:NSColor(rgb:theme.colors[2])))
                    Text("~/app ").foregroundStyle(Color(nsColor:NSColor(rgb:theme.colors[4])))
                    Text("$ git status")
                }.font(Font(Preferences.font(size,face))).lineLimit(1).minimumScaleFactor(0.65)
                HStack(spacing:6) {
                    ForEach(1..<8) { i in
                        Capsule().fill(Color(nsColor:NSColor(rgb:theme.colors[i]))).frame(width:25,height:4)
                    }
                }
            }.padding(.horizontal,17).frame(maxWidth:.infinity,minHeight:83,alignment:.leading)
                .background(Color(nsColor:theme.background),in:RoundedRectangle(cornerRadius:13))
                .animation(reduce ? nil : .easeInOut(duration:0.2),value:palette)
            Picker("Palette",selection:$palette) {
                ForEach(TerminalTheme.allCases,id:\.rawValue) { Text($0.rawValue).tag($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:13) {
                GridRow {
                    Text("Typeface")
                    Picker("Typeface",selection:$face) {
                        Text("SF Mono").tag("SF Mono")
                        Text("Menlo").tag("Menlo")
                    }.labelsHidden()
                    Stepper("\(size) pt",value:$size,in:11...32).monospacedDigit()
                }
                GridRow {
                    Text("Line spacing")
                    Slider(value:Binding(get:{Double(spacing)},set:{spacing=Int($0)}),in:100...140,step:2)
                    Text("\(spacing)%").monospacedDigit()
                }
                GridRow {
                    Text("Scrollback")
                    Picker("Scrollback",selection:$rows) {
                        ForEach([1000,5000,10000,25000,50000],id:\.self) { Text("\($0) lines").tag($0) }
                    }.labelsHidden()
                    Text("New tabs").foregroundStyle(.secondary)
                }
                Divider()
                GridRow {
                    Text("Host layout")
                    Picker("Host layout",selection:$columns) {
                        Text("Auto").tag(0); Text("2").tag(2); Text("3").tag(3)
                    }.labelsHidden().pickerStyle(.segmented).gridCellColumns(2)
                }
                GridRow {
                    Text("Open host in")
                    Picker("Default action",selection:$files) {
                        Text("Terminal").tag(false); Text("Files").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).gridCellColumns(2)
                }
                GridRow {
                    Text("New file tabs")
                    Toggle("Show hidden files",isOn:$hidden).gridCellColumns(2)
                }
                Divider()
                GridRow {
                    Text("New connections").fontWeight(.medium)
                    Stepper("Timeout  \(timeout)s",value:$timeout,in:5...60)
                    Stepper("Keepalive  \(interval)s",value:$interval,in:5...60,step:5)
                }
            }
        }.padding(24).frame(width:508).background(surface).preferredColorScheme(.dark).tint(accentInk)
    }
}
