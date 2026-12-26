import SwiftUI

enum HostGrid {
    static func columns(width:CGFloat,preference:Int,hosts:[Host]) -> Int {
        guard width >= 785, preference != 2 else { return 2 }
        if preference == 3 { return 3 }
        let long = hosts.contains { $0.title.count > 22 || $0.endpoint.count > 32 }
        return width >= (long ? 1010 : 850) ? 3 : 2
    }
}

struct HostTile: View {
    let host: Host
    @ObservedObject var model: Workspace
    let filesFirst:Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var over = false
    @State private var menu = false
    @State private var copied = false
    private var actions:[MenuChoice] {
        var items = [
            MenuChoice(icon:filesFirst ? "terminal" : "folder",title:filesFirst ? "Open terminal" : "Browse files") { model.open(host,files:!filesFirst) },
            MenuChoice(icon:"pencil",title:"Edit") { model.editing = host },
            MenuChoice(icon:"doc.on.doc",title:"Copy address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(host.address,forType:.string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline:.now()+1.1) { copied = false }
            },
            MenuChoice(icon:"plus.square.on.square",title:"Duplicate") {
                var copy = host
                copy.id = UUID()
                copy.credential = nil
                copy.savedEndpoints = nil
                copy.name = host.title + " copy"
                model.editing = copy
            },
            MenuChoice(icon:"trash",title:"Remove",destructive:true) { model.deleting = host }
        ]
        if let tab = existing {
            items.insert(MenuChoice(icon:"rectangle.on.rectangle",title:"Switch to tab") { model.active = tab.id },at:0)
        }
        return items
    }
    private var existing:Session? {
        model.sessions.last { $0.host?.id == host.id && $0.host?.endpoint == host.endpoint }
    }
    var body: some View {
        HStack(spacing:2) {
            Button { model.open(host,files:filesFirst) } label: {
                HStack(spacing:12) {
                    HostGlyph(host:host).fixedSize()
                    VStack(alignment:.leading,spacing:6) {
                        HStack(spacing:6) {
                            Text(host.title).font(.system(size:15,weight:.semibold)).tracking(-0.25)
                            if host.credential != nil || !host.key.isEmpty {
                                Image(systemName:host.credential != nil ? "lock.fill" : "key.fill")
                                    .font(.system(size:10)).foregroundStyle(.secondary)
                                    .help(host.credential != nil ? "Password saved" : "Identity file")
                            }
                        }
                        Text(host.endpoint).font(.system(size:12,design:.monospaced)).minimumScaleFactor(0.9)
                            .foregroundStyle(Color(red:0.66,green:0.71,blue:0.79))
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                }.padding(.leading,14).frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
            }.buttonStyle(.plain).help((filesFirst ? "Open files · " : "Connect · ") + host.endpoint)
            VStack(spacing:0) {
                Button { menu.toggle() } label: {
                    Image(systemName:copied ? "checkmark" : "ellipsis").font(.system(size:14,weight:.medium))
                        .frame(width:32,height:32).contentShape(Circle())
                        .foregroundStyle(menu || copied ? accentInk : Color(white:0.68))
                }.buttonStyle(.plain).accessibilityLabel("Host actions").help("Host actions")
                    .popover(isPresented:$menu,arrowEdge:.bottom) {
                        ActionMenu(items:actions,presented:$menu).preferredColorScheme(.dark)
                    }
                if let tab = existing {
                    Button { model.active = tab.id } label: {
                        Image(systemName:"rectangle.on.rectangle").font(.system(size:12))
                            .frame(width:32,height:25).foregroundStyle(accentInk)
                    }.buttonStyle(.plain).help("Switch to tab")
                }
            }.padding(.trailing,7)
        }.frame(height:82)
            .background(over || menu ? Color(red:0.13,green:0.155,blue:0.19) : Color(red:0.101,green:0.113,blue:0.135),in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(over || menu ? accentInk.opacity(0.31) : .white.opacity(0.065)).allowsHitTesting(false))
            .offset(y:over && !reduce ? -1 : 0)
            .onHover { over = $0 }.animation(reduce ? nil : .easeOut(duration:0.14),value:over)
            .contextMenu {
                ForEach(actions) { item in Button(item.title,systemImage:item.icon,role:item.destructive ? .destructive : nil,action:item.perform) }
            }
    }
}

struct Editor: View {
    @State var host:Host
    let groups:[String]
    let isNew:Bool
    let save:(Host,String,Bool,Bool)throws->Void
    @State private var password = ""
    @State private var cleared = false
    @State private var original = ""
    @State private var problem:String?
    @State private var advanced = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var focus:Field?
    enum Field { case name, address, port, user, password, group }
    var changed:Bool { host.credential != nil && original != host.normalized.endpoint }
    var saved:Bool { host.credential != nil && !changed || host.savedEndpoints?[host.normalized.endpoint] != nil }
    var retained:Bool { saved && !cleared && host.key.isEmpty }
    var canSave:Bool { host.normalized.valid && host.normalized.group != "All hosts" }
    var body:some View {
        VStack(spacing:18) {
            HStack(spacing:12) {
                HostGlyph(host:host)
                Text(isNew ? "New host" : "Edit host").font(.system(size:21,weight:.semibold)).tracking(-0.6)
                Spacer()
            }
            VStack(spacing:10) {
                input(.name,"Name","Optional",$host.name)
                HStack(spacing:10) {
                    input(.address,"Host","user@host or IP",$host.address)
                        .onChange(of:host.address) { old, value in
                            // Parse paste in one operation, never split a port mid-keystroke.
                            if value.count - old.count > 1, let target = Host.destination(value) {
                                host.address = target.address
                                if !target.user.isEmpty { host.user = target.user }
                                if !target.port.isEmpty { host.port = target.port }
                            }
                        }
                    input(.port,"Port","22",$host.port).frame(width:119)
                }
                input(.user,"User","SSH default",$host.user)
                HStack(spacing:10) {
                    Text("Password").foregroundStyle(.secondary).frame(width:75,alignment:.leading)
                    SecureField(retained ? "Saved in Keychain" : "Optional",text:$password)
                        .textFieldStyle(.plain).focused($focus,equals:.password)
                        .privacySensitive().onChange(of:password) { problem = nil }
                    if !password.isEmpty {
                        Button { password = ""; cleared = false } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Cancel replacement")
                    } else if retained {
                        Button("Forget") { cleared = true }.buttonStyle(.plain).foregroundStyle(.secondary)
                    } else if saved && cleared {
                        Button("Undo") { cleared = false }.buttonStyle(.plain)
                    } else {
                        Image(systemName:"lock").foregroundStyle(.secondary).help("Saved in macOS Keychain")
                    }
                }.modifier(FieldSurface(focused:focus == .password))
                if password.isEmpty && cleared && saved {
                    Text("Save to remove this password from Keychain.").foregroundStyle(.orange).font(.caption)
                } else if changed || (saved && !host.key.isEmpty) {
                    Text("The saved password stays with its original login.").foregroundStyle(.secondary).font(.caption)
                }
                HStack {
                    Image(systemName:"key").foregroundStyle(.secondary)
                    Text(host.key.isEmpty ? "SSH key" : (host.key as NSString).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !host.key.isEmpty {
                        Button("Clear") { host.key = "" }.buttonStyle(QuietButton())
                    }
                    Button("Choose…") { chooseKey() }.buttonStyle(ActionStyle())
                }.padding(.leading,13).padding(.trailing,5).frame(height:45)
                    .background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:13))
                if (!password.isEmpty || retained) && !host.key.isEmpty {
                    Text("Choose either a key or a saved password.").font(.caption).foregroundStyle(.orange)
                }
            }
            VStack(spacing:12) {
                Button {
                    withAnimation(reduce ? nil : .smooth(duration:0.24)) { advanced.toggle() }
                } label: {
                    HStack {
                        Image(systemName:"chevron.right").font(.caption.bold()).rotationEffect(.degrees(advanced ? 90 : 0))
                        Text("Options")
                        Spacer()
                        Text(host.group).lineLimit(1)
                        if host.persistent { Text("tmux") }
                    }.foregroundStyle(.secondary).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if advanced {
                    HStack {
                        input(.group,"Group","None",$host.group)
                        if !groups.isEmpty {
                            Menu { ForEach(groups,id:\.self) { group in Button(group) { host.group = group } } }
                                label: { Image(systemName:"folder") }.frame(width:44)
                        }
                    }
                    Toggle("Persistent shell · tmux",isOn:$host.persistent).toggleStyle(.switch).controlSize(.small)
                        .frame(maxWidth:.infinity,alignment:.leading).help("Requires tmux on the server")
                }
            }
            if let problem { Text(problem).foregroundStyle(.orange).font(.callout) }
            else if !canSave && !host.address.isEmpty {
                Text(host.normalized.group == "All hosts" ? "Choose another group name." : "Check the host, user and port.").foregroundStyle(.orange).font(.caption)
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { submit(false) }.buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
                    .disabled(!valid)
                Button("Connect") { submit(true) }.buttonStyle(ActionStyle(primary:true)).help("Save and open SSH")
                    .disabled(!valid)
            }
        }.padding(26).frame(width:458).background(surface).tint(accentInk)
        .onAppear { original = host.endpoint; focus = .address }
        .onChange(of:focus) { previous,_ in
            if previous == .address, let target = Host.destination(host.address) {
                host.address = target.address
                if !target.user.isEmpty { host.user = target.user }
                if !target.port.isEmpty { host.port = target.port }
            }
        }
        .onChange(of:host) { problem = nil }
        .onChange(of:host.endpoint) { cleared = false }
    }
    var valid:Bool { canSave && (host.key.isEmpty || (!retained && password.isEmpty)) }
    func submit(_ connect:Bool) {
        guard valid else { return }
        do { try save(host.normalized,password,cleared,connect); password = ""; dismiss() }
        catch { problem = error.localizedDescription }
    }
    func input(_ id:Field,_ label:String,_ hint:String,_ value:Binding<String>) -> some View {
        HStack(spacing:10) {
            Text(label).foregroundStyle(.secondary).fixedSize().frame(width:id == .port ? 28 : 75,alignment:.leading)
            TextField(hint,text:value).font(.system(size:13.5,design:id == .name || id == .group ? .default : .monospaced)).textFieldStyle(.plain).focused($focus,equals:id)
                .accessibilityLabel(label)
        }.modifier(FieldSurface(focused:focus == id))
    }
    func chooseKey() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = URL.homeDirectory.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url { host.key = url.path }
    }
}

struct FieldSurface:ViewModifier {
    let focused:Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    func body(content:Content) -> some View {
        content.padding(.horizontal,14).frame(height:43)
            .background(Color.white.opacity(focused ? 0.085 : 0.05),in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(focused ? accentInk.opacity(0.58) : .white.opacity(0.055)))
            .animation(reduce ? nil : .easeOut(duration:0.15),value:focused)
    }
}
