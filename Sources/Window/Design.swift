import SwiftUI

// The two sheets use the same round points as the app mark. Animation is
// driven by a finite transition, so no frame timer runs in an idle window.
struct Horizon: View, Animatable {
    var phase: Double
    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }
    var body: some View {
        Canvas { context,size in
            let w = size.width, h = size.height
            let columns = max(1,min(155,Int(w / 7)))
            var bands = Array(repeating:Path(),count:16)
            let t = max(0,min(phase,1))
            for col in 0...columns {
                let x = Double(col) / Double(columns)
                let side = abs(x-0.5)*2
                let a = 6.28 * (x+0.055*t)
                let wave = sin(a*1.34+0.4)
                let drift = cos(a*1.77+0.8)
                for row in 0..<31 {
                    let v = Double(row)/30
                    let curl = 0.108 * sin(a*1.65+v*2.4+0.5*t)
                    let y = 0.82 + 0.072*wave + (v-0.5)*(0.22 + 0.12*drift) + curl
                    let fade = min(1, max(0,side*2.5-1.02) + max(0,y-0.67)*2.5)
                    let light = pow(1-v,1.45) * (0.55+0.45*pow(sin(a+v*2),2))
                    let brightness = (light+0.1)*fade*min(1,t*1.8)
                    let index = min(15, Int(brightness*15))
                    if index == 0 { continue }
                    let radius = 0.62 + brightness*0.75
                    bands[index].addEllipse(in:CGRect(x:x*w-radius,y:y*h-radius,width:2*radius,height:2*radius))
                }
            }
            for i in 1..<16 { context.fill(bands[i],with:.color(accentInk.opacity(Double(i)*0.029))) }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct QuietButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.isEnabled) var enabled
    @State private var hover = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .foregroundStyle(hover ? Color.white : Color(white:0.77))
            .padding(.horizontal,9).frame(height:30)
            .contentShape(Rectangle())
            .background(Color.white.opacity(configuration.isPressed ? 0.13 : hover ? 0.085 : 0.03),in:Capsule())
            .opacity(enabled ? 1 : 0.42)
            .onHover { hover = $0 }
            .animation(reduce ? nil : .easeOut(duration:0.13),value:hover)
    }
}

struct Shortcut: View {
    let key:String
    var body: some View {
        Text(key).font(.system(size:11,weight:.medium)).foregroundStyle(Color(white:0.62))
            .padding(.horizontal,5).frame(height:19)
            .overlay(RoundedRectangle(cornerRadius:4).stroke(Color.white.opacity(0.13)))
    }
}

