import SwiftUI

struct ConnectionState<Controls:View>:View {
    let host:Host?
    let title:String
    let busy:Bool
    let detail:String
    @ViewBuilder var controls:()->Controls
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var ready = false
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:11) {
                Mark().frame(width:34).frame(width:45,height:45)
                dots(0)
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName:detail.isEmpty ? "checkmark" : "bolt.slash.fill")
                            .font(.system(size:15,weight:.medium))
                            .foregroundStyle(detail.isEmpty ? accentInk : Color.orange)
                    }
                }.frame(width:35,height:35)
                    .background(insetFill,in:Circle()).overlay(Circle().strokeBorder(.white.opacity(0.07)))
                dots(1)
                if let host { HostGlyph(host:host) }
                else { Image(systemName:"terminal").font(.title2).frame(width:42,height:42) }
            }.padding(.bottom,23)
            Text(title).font(.system(size:24,weight:.semibold)).tracking(-0.65)
            Text(host?.endpoint ?? "Local shell").font(.system(size:13.5,design:.monospaced))
                .foregroundStyle(Color(white:0.72)).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).padding(.top,7)
            if !detail.isEmpty {
                Text(detail).foregroundStyle(Color(white:0.77)).lineLimit(3)
                    .multilineTextAlignment(.center).textSelection(.enabled).help(detail)
                    .padding(.horizontal,14).padding(.vertical,11)
                    .background(insetFill,in:RoundedRectangle(cornerRadius:11)).padding(.top,20)
            }
            controls().padding(.top,24)
        }.frame(maxWidth:470).padding(26)
            .offset(y:ready || reduce ? -12 : -5)
            .onAppear { withAnimation(reduce ? nil : .easeOut(duration:0.23)) { ready = true } }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func dots(_ side:Int) -> some View {
        HStack(spacing:5) {
            ForEach(0..<6,id:\.self) { i in
                Circle().fill((busy || detail.isEmpty ? accentInk : Color.orange).opacity(0.5)).frame(width:3,height:3)
                    .scaleEffect(ready || reduce ? 1 : 0.35)
                    .opacity(ready || reduce ? 1 : 0)
                    .animation(reduce ? nil : .easeOut(duration:0.16).delay(Double(i+side*6)*0.024),value:ready)
            }
        }.accessibilityHidden(true)
    }
}

struct ShellPane:View {
    @ObservedObject var shell:Shell
    let edit:()->Void
    let reconnect:()->Void
    let close:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("terminalTheme") private var theme = TerminalTheme.harbor.rawValue
    var body:some View {
        ZStack {
            Console(shell:shell).padding(.leading,18).padding(.vertical,15)
                .frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:(TerminalTheme(rawValue:theme) ?? .harbor).background))
                .opacity(shell.showingEnd || shell.waiting ? 0 : 1)
                .allowsHitTesting(!shell.showingEnd && !shell.waiting)
                .accessibilityHidden(shell.showingEnd || shell.waiting)
            if shell.waiting {
                ConnectionState(host:shell.host,title:shell.retrying ? "Reconnecting" : "Connecting",busy:true,detail:"") {
                    HStack(spacing:10) {
                        Button("Cancel",action:close).buttonStyle(ActionStyle())
                        Button("Show terminal") { shell.waiting = false }.buttonStyle(QuietButton())
                    }
                }
            } else if shell.showingEnd {
                ConnectionState(host:shell.host,title:shell.reason,busy:false,detail:shell.failureLine) {
                    VStack(spacing:15) {
                        HStack(spacing:9) {
                            if shell.host != nil { Button("Edit host",action:edit).buttonStyle(ActionStyle()) }
                            Button(shell.host == nil ? "Restart" : "Reconnect",systemImage:"arrow.clockwise",action:reconnect)
                                .buttonStyle(ActionStyle(primary:true)).keyboardShortcut("r")
                        }
                        Button("Show output") { shell.showingOutput = true }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
            }
        }.animation(reduce ? nil : .easeOut(duration:0.16),value:shell.showingEnd)
            .animation(reduce ? nil : .easeOut(duration:0.13),value:shell.waiting)
            .transition(reduce ? .opacity : .opacity.combined(with:.offset(y:6)))
    }
}
