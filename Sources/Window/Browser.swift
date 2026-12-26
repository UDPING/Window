import SwiftUI

final class Browser: ObservableObject {
    let host: Host
    @Published var local = URL.homeDirectory
    @Published var remote = ""
    @Published var entries: [Entry] = []
    @Published var locals: [Entry] = []
    @Published var busy = false
    @Published var message = ""
    @Published var problem: String?
    let progress = TransferProgress()
    @Published var hidden = UserDefaults.standard.bool(forKey:"showHiddenFiles")
    @Published var document: TextDraft?
    private var uploading = false
    private var ticket = UUID()
    private var localToken = UUID()
    @Published var scanning = false
    private let queue = DispatchQueue(label:"Window.sftp",qos:.userInitiated)
    private var connection: SFTP?
    @Published private(set) var disconnected = false
    private let makeClient: () throws -> SFTP

    init(_ host: Host, factory: (() throws -> SFTP)? = nil) {
        self.host = host
        makeClient = factory ?? { try SFTP(host:host) }
    }
    func start() {
        if document == nil && remote.isEmpty && !busy && problem == nil { loadLocal(local); browse(".") }
    }
    func stop() {
        ticket = UUID()
        localToken = UUID()
        scanning = false
        connection?.stop()
        connection = nil
        busy = false
        progress.summary = ""
        progress.fraction = nil
    }
    func cancel() {
        stop()
        disconnected = true
        message = ""
        problem = uploading ? "Stopped. A hidden .part file may remain on the server." : "Canceled."
        if !uploading { loadLocal(local) }
    }
    func refresh() { browse(remote.isEmpty ? "." : remote) }

    static func sorted(_ entries:[Entry]) -> [Entry] {
        entries.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    func loadLocal(_ folder: URL) {
        if !disconnected { problem = nil }
        let token = UUID()
        localToken = token
        scanning = true
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result { () throws -> [Entry] in
                let keys: Set<URLResourceKey> = [.isDirectoryKey,.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
                let urls = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(keys))
                return Browser.sorted(urls.compactMap { url in
                    guard let values = try? url.resourceValues(forKeys:keys), values.isSymbolicLink != true,
                          values.isDirectory == true || values.isRegularFile == true else { return nil }
                    return Entry(name:url.lastPathComponent,folder:values.isDirectory == true,size:UInt64(values.fileSize ?? 0))
                })
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.localToken == token else { return }
                self.scanning = false
                switch result {
                case .success(let files): self.locals = files; self.local = folder
                case .failure(let error): self.problem = error.localizedDescription
                }
            }
        }
    }

