import SwiftUI

let accentInk = Color(red:0.54,green:0.77,blue:1)
let surface = Color(red:0.066,green:0.074,blue:0.092)
let tileColor = Color(red:0.139,green:0.155,blue:0.185)
let insetFill = Color.white.opacity(0.055)

struct Mark: View {
    var body: some View {
        Canvas { context,size in
            let pitch = size.width / 7
            for (row,line) in ["1100000","0110000","0011000","0110000","1100222"].enumerated() {
                for (col,v) in line.enumerated() {
                    let r = pitch * (v == "0" ? 0.34 : 0.42)
                    let rect = CGRect(x:(CGFloat(col)+0.5)*pitch-r,y:(CGFloat(row)+0.5)*pitch-r,width:r*2,height:r*2)
                    context.fill(Path(ellipseIn:rect),with:.color(v == "2" ? accentInk : v == "1" ? .white : Color(white:0.23)))
                }
            }
        }.aspectRatio(1.4,contentMode:.fit).accessibilityHidden(true)
    }
}

struct ActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.isEnabled) var enabled
    @State private var hover = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.semibold))
            .padding(.horizontal,14).frame(height:35)
            .foregroundStyle(!enabled ? Color(white:0.59) : primary ? .black : .white)
            .background(primary && enabled ? accentInk : tileColor,in:Capsule())
            .opacity(configuration.isPressed && enabled ? 0.83 : 1)
            .scaleEffect(!reduce && configuration.isPressed ? 0.96 : 1)
            .brightness(hover && enabled ? 0.05 : 0).onHover { hover = $0 }
            .animation(reduce ? nil : .snappy(duration:0.18),value:configuration.isPressed)
            .animation(reduce ? nil : .easeOut(duration:0.13),value:enabled)
    }
}

final class Session: Identifiable {
    let id = UUID()
    var host: Host?
    var shell: Shell?
    let browser: Browser?
    var title: String { host?.title ?? "Local shell" }
    init(_ host:Host?,files:Bool) {
        self.host = host
        if files, let host { browser = Browser(host) }
        else { browser = nil; shell = Shell(host) }
    }
    func stop() { shell?.stop(); browser?.stop() }
}

