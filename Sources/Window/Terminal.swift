import SwiftUI
import SwiftTerm

final class SessionTerminal: LocalProcessTerminalView {
    weak var owner: Shell?

    override func dataReceived(slice:ArraySlice<UInt8>) {
        if !slice.isEmpty, let owner, owner.waiting { owner.waiting = false }
        super.dataReceived(slice:slice)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let owner, !owner.closed else { return }
            owner.start()
            if !owner.denied && window.attachedSheet == nil { window.makeFirstResponder(self) }
        }
    }
}

final class Shell: ObservableObject, TerminalViewDelegate {
    static let background = NSColor(rgb:0x0D1118)
    static let defaultSize = 16
    static let fontKey = "terminalPointSize"
    static func textSize(_ value:Int) -> Int { min(32,max(11,value)) }
    private(set) var closed = false
    let view = SessionTerminal(frame: NSRect(x: 0, y: 0, width: 840, height: 560))
    @Published var waiting = false
    @Published var ended = false
    @Published var showingOutput = false
    var showingEnd:Bool { ended && !showingOutput }
    var reason:String {
        if denied { return "Sign-in failed" }
        if failureLine.isEmpty { return "Session ended" }
        let line = failureLine.lowercased()
        if line.contains("timed out") { return "Connection timed out" }
        if line.contains("could not resolve") { return "Host not found" }
        if line.contains("connection refused") { return "Connection refused" }
        if line.contains("host key") || line.contains("identification has changed") { return "Verify host identity" }
        return "Disconnected"
    }
    @Published var failureLine = ""
    var denied:Bool { ended && Self.rejection(in:failureLine) != nil }
    static func rejection(in output:String) -> String? {
        // SwiftTerm serializes wrapped rows with newlines.
        let lines = output.split(whereSeparator: { $0.isNewline })
        guard lines.last?.hasSuffix(").") == true else { return nil }
        var candidate = ""
        for line in lines.suffix(6).reversed() {
            candidate = line + candidate
            if candidate.contains(": Permission denied (") {
                return String(candidate.suffix(512))
            }
        }
        return nil
    }
    var started = false
    private var broker:PasswordBroker?
    let host: Host?
    let retrying:Bool
    init(_ host: Host?,retrying:Bool = false) {
        self.retrying = retrying
        self.host = host
        waiting = host != nil
        view.terminalDelegate = self
        view.processDelegate = self
        view.appearance = NSAppearance(named:.darkAqua)
        view.subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
        view.owner = self
        view.changeScrollback(Preferences.integer("terminalRows",10000,1000...50000))
        apply(size:Preferences.integer(Self.fontKey,Self.defaultSize,11...32),
              face:UserDefaults.standard.string(forKey:"terminalTypeface") ?? "SF Mono",
              spacing:Preferences.integer("terminalSpacing",116,100...140), theme:.current)
    }

    private var currentFace = ""
    private var currentTheme:TerminalTheme?
    func apply(size:Int,face:String,spacing:Int,theme:TerminalTheme) {
        let height = CGFloat(spacing)/100
        if view.lineSpacing != height { view.lineSpacing = height }
        if currentFace != face || view.font.pointSize != CGFloat(Self.textSize(size)) {
            currentFace = face
            view.font = Preferences.font(size,face)
        }
        guard currentTheme != theme else { return }
        currentTheme = theme
        view.nativeBackgroundColor = theme.background
        view.nativeForegroundColor = NSColor(rgb:0xEBEFF7)
        view.caretColor = NSColor(rgb:theme.colors[12])
        view.caretTextColor = theme.background
        view.selectedTextBackgroundColor = NSColor(rgb:0x35537C)
        view.selectedTextForegroundColor = .white
        let palette = theme.colors
        view.installColors(palette.map { value in
            SwiftTerm.Color(red8:UInt16(value >> 16),green8:UInt16((value >> 8) & 255),blue8:UInt16(value & 255))
        })
    }

    func find(_ action:NSFindPanelAction) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        view.performFindPanelAction(item)
    }

    func start() {
        guard !started, !closed else { return }
        started = true
        var env = ProcessInfo.processInfo.environment.merging(["TERM":"xterm-256color","COLORTERM":"truecolor"]) { _,b in b }
        do {
            let args = try host?.arguments(files: false) ?? ["-l"]
            if let host, host.credential != nil {
                broker = try PasswordBroker(host)
                env = host.askEnvironment(env,broker:broker)
            }
            view.startProcess(executable: host == nil ? "/bin/zsh" : "/usr/bin/ssh", args: args,
                environment: env.map { "\($0.key)=\($0.value)" }, currentDirectory: NSHomeDirectory())
            guard view.process.running else { throw Failure("Couldn’t start the terminal process.") }
            broker?.attach(view.process.shellPid)
        } catch {
            broker?.stop()
            failureLine = error.localizedDescription
            ended = true
            waiting = false
            view.feed(text:failureLine)
        }
    }
    func stop() {
        guard !closed else { return }
        closed = true
        broker?.stop()
        if view.process.running {
            let pid = view.process.shellPid
            // Interactive zsh can ignore TERM. HUP emulates closing its tty.
            if host == nil && pid > 0 { _ = kill(pid,SIGHUP) }
            view.terminate()
            if pid > 0 {
                DispatchQueue.global(qos:.utility).async { _ = waitpid(pid,nil,0) }
            }
        }
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { if !ended && !closed && view.process.running { view.send(source: source, data: data) } }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func scrolled(source: TerminalView, position: Double) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func clipboardCopy(source: TerminalView, content: Data) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String:String]) {}
}
extension Shell: LocalProcessTerminalViewDelegate {
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            self.broker?.stop()
            self.waiting = false
            // SwiftTerm reports waitpid status on macOS. Allow queued PTY
            // output to drain before classifying an OpenSSH failure.
            if self.host != nil && (exitCode == 255 || exitCode == 255 << 8) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.07) { [weak self] in
                    guard let self else { return }
                    let terminal = self.view.getTerminal()
                    let end = terminal.buffer.y
                    let tail = (max(0,end-7)...end).compactMap {
                        terminal.getLine(row:$0)?.translateToString(trimRight:true)
                    }.joined(separator:"\n")
                    let finalLine = tail.split(whereSeparator: { $0.isNewline }).last.map(String.init)
                    self.failureLine = Self.rejection(in:tail) ?? finalLine ?? "The SSH connection closed."
                    self.ended = true
                }
            } else { self.ended = true }
        }
    }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
}

struct Console: NSViewRepresentable {
    let shell: Shell
    @AppStorage(Shell.fontKey) private var size = Shell.defaultSize
    @AppStorage("terminalTheme") private var theme = TerminalTheme.harbor.rawValue
    @AppStorage("terminalTypeface") private var face = "SF Mono"
    @AppStorage("terminalSpacing") private var spacing = 116
    func makeNSView(context: Context) -> SessionTerminal { shell.view }
    func updateNSView(_ view: SessionTerminal, context: Context) {
        shell.apply(size:size,face:face,spacing:spacing,theme:TerminalTheme(rawValue:theme) ?? .harbor)
    }
}