    func edit(_ item:Entry) {
        guard !busy, document == nil, !item.folder, Entry.valid(item.name), !remote.isEmpty else { return }
        let path = (remote == "/" ? "/" : remote + "/") + item.name
        editRequest(path:path)
    }
    func saveDocument() {
        guard let draft = document, draft.dirty, !busy else { return }
        editRequest(path:draft.source.path,save:draft)
    }
    func dismissEditor() {
        guard !busy else { return }
        document = nil
        problem = nil
        message = ""
        if remote.isEmpty { start() }
        else if connection == nil { disconnected = true; problem = "Refresh to reconnect." }
    }
    private func editRequest(path:String,save:TextDraft? = nil,again:Bool = true) {
        let original = save?.source
        let contents = save?.view.string
        let token = UUID()
        ticket = token
        problem = nil
        uploading = save != nil
        let client:SFTP
        do { client = try connection ?? makeClient() }
        catch { disconnected = true; problem = error.localizedDescription; return }
        let fresh = connection == nil
        connection = client
        busy = true
        message = save == nil ? "Opening file…" : "Saving…"
        queue.async { [weak self] in
            do {
                if fresh { try client.connect() }
                let result: RemoteText
                if let original, let contents {
                    result = try client.saveText(contents,replacing:original)
                } else {
                    result = try client.readText(path)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ticket == token else { return }
                    self.busy = false
                    self.message = ""
                    self.disconnected = false
                    if let save {
                        save.saved(result)
                        if let index = self.entries.firstIndex(where: { $0.name == result.name }) {
                            self.entries[index] = Entry(name:result.name,folder:false,size:UInt64(result.bytes.count))
                        }
                    } else {
                        self.document = TextDraft(result)
                        if !client.atomicReplace { self.problem = "This server lacks atomic rename. Save a local copy." }
                    }
                }
            } catch {
                let lost = error is Offline || !client.reusable
                if lost { client.stop() }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ticket == token else { return }
                    self.busy = false
                    self.message = ""
                    if lost { self.connection = nil }
                    self.disconnected = lost
                    if again && !fresh && original == nil && error is Offline {
                        self.editRequest(path:path,again:false)
                    } else {
                        self.problem = error.localizedDescription
                    }
                }
            }
        }
    }

    func browse(_ path:String) { run(path:path) }
    func make(_ name:String) {
        guard Entry.valid(name), !remote.isEmpty else { return }
        run(path:remote,newFolder:name)
    }
    func copy(_ items:[Entry],upload:Bool) {
        guard !items.isEmpty, !remote.isEmpty, !scanning,
              items.allSatisfy({ Entry.valid($0.name) }) else { return }
        run(path:remote,items:items,upload:upload)
    }

    private func run(path:String,items:[Entry] = [],upload:Bool = false,newFolder:String? = nil,again:Bool = true) {
        guard !busy else { return }
        let directory = local
        let token = UUID()
        ticket = token
        uploading = upload
        busy = true
        problem = nil
        progress.summary = ""
        progress.fraction = nil
        let client:SFTP
        do { client = try connection ?? makeClient() }
        catch {
            busy = false
            disconnected = true
            problem = error.localizedDescription
            return
        }
        let fresh = connection == nil
        connection = client
        message = fresh ? "Connecting…" : "Reading folder…"
        queue.async { [weak self] in
            var finished = 0
            var created = false
            do {
                if fresh { try client.connect() }
                let full = try client.resolve(path)
                func child(_ name:String) -> String { (full == "/" ? "/" : full+"/")+name }
                if let name = newFolder {
                    try client.mkdir(child(name))
                    created = true
                }
                for (index,item) in items.enumerated() {
                    let prefix = items.count > 1 ? "\(index+1) of \(items.count) · " : ""
                    let title = prefix + (upload ? "Uploading " : "Downloading ") + item.name
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ticket == token else { return }
                        self.message = title
                        self.progress.fraction = item.folder ? nil : 0
                        self.progress.summary = ""
                    }
                    if item.folder {
                        try client.transferFolder(upload:upload,local:directory.appendingPathComponent(item.name,isDirectory:true),remote:child(item.name)) { files,bytes in
                            let amount = ByteCountFormatter.string(fromByteCount:Int64(clamping:bytes),countStyle:.file)
                            DispatchQueue.main.async { [weak self] in
                                if self?.ticket == token { self?.progress.summary = "\(files) files · " + amount }
                            }
                        }
                        finished += 1
                        continue
                    }
                    try client.transfer(upload:upload,local:directory.appendingPathComponent(item.name),remote:child(item.name)) { count,total in
                        DispatchQueue.main.async { [weak self] in
                            if self?.ticket == token { self?.progress.fraction = Double(count)/Double(max(1,total)) }
                        }
                    }
                    finished += 1
                }
                // Downloads only change the local side. Never turn a completed
                // download into an error by issuing another network request.
                let downloaded = !upload && !items.isEmpty
                let files = downloaded ? nil : try Browser.sorted(client.list(full))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ticket == token else { return }
                    if let files { self.remote = full; self.entries = files }
                    if downloaded { self.loadLocal(directory) }
                    self.busy = false
                    self.disconnected = false
                    self.progress.fraction = nil
                    if let first = items.first {
                        self.message = (upload ? "Uploaded " : "Downloaded ") + (items.count == 1 ? first.name : "\(items.count) items")
                    } else { self.message = newFolder == nil ? "" : "Folder created" }
                }
            } catch {
                // Reflect completed files even if a later file in the batch failed.
                let partial = upload && finished > 0 && finished < items.count && client.reusable
                    ? try? Browser.sorted(client.list(path)) : nil
                let lost = error is Offline || !client.reusable
                if lost { client.stop() }
                let count = finished
                let changed = created || count > 0
                let description: String
                if changed && count == items.count {
                    description = "Saved. Refresh failed. " + error.localizedDescription
                } else if items.indices.contains(count) {
                    let prefix = count > 0 ? "\(count) completed · " : ""
                    description = prefix + items[count].name + " · " + error.localizedDescription
                } else { description = error.localizedDescription }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ticket == token else { return }
                    if lost { self.connection = nil }
                    self.disconnected = lost
                    self.busy = false
                    self.progress.fraction = nil
                    if !fresh && again && items.isEmpty && newFolder == nil && error is Offline {
                        self.run(path:path,again:false)
                    } else {
                        if let partial { self.entries = partial }
                        if count > 0 && !upload { self.loadLocal(directory) }
                        self.problem = description
                        self.message = ""
                    }
                }
            }
        }
    }
}