final class Workspace: ObservableObject {
    @Published var hosts:[Host] = []
    @Published var sessions:[Session] = []
    @Published var drafts:[Session] = []
    func recover(_ tab:Session) {
        drafts.removeAll { $0.id == tab.id }
        sessions.append(tab)
        switching = false
        active = tab.id
    }
    @Published var active: UUID?
    @Published var filter = "All hosts"
    @Published var switching = false
    @Published var editing: Host?
    @Published var deleting: Host?
    @Published var error: String?
    private let library:Library
    private let passwords: PasswordStore
    private var readable = false
    init(library:Library = Library(),passwords:PasswordStore = Keychain()) {
        self.library = library
        self.passwords = passwords
        do { hosts = try library.load(); readable = true }
        catch { self.error = error.localizedDescription }
    }
    var current: Session? { sessions.first { $0.id == active } }
    var groups:[String] { Array(Set(hosts.map(\.group).filter { !$0.isEmpty })).sorted() }
    func persist(_ list:[Host]) throws {
        guard readable else { throw Failure("Cannot read the host library.") }
        do {
            try library.replace(list,expected:hosts)
        } catch {
            if let latest = try? library.load() { hosts = latest }
            throw error
        }
        hosts = list
    }
    @discardableResult
    func commit(_ host:Host,password:String,clear:Bool) throws -> Host {
        guard host.valid else { throw Failure("Check the host address and port.") }
        let previous = hosts.first { $0.id == host.id }
        var updated = host
        var links = previous?.references ?? [:]
        let oldID = links.removeValue(forKey:host.endpoint)
        updated.credential = nil
        if !password.isEmpty {
            guard !password.contains("\n"), !password.contains("\r"), !password.contains("\0"), password.utf8.count <= 1023 else {
                throw Failure("Enter a single-line password shorter than 1024 bytes.")
            }
            updated.credential = UUID()
            try passwords.insert(password,for:updated)
        } else if !clear {
            if host.key.isEmpty { updated.credential = oldID }
            else { links[host.endpoint] = oldID }
        }
        updated.savedEndpoints = links.isEmpty ? nil : links
        do { try persist(hosts.filter { $0.id != host.id } + [updated]) }
        catch {
            if !password.isEmpty { try? passwords.remove(updated) }
            throw error
        }
        if let oldID, updated.references[host.endpoint] != oldID {
            var old = host
            old.credential = oldID
            do { try passwords.remove(old) }
            catch { self.error = "Saved, but the previous Keychain entry could not be removed." }
        }
        return updated
    }
    func remove(_ host:Host) {
        do {
            try persist(hosts.filter { $0.id != host.id })
            for (endpoint,id) in host.references {
                guard var old = Host.destination(endpoint), old.endpoint == endpoint else { continue }
                old.id = host.id
                old.credential = id
                try passwords.remove(old)
            }
        } catch { self.error = error.localizedDescription }
    }
    func select(_ filter:String) { switching = false; self.filter = filter; active = nil }
    func open(_ h:Host? = nil,files:Bool = false) {
        switching = false
        let latest = hosts.first { $0.id == h?.id && $0.endpoint == h?.endpoint }
        let s = Session(latest ?? h,files:files)
        sessions.append(s)
        active = s.id
    }
    func cycle(_ direction:Int) {
        guard !sessions.isEmpty else { return }
        let i = sessions.firstIndex(where: { $0.id == active }) ?? (direction == 1 ? -1 : 0)
        active = sessions[(i + direction + sessions.count) % sessions.count].id
    }
    @discardableResult
    func closeCurrent() -> Bool {
        if switching { switching = false; return true }
        if let current { close(current); return true }
        // Keep background sessions alive when the library has focus.
        return !sessions.isEmpty || !drafts.isEmpty
    }
    func close(_ s:Session) {
        guard let index = sessions.firstIndex(where: { $0.id == s.id }) else { return }
        s.stop()
        if s.browser?.document?.dirty == true { drafts.append(s) }
        sessions.remove(at:index)
        if active == s.id { active = sessions.isEmpty ? nil : sessions[min(index,sessions.count-1)].id }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    let workspace = Workspace()
    private var monitor:Any?
    private var resumeWindow:(()->Void)?
    func setResume(_ resume:@escaping ()->Void) { resumeWindow = resume }
    func applicationDidFinishLaunching(_ notification:Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let model = self?.workspace, let window = NSApp.keyWindow, window.title == "Window",
                  window.sheetParent == nil, window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
            if let file = model.current?.browser, let draft = file.document, !model.switching, flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "s": file.saveDocument(); return nil
                case "f": draft.find(); return nil
                default: break
                }
            }
            if let shell = model.current?.shell, !shell.showingEnd, !model.switching {
                let key = event.charactersIgnoringModifiers?.lowercased()
                if flags == .command && key == "f" { shell.find(.showFindPanel); return nil }
                if key == "g" && (flags == .command || flags == [.command,.shift]) {
                    shell.find(flags.contains(.shift) ? .previous : .next)
                    return nil
                }
            }
            if flags == [.command,.shift], event.charactersIgnoringModifiers == "+", model.current?.shell != nil {
                let defaults = UserDefaults.standard
                let size = defaults.object(forKey:Shell.fontKey) as? Int ?? Shell.defaultSize
                defaults.set(Shell.textSize(size+1),forKey:Shell.fontKey)
                return nil
            }
            guard flags == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "w" || (event.keyCode == 13 && event.charactersIgnoringModifiers?.first?.isASCII == false) else { return event }
            if event.isARepeat { return nil }
            return model.closeCurrent() ? nil : event
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if !workspace.drafts.isEmpty || workspace.sessions.contains(where: { $0.browser?.document?.dirty == true }) {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved file edits?"
            alert.informativeText = "Your remote file drafts are in memory. Quitting will discard them."
            alert.addButton(withTitle:"Cancel")
            alert.addButton(withTitle:"Discard and Quit")
            if alert.runModal() != .alertSecondButtonReturn {
                if let window = NSApp.mainWindow { window.makeKeyAndOrderFront(nil) }
                else { DispatchQueue.main.async { self.resumeWindow?() } }
                return .terminateCancel
            }
        }
        workspace.sessions.forEach { $0.stop() }
        return .terminateNow
    }
}