struct Launchpad: View {
    @ObservedObject var model: Workspace
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var ready = false
    @State private var address = ""
    @State private var files = false
    @State private var invalid = false
    @FocusState private var focus: Bool
    @Namespace private var mode
    var target: Host? { Host.destination(address) }
    var body: some View {
        ZStack {
            Horizon(phase:ready || reduce ? 1 : 0)
                .animation(reduce ? nil : .easeOut(duration:1.05),value:ready)
            VStack(spacing:0) {
                HStack(spacing:14) {
                    Mark().frame(width:52)
                    Text("Window").font(.system(size:39,weight:.semibold)).tracking(-1.65)
                }.padding(.bottom,34)
                HStack(spacing:12) {
                    HStack(spacing:0) {
                        ForEach([false,true],id:\.self) { isFile in
                            Button {
                                withAnimation(reduce ? nil : .snappy(duration:0.23)) { files = isFile }
                                focus = true
                            } label: {
                                Text(isFile ? "SFTP" : "SSH").font(.system(size:12,weight:.semibold))
                                    .foregroundStyle(isFile == files ? .white : Color(white:0.57))
                                    .frame(width:52,height:31).contentShape(Rectangle())
                                    .background {
                                        if isFile == files {
                                            Capsule().fill(.white.opacity(0.1))
                                                .matchedGeometryEffect(id:"mode",in:mode)
                                        }
                                    }
                            }.buttonStyle(.plain)
                        }
                    }.padding(3).background(.black.opacity(0.3),in:Capsule())
                    TextField("Address",text:$address,prompt:Text("user@hostname").foregroundColor(Color(white:0.55)))
                        .font(.system(size:15,design:.monospaced)).textFieldStyle(.plain).focused($focus).tint(accentInk)
                        .onSubmit { connect() }.onChange(of:address) { invalid = false }
                    Button { connect() } label: {
                        Image(systemName:"arrow.right").font(.system(size:16,weight:.semibold)).frame(width:40,height:40)
                    }.buttonStyle(GoButton()).help(files ? "Browse files" : "Connect")
                }.padding(8).background(Color(white:0.132),in:Capsule())
                    .overlay(Capsule(style:.circular).strokeBorder(invalid ? .orange : .white.opacity(focus ? 0.23 : 0.1)))
                    .shadow(color:.black.opacity(0.2),radius:16,y:6)
                    .frame(width:520)
                HStack(spacing:12) {
                    SettingsButton()
                    Button { model.editing = target ?? Host() } label: {
                        HStack(spacing:8) { Image(systemName:"plus"); Text("New host") }
                    }
                    Button { model.open() } label: {
                        HStack(spacing:8) { Image(systemName:"terminal"); Text("Local shell") }
                    }
                }.buttonStyle(QuietButton()).padding(.top,16)
                    .overlay(alignment:.bottom) {
                        if invalid { Text("Enter a host or user@host:port").font(.caption).foregroundStyle(.orange).offset(y:24) }
                    }
            }
            .offset(y:ready || reduce ? -32 : -22).opacity(ready || reduce ? 1 : 0)
            .animation(reduce ? nil : .easeOut(duration:0.33),value:ready)
        }
        .onAppear { ready = true; focus = !model.switching }
    }
    func connect() {
        guard let target else { invalid = true; focus = true; return }
        model.open(target,files:files)
    }
}

struct GoButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var hover = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.foregroundStyle(.black)
            .offset(x:hover && !reduce ? 1.5 : 0)
            .background(accentInk,in:Capsule())
            .brightness(hover ? 0.05 : 0)
            .scaleEffect(configuration.isPressed && !reduce ? 0.92 : 1)
            .animation(reduce ? nil : .snappy(duration:0.18),value:configuration.isPressed)
            .animation(reduce ? nil : .easeOut(duration:0.14),value:hover)
            .onHover { hover = $0 }
    }
}

struct HostGlyph: View {
    let host:Host
    var body: some View {
        let code = host.endpoint.utf8.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) }
        let ink = [Color(white:0.84),Color(red:0.55,green:0.8,blue:1),Color(red:0.7,green:0.68,blue:1),Color(red:0.51,green:0.88,blue:0.83)][Int(code % 4)]
        Canvas { context,_ in
            for x in 0..<5 {
                for y in 0..<5 {
                    let bit: Int = min(x,4-x)*5+y+2
                    let on: Bool = ((code >> bit) & 1) == 1
                    context.fill(Path(ellipseIn:CGRect(x:CGFloat(x*5),y:CGFloat(y*5),width:3.6,height:3.6)),with:.color(ink.opacity(on ? 1 : 0.16)))
                }
            }
        }.frame(width:24,height:24).frame(width:41,height:41)
            .background(ink.opacity(0.085),in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(ink.opacity(0.1)))
            .accessibilityHidden(true)
    }
}

struct IconButton:View {
    let icon:String
    let label:String
    var active = false
    let action:()->Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium))
                .foregroundStyle(active ? accentInk : hover ? Color.white : Color(white:0.78))
                .frame(width:34,height:34).contentShape(Circle())
                .background(.white.opacity(hover ? 0.115 : 0.05),in:Circle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
            .onHover { hover = $0 }
            .animation(reduce ? nil : .easeOut(duration:0.14),value:hover)
    }
}