// Keep transfer ticks out of both directory lists.
final class TransferProgress:ObservableObject {
    @Published var fraction:Double?
    @Published var summary = ""
}

private struct TransferMeter:View {
    @ObservedObject var progress:TransferProgress
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        if let fraction = progress.fraction {
            ProgressView(value:fraction).tint(accentInk).frame(width:104)
                .animation(reduce ? nil : .linear(duration:0.08),value:fraction)
            Text(fraction,format:.percent.precision(.fractionLength(0))).monospacedDigit()
        } else {
            ProgressView().controlSize(.small)
            if !progress.summary.isEmpty { Text(progress.summary).monospacedDigit().fixedSize() }
        }
    }
}

struct FileWorkspace: View {
    @ObservedObject var browser: Browser
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Group {
            if let draft = browser.document {
                RemoteEditor(browser:browser,draft:draft)
                    .transition(reduce ? .opacity : .opacity.combined(with:.offset(x:12)))
            } else {
                FilesView(browser:browser)
            }
        }.animation(reduce ? nil : .easeOut(duration:0.16),value:browser.document != nil)
    }
}

struct FilesView: View {
    @ObservedObject var browser:Browser
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var left = Set<Entry>()
    @State private var right = Set<Entry>()
    @State private var folder = ""
    @State private var creating = false
    @State private var pathInput = ""
    @State private var editingPath:Bool?
    @FocusState private var pathFocus:Bool?
    @State private var filter = ""
    @FocusState private var filtering:Bool
    private var blocked:Bool { browser.busy || browser.scanning }
    private var initial:Bool { browser.remote.isEmpty && (browser.busy || browser.disconnected) }

    var body:some View {
        Group {
            if initial {
                ConnectionState(host:browser.host,title:browser.busy ? "Opening files" : "SFTP disconnected",
                                busy:browser.busy,detail:browser.busy ? "" : browser.problem ?? "") {
                    if browser.busy {
                        Button("Cancel") { browser.cancel() }.buttonStyle(ActionStyle())
                    } else {
                        Button("Reconnect",systemImage:"arrow.clockwise") { browser.refresh() }
                            .buttonStyle(ActionStyle(primary:true)).keyboardShortcut("r")
                    }
                }
            } else {
                VStack(spacing:0) {
                    HStack(spacing:10) {
                        Text("Files").font(.system(size:21,weight:.semibold)).tracking(-0.5)
                        Spacer()
                        HStack(spacing:8) {
                            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                            TextField("Filter both folders",text:$filter).focused($filtering)
                                .textFieldStyle(.plain).onExitCommand { filter = ""; filtering = false }
                            if !filter.isEmpty {
                                Button { filter = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                            }
                        }.padding(.horizontal,11).frame(width:218,height:32)
                            .background(insetFill,in:RoundedRectangle(cornerRadius:10))
                            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(filtering ? accentInk.opacity(0.6) : .clear))
                        Button("Find Files") { filtering = true }.keyboardShortcut("f").frame(width:0,height:0).opacity(0)
                        IconButton(icon:browser.hidden ? "eye.fill" : "eye.slash",label:browser.hidden ? "Hide hidden files" : "Show hidden files",active:browser.hidden) {
                            browser.hidden.toggle()
                        }.keyboardShortcut(".",modifiers:[.command,.shift])
                        IconButton(icon:"arrow.clockwise",label:"Refresh  ⌘R") {
                            browser.loadLocal(browser.local)
                            browser.refresh()
                        }.keyboardShortcut("r").disabled(blocked)
                    }.padding(.horizontal,22).frame(height:62)
                    HStack(spacing:12) {
                        pane(true,selection:$left)
                        pane(false,selection:$right)
                    }.padding(.horizontal,16).disabled(blocked)
                    status
                }
            }
        }
        .onAppear { browser.start() }
        .onChange(of:browser.busy) { if browser.busy { editingPath = nil } }
        .onChange(of:browser.local) { left.removeAll(); filter = "" }
        .onChange(of:browser.locals) { left.formIntersection(browser.locals) }
        .onChange(of:browser.entries) { right.formIntersection(browser.entries) }
        .onChange(of:browser.remote) { right.removeAll(); filter = "" }
        .onChange(of:browser.hidden) { left.removeAll(); right.removeAll() }
        .onChange(of:filter) { left.removeAll(); right.removeAll() }
        .alert("New Remote Folder",isPresented:$creating) {
            TextField("Folder name",text:$folder)
            Button("Cancel",role:.cancel) { folder = "" }
            Button("Create") { browser.make(folder); folder = "" }.disabled(!Entry.valid(folder))
        }
    }