@main struct WindowApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("Window",id:"main") {
            Root(model:delegate.workspace)
                .onAppear { delegate.setResume { [openWindow] in openWindow(id:"main") } }
                .frame(minWidth:760,minHeight:535).preferredColorScheme(.dark)
        }.windowStyle(.hiddenTitleBar).defaultSize(width:1060,height:675)
        .commands {
            TerminalCommands(model:delegate.workspace)
            CommandGroup(replacing:.newItem) {
                Button("Quick Connect…") { if delegate.workspace.editing == nil { delegate.workspace.switching.toggle() } }.keyboardShortcut("k")
                Button("New Host…") { delegate.workspace.switching = false; delegate.workspace.editing = Host() }.keyboardShortcut("n")
                Button("New Local Shell") { delegate.workspace.open() }.keyboardShortcut("t")
                Button("Show Hosts") { delegate.workspace.select("All hosts") }.keyboardShortcut("1")
                Button("Next Session") { delegate.workspace.cycle(1) }.keyboardShortcut("]",modifiers:[.command,.shift])
                Button("Previous Session") { delegate.workspace.cycle(-1) }.keyboardShortcut("[",modifiers:[.command,.shift])
                Button("Close Session") {
                    delegate.workspace.closeCurrent()
                }.keyboardShortcut("w",modifiers:[.command,.shift])
            }
        }
        Settings { PreferencesView() }.windowResizability(.contentSize)
    }
}

struct ShellSymbol:View {
    @ObservedObject var shell:Shell
    let selected:Bool
    var body: some View {
        Image(systemName:shell.ended ? "circle.dashed" : "terminal")
            .foregroundStyle(shell.ended ? Color.secondary : selected ? accentInk : .secondary)
            .accessibilityLabel(shell.ended ? "Session ended" : "Terminal")
    }
}

struct SessionTab: View {
    let session: Session
    let selection: Namespace.ID
    @Environment(\.accessibilityReduceMotion) var reduce
    @ObservedObject var model: Workspace
    @State private var hovering = false
    var selected: Bool { session.id == model.active }
    var body: some View {
        HStack(spacing:5) {
            Button { model.active = session.id } label: {
                HStack(spacing:9) {
                    Group {
                        if let shell = session.shell { ShellSymbol(shell:shell,selected:selected) }
                        else { Image(systemName:"folder").foregroundStyle(selected ? accentInk : .secondary) }
                    }.font(.system(size:13,weight:.medium))
                    Text(session.title).font(.system(size:12.5,weight:.medium)).lineLimit(1)
                        .foregroundStyle(selected ? .white : Color(white:0.7))
                        .truncationMode(.middle)
                        .frame(maxWidth:146,alignment:.leading)
                }.frame(height:33).contentShape(Rectangle())
            }.help(session.host?.endpoint ?? "Local shell")
            Button { model.close(session) } label: {
                Image(systemName:"xmark").font(.system(size:9,weight:.semibold))
                    .foregroundStyle(.secondary).frame(width:21,height:24).contentShape(Rectangle())
            }.opacity(hovering || selected ? 1 : 0).allowsHitTesting(hovering || selected).help("Close session  ⌘W")
        }.padding(.leading,13).padding(.trailing,6)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius:11).fill(accentInk.opacity(0.13)).matchedGeometryEffect(id:"tab",in:selection)
                } else if hovering { RoundedRectangle(cornerRadius:11).fill(Color.white.opacity(0.045)) }
            }
            .animation(reduce ? nil : .easeOut(duration:0.13),value:hovering)
            .onHover { hovering = $0 }
            .contextMenu {
                Button("Duplicate Session") { model.open(session.host,files:session.browser != nil) }
                Button("Close Session") { model.close(session) }
            }
    }
}