    private var status:some View {
        HStack(spacing:10) {
            if browser.busy {
                TransferMeter(progress:browser.progress)
            } else if browser.problem != nil {
                Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
            } else if !browser.message.isEmpty {
                Image(systemName:"checkmark.circle").foregroundStyle(accentInk)
            } else {
                Image(systemName:"lock").foregroundStyle(.secondary)
            }
            let label = browser.problem ?? (browser.message.isEmpty ? browser.host.endpoint : browser.message)
            Text(label).foregroundStyle(browser.problem == nil ? Color(white:0.71) : .orange)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(label)
            Spacer(minLength:4)
            if browser.busy { Button("Cancel") { browser.cancel() } }
            else if browser.disconnected { Button("Reconnect") { browser.refresh() } }
            else if browser.problem != nil || !browser.message.isEmpty {
                Button { browser.problem = nil; browser.message = "" } label: { Image(systemName:"xmark") }.help("Dismiss")
            } else {
                Text(left.contains(where:\.folder) || right.contains(where:\.folder) ? "Folders include hidden files" : "Double-click remote text to edit").foregroundStyle(.secondary)
            }
        }.buttonStyle(QuietButton()).font(.system(size:12)).padding(.horizontal,23).frame(minHeight:43)
    }

    private func jump(_ local:Bool,_ path:String) {
        editingPath = nil
        guard !path.isEmpty else { return }
        if local {
            let value = (path as NSString).expandingTildeInPath
            browser.loadLocal(URL(fileURLWithPath:value,isDirectory:true,relativeTo:browser.local).standardizedFileURL)
        } else if path == "~" || path.hasPrefix("~/") {
            browser.browse(path.count <= 2 ? "." : String(path.dropFirst(2)))
        } else {
            browser.browse(path.hasPrefix("/") || browser.remote.isEmpty ? path : browser.remote + "/" + path)
        }
    }

    private func location(_ local:Bool,_ path:String) -> some View {
        HStack(spacing:9) {
            Button { navigate(local,"..") } label: { Image(systemName:"arrow.up").frame(width:23,height:25) }
                .buttonStyle(.plain).disabled(path.isEmpty || path == "/").help("Parent folder")
            Divider().frame(height:15)
            if editingPath == local {
                TextField("Path",text:$pathInput).focused($pathFocus,equals:local)
                    .onAppear { pathFocus = local }
                    .onChange(of:pathFocus) { if pathFocus == nil && editingPath == local { editingPath = nil } }
                    .textFieldStyle(.plain).onSubmit { jump(local,pathInput) }.onExitCommand { editingPath = nil }
            } else {
                Button { pathInput = path; editingPath = local } label: {
                    Text(path.isEmpty ? "Home" : path).lineLimit(1).truncationMode(.head)
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Go to folder · "+path)
                    .keyboardShortcut("l",modifiers:local ? [.command,.shift] : [.command])
            }
        }.font(.system(size:12,design:.monospaced)).foregroundStyle(Color(white:0.83))
            .padding(.horizontal,10).frame(height:34)
            .background(.black.opacity(0.21),in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(editingPath == local ? accentInk.opacity(0.6) : .white.opacity(0.05)))
    }
    private func pane(_ local:Bool,selection:Binding<Set<Entry>>) -> some View {
        let path = local ? browser.local.path : browser.remote
        let entries = local ? browser.locals : browser.entries
        let rows = entries.filter { (browser.hidden || !$0.name.hasPrefix(".")) && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)) }
        let selected = selection.wrappedValue
        let title = local ? "Upload" : "Download"
        return VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:local ? "desktopcomputer" : "externaldrive.connected.to.line.below")
                    .font(.system(size:15,weight:.medium)).foregroundStyle(local ? Color(white:0.82) : accentInk)
                Text(local ? "This Mac" : browser.host.title).font(.system(size:15,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                if local {
                    IconButton(icon:"folder",label:"Choose local folder") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.directoryURL = browser.local
                        if panel.runModal() == .OK, let url = panel.url { browser.loadLocal(url) }
                    }
                } else {
                    IconButton(icon:"folder.badge.plus",label:"New remote folder") { creating = true }.disabled(path.isEmpty)
                }
            }.padding(.horizontal,17).frame(height:53)
            location(local,path).padding(.horizontal,12).padding(.bottom,11)
            Divider()
            List(rows,selection:selection) { e in
                HStack(spacing:10) {
                    Image(systemName:symbol(e)).foregroundStyle(e.folder ? accentInk : Color(white:0.69)).frame(width:19)
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:2)
                    if e.folder { Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(.tertiary) }
                    else { Text(ByteCountFormatter.string(fromByteCount:Int64(clamping:e.size),countStyle:.file))
                            .font(.system(size:11.5)).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
                }.padding(.vertical,6).contentShape(Rectangle()).tag(e).help(e.name)
            }.listStyle(.inset).scrollContentBackground(.hidden)
                .contextMenu(forSelectionType:Entry.self) { items in
                    if items.count == 1, let e = items.first {
                        if e.folder { Button("Open") { navigate(local,e.name) } }
                        else if !local { Button("Edit file") { browser.edit(e) } }
                        Button("Copy path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString((path as NSString).appendingPathComponent(e.name),forType:.string)
                        }
                    }
                    if !items.isEmpty {
                        Button(title) { browser.copy(rows.filter(items.contains),upload:local) }.disabled(browser.remote.isEmpty)
                    }
                } primaryAction: { items in
                    guard items.count == 1, let e = items.first else { return }
                    if e.folder { navigate(local,e.name) }
                    else if !local { browser.edit(e) }
                }
                .overlay {
                    if rows.isEmpty && !blocked {
                        Text(!filter.isEmpty ? "No matches" : entries.isEmpty ? "Empty folder" : "Only hidden files")
                            .foregroundStyle(.secondary)
                    }
                }
            Divider()
            HStack(spacing:7) {
                Text(selected.isEmpty ? (rows.count == 1 ? "1 item" : "\(rows.count) items") : "\(selected.count) selected")
                    .monospacedDigit().font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength:2)
                if !local, selected.count == 1, let e = selected.first, !e.folder {
                    Button("Edit",systemImage:"pencil") { browser.edit(e) }.buttonStyle(QuietButton())
                }
                Button {
                    browser.copy(rows.filter(selected.contains),upload:local)
                } label: {
                    Label(title,systemImage:local ? "arrow.right" : "arrow.left").fixedSize()
                }.buttonStyle(ActionStyle(primary:true))
                    .disabled(selected.isEmpty || browser.remote.isEmpty)
            }.frame(height:55).padding(.horizontal,14)
        }.frame(maxWidth:.infinity)
            .background(Color(red:0.094,green:0.105,blue:0.13))
            .clipShape(RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.white.opacity(0.075)).allowsHitTesting(false))
    }
    private func symbol(_ entry:Entry) -> String {
        if entry.folder { return "folder.fill" }
        switch (entry.name as NSString).pathExtension.lowercased() {
        case "zip","tar","gz","bz2","xz": return "doc.zipper"
        case "png","jpg","jpeg","webp": return "photo"
        case "swift","js","py","json","html","css","sh","ts","go": return "chevron.left.forwardslash.chevron.right"
        default: return "doc.text"
        }
    }
    private func navigate(_ local:Bool,_ name:String) {
        if local { browser.loadLocal(name == ".." ? browser.local.deletingLastPathComponent() : browser.local.appendingPathComponent(name,isDirectory:true)) }
        else { browser.browse((browser.remote == "/" ? "/" : browser.remote+"/")+name) }
    }
}