struct Root: View {
    @ObservedObject var model: Workspace
    @State private var query = ""
    @State private var groupsOpen = false
    @State private var sessionsOpen = false
    @State private var editingSession:UUID?
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) var reduce
    @FocusState private var searchFocus: Bool
    var body: some View {
        VStack(spacing:0) {
            if !model.sessions.isEmpty { tabs; Divider() }
            if !model.drafts.isEmpty && model.current == nil {
                HStack {
                    Image(systemName:"doc.badge.clock").foregroundStyle(accentInk)
                    Text("\(model.drafts.count) unsaved").fontWeight(.medium)
                    Spacer()
                    if let last = model.drafts.last {
                        Button("Resume " + (last.browser?.document?.source.name ?? "editing")) { model.recover(last) }
                            .buttonStyle(QuietButton()).lineLimit(1).truncationMode(.middle)
                    }
                }.padding(.horizontal,22).frame(height:43).background(accentInk.opacity(0.08))
                    .padding(.top,model.sessions.isEmpty ? 28 : 0)
            }
            if let session = model.current {
                if let shell = session.shell {
                    ShellPane(shell:shell,edit:{
                        guard let host = session.host else { return }
                        editingSession = session.id
                        model.editing = model.hosts.first { $0.id == host.id } ?? host
                    },reconnect:{ restart(session) },close:{ model.close(session) }).id(ObjectIdentifier(shell))
                } else if let files = session.browser { FileWorkspace(browser:files).id(session.id) }
            } else if model.hosts.isEmpty { Launchpad(model:model) }
            else { library }
        }
        .background(surface).ignoresSafeArea(.container,edges:.top)
        .disabled(model.switching)
        .tint(accentInk)
        .overlay {
            if model.switching {
                ZStack(alignment:.top) {
                    Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { model.switching = false }
                    Switcher(model:model).padding(.top,92)
                        .transition(reduce ? .opacity : .opacity.combined(with:.scale(scale:0.98,anchor:.top)))
                }
            }
        }
        .animation(reduce ? nil : .easeOut(duration:0.16),value:model.switching)
        .onChange(of:model.switching) {
            if !model.switching, let sh = model.current?.shell {
                DispatchQueue.main.async { sh.view.window?.makeFirstResponder(sh.view) }
            }
        }
        .sheet(item:$model.editing,onDismiss:{ editingSession = nil }) { host in
            Editor(host:host,groups:model.groups,isNew:!model.hosts.contains { $0.id == host.id }) { h,password,clear,connect in
                let saved = try model.commit(h,password:password,clear:clear)
                if let id = editingSession, let tab = model.sessions.first(where: { $0.id == id }) {
                    tab.host = saved
                    if connect { restart(tab) } else { model.select("All hosts") }
                } else if connect { model.open(saved) } else { model.select("All hosts") }
                query = ""
            }
        }
        .alert("Remove saved host?",isPresented:Binding(get:{ model.deleting != nil },set:{ if !$0 { model.deleting = nil } }),presenting:model.deleting) { host in
            Button("Remove",role:.destructive) { model.remove(host); model.select("All hosts") }
            Button("Cancel",role:.cancel) {}
        } message: { h in Text("Remove \(h.title) and its saved passwords from this Mac? Open sessions will stay connected.") }
        .alert("Host library",isPresented:Binding(get:{ model.error != nil },set:{ _ in model.error = nil })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
    private func restart(_ tab:Session) {
        let host = model.hosts.first { $0.id == tab.host?.id } ?? tab.host
        tab.host = host
        tab.shell?.stop()
        withAnimation(reduce ? nil : .easeOut(duration:0.18)) {
            tab.shell = Shell(host,retrying:true)
            model.active = tab.id
        }
    }
    var tabs: some View {
        HStack(spacing:10) {
            Button { model.select("All hosts") } label: {
                Mark().frame(width:25).frame(width:34,height:30)
                    .contentShape(Rectangle())
            }.help("Hosts  ⌘1")
            Divider().frame(height:17)
            GeometryReader { geometry in
                let capacity = max(1,Int((geometry.size.width-36)/140))
                let current = model.sessions.firstIndex { $0.id == model.active } ?? 0
                let first = max(0,min(current-capacity/2,model.sessions.count-capacity))
                let visible = Array(model.sessions.dropFirst(first).prefix(capacity))
                HStack(spacing:4) {
                    ForEach(visible) { s in
                        SessionTab(session:s,selection:selection,model:model)
                            .frame(maxWidth:185)
                            .transition(.opacity)
                    }
                    Spacer(minLength:0)
                    if model.sessions.count > capacity {
                        IconButton(icon:"chevron.down",label:"Sessions",active:sessionsOpen) { sessionsOpen.toggle() }
                            .popover(isPresented:$sessionsOpen) {
                                ActionMenu(items:model.sessions.map { tab in
                                    MenuChoice(icon:tab.browser == nil ? "terminal" : "folder",title:tab.title,selected:model.active == tab.id) { model.active = tab.id }
                                },presented:$sessionsOpen).preferredColorScheme(.dark)
                            }
                    }
                }.frame(height:geometry.size.height)
                    .animation(reduce ? nil : .snappy(duration:0.21),value:model.active)
                    .animation(reduce ? nil : .easeOut(duration:0.16),value:model.sessions.count)
            }
            IconButton(icon:"magnifyingglass",label:"Quick connect  ⌘K") { model.switching = true }
            if let tab = model.current, let shell = tab.shell {
                TerminalTools(shell:shell) { restart(tab) }.id(ObjectIdentifier(shell))
            }
            if let s = model.current, let h = s.host {
                IconButton(icon:s.browser == nil ? "folder" : "terminal",label:s.browser == nil ? "SFTP" : "SSH") { model.open(h,files:s.browser == nil) }
            }
            SettingsButton()
            IconButton(icon:"plus",label:"Local shell  ⌘T") { model.open() }
        }.buttonStyle(.plain).padding(.leading,88).padding(.trailing,12).frame(height:52).background(Color(red:0.092,green:0.10,blue:0.12))
    }
    @AppStorage("hostColumns") private var columns = 0
    @AppStorage("firstActionFiles") private var filesFirst = false
    @State private var collapsed = Set<String>()
    var library: some View {
        let matches = filtered
        let grouped = Dictionary(grouping:matches,by:\.group)
        let groupsEnabled = !model.groups.isEmpty
        let keys = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:12) {
                if model.sessions.isEmpty { Mark().frame(width:34) }
                Text("Hosts").font(.system(size:29,weight:.semibold)).tracking(-1)
                Spacer()
                if model.sessions.isEmpty { SettingsButton() }
                Button { model.open() } label: {
                    Label("Local shell",systemImage:"terminal")
                }.buttonStyle(QuietButton()).help("Local shell  ⌘T")
                Button("New host",systemImage:"plus") { model.editing = Host() }.buttonStyle(ActionStyle(primary:true))
                    .help("New host  ⌘N")
            }.padding(.bottom,22)
            HStack(spacing:10) {
                HStack(spacing:10) {
                    Image(systemName:"magnifyingglass").foregroundStyle(searchFocus ? accentInk : .secondary)
                    TextField("Search hosts or enter user@host",text:$query)
                        .font(.system(size:14)).textFieldStyle(.plain).focused($searchFocus)
                        .onSubmit { openQuery() }.onExitCommand { query = ""; searchFocus = false }
                    if query.isEmpty {
                        Button { model.switching = true } label: { Shortcut(key:"⌘ K") }.help("Quick connect")
                    } else {
                        Button { query = ""; searchFocus = true } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                        Button { openQuery() } label: { Image(systemName:"return").frame(width:28,height:28) }
                            .buttonStyle(GoButton()).disabled(matches.isEmpty && Host.destination(query) == nil).help(filesFirst ? "Open files" : "Open SSH")
                    }
                }.buttonStyle(.plain).padding(.horizontal,14).frame(height:42)
                    .background(insetFill,in:RoundedRectangle(cornerRadius:13))
                    .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(searchFocus ? accentInk.opacity(0.65) : .white.opacity(0.07)))
                    .animation(reduce ? nil : .easeOut(duration:0.14),value:searchFocus)
                if groupsEnabled {
                    Button { groupsOpen.toggle() } label: {
                        HStack(spacing:8) {
                            Image(systemName:"line.3.horizontal.decrease")
                            Text(model.filter == "All hosts" ? "All groups" : model.filter)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth:112)
                            Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
                        }.padding(.horizontal,13).frame(height:42)
                            .foregroundStyle(model.filter == "All hosts" ? Color(white:0.82) : accentInk)
                            .background(insetFill,in:RoundedRectangle(cornerRadius:13))
                    }.buttonStyle(.plain).help("Filter by group")
                    .popover(isPresented:$groupsOpen) {
                        ActionMenu(items:(["All hosts"]+model.groups).map { group in
                            MenuChoice(icon:group == "All hosts" ? "square.grid.2x2" : "folder",title:group,selected:group == model.filter) {
                                model.filter = group; collapsed.remove(group)
                            }
                        },presented:$groupsOpen).preferredColorScheme(.dark)
                    }
                }
            }.padding(.bottom,12)
            Button("Find Host") { searchFocus = true }.keyboardShortcut("f").frame(width:0,height:0).opacity(0)
            if matches.isEmpty {
                VStack(spacing:16) {
                    if let host = Host.destination(query) {
                        HostGlyph(host:host)
                        Text(host.endpoint).font(.system(size:15,design:.monospaced)).lineLimit(1).truncationMode(.middle)
                        HStack {
                            Button("Save") { model.editing = host }.buttonStyle(ActionStyle())
                            Button("SFTP") { model.open(host,files:true) }.buttonStyle(ActionStyle())
                            Button("SSH") { model.open(host) }.buttonStyle(ActionStyle(primary:true))
                        }
                    } else {
                        Text("No matching hosts").foregroundStyle(.secondary)
                        Button("Clear filters") { model.filter = "All hosts"; query = "" }.buttonStyle(QuietButton())
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                GeometryReader { proxy in
                let count = HostGrid.columns(width:proxy.size.width,preference:columns,hosts:matches)
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(keys,id:\.self) { key in
                            let list = grouped[key] ?? []
                            let folded = collapsed.contains(key) && query.isEmpty
                            if groupsEnabled {
                                Button {
                                    withAnimation(reduce ? nil : .snappy(duration:0.22)) {
                                        if folded { collapsed.remove(key) } else { collapsed.insert(key) }
                                    }
                                } label: {
                                    HStack(spacing:9) {
                                        Image(systemName:"chevron.right").font(.system(size:10,weight:.bold))
                                            .rotationEffect(.degrees(folded ? 0 : 90))
                                        Text(key.isEmpty ? "Ungrouped" : key).lineLimit(1).font(.system(size:13,weight:.semibold))
                                        Text(String(list.count)).monospacedDigit().font(.system(size:12)).foregroundStyle(.secondary)
                                        Rectangle().fill(.white.opacity(0.08)).frame(height:1)
                                    }.foregroundStyle(Color(white:0.76)).frame(height:39).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!query.isEmpty).padding(.top,5)
                            }
                            if !folded {
                                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12),count:count),spacing:12) {
                                    ForEach(list) { h in
                                        HostTile(host:h,model:model,filesFirst:filesFirst)
                                    }
                                }.padding(.vertical,5)
                            }
                        }
                    }.padding(.bottom,22)
                }.scrollIndicators(.automatic)
                }
            }
        }.frame(maxWidth:1120).padding(.horizontal,38).padding(.top,model.sessions.isEmpty ? 51 : 27)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .onChange(of:model.hosts) { collapsed.removeAll() }
    }
    func openQuery() {
        let exact = filtered.first { $0.title.caseInsensitiveCompare(query) == .orderedSame || $0.endpoint.caseInsensitiveCompare(query) == .orderedSame }
        let typed = Host.destination(query)
        let explicit = query.contains("@") || query.contains(":") || query.hasPrefix("ssh ")
        if let host = exact ?? (explicit ? typed : nil) ?? (filtered.count == 1 ? filtered.first : nil) ?? (filtered.isEmpty ? typed : nil) { model.open(host,files:filesFirst) }
        else { model.switching = true }
    }
    var filtered:[Host] {
        model.hosts.filter { h in
            (model.filter == "All hosts" || h.group == model.filter)
            && (query.isEmpty || [h.title,h.endpoint,h.group].joined(separator:" ").localizedCaseInsensitiveContains(query))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

struct TerminalTools:View {
    @ObservedObject var shell:Shell
    let restart:()->Void
    @State private var visible = false
    @AppStorage(Shell.fontKey) private var size = Shell.defaultSize
    var body:some View {
        if shell.ended && shell.showingOutput {
            Button(shell.host == nil ? "Restart" : "Reconnect",systemImage:"arrow.clockwise",action:restart)
                .buttonStyle(QuietButton()).keyboardShortcut("r")
        } else if !shell.showingEnd && !shell.waiting {
            IconButton(icon:"textformat.size",label:"Terminal text and search",active:visible) { visible.toggle() }
                .popover(isPresented:$visible) {
                    VStack(spacing:11) {
                        HStack(spacing:8) {
                            Button { size = Shell.textSize(size-1) } label: { Image(systemName:"minus") }
                                .disabled(size <= 11).help("Smaller text  ⌘−")
                            Button { size = Shell.defaultSize } label: {
                                Text("\(size) pt").monospacedDigit().frame(width:44)
                            }.help("Reset text size  ⌘0")
                            Button { size = Shell.textSize(size+1) } label: { Image(systemName:"plus") }
                                .disabled(size >= 32).help("Larger text  ⌘=")
                        }.buttonStyle(QuietButton())
                        Divider()
                        Button {
                            visible = false
                            DispatchQueue.main.async { shell.find(.showFindPanel) }
                        } label: {
                            HStack {
                                Image(systemName:"magnifyingglass")
                                Text("Find")
                                Spacer()
                                Shortcut(key:"⌘ F")
                            }.contentShape(Rectangle()).padding(.horizontal,5)
                        }.buttonStyle(.plain)
                    }.padding(14).frame(width:206).background(tileColor).preferredColorScheme(.dark)
                }
        }
    }
}

struct TerminalCommands: Commands {
    @ObservedObject var model:Workspace
    @AppStorage(Shell.fontKey) private var size = Shell.defaultSize
    private var shell:Shell? {
        model.editing == nil && !model.switching ? model.current?.shell : nil
    }
    var body: some Commands {
        CommandMenu("Terminal") {
            if shell != nil && shell?.showingEnd == false {
                Button("Find…") { shell?.find(.showFindPanel) }.keyboardShortcut("f")
                Button("Find Next") { shell?.find(.next) }.keyboardShortcut("g")
                Button("Find Previous") { shell?.find(.previous) }.keyboardShortcut("g",modifiers:[.command,.shift])
                Divider()
            }
            Button("Larger Text") { size = Shell.textSize(size + 1) }.keyboardShortcut("=")
            Button("Smaller Text") { size = Shell.textSize(size - 1) }.keyboardShortcut("-")
            Button("Actual Size") { size = Shell.defaultSize }.keyboardShortcut("0")
        }
    }
}
