import SwiftUI

// Retain TextKit's undo history, selection and scroll position across tab changes.
final class TextDraft: NSObject, ObservableObject, NSTextViewDelegate {
    private(set) var source: RemoteText
    @Published private(set) var dirty = false
    @Published private(set) var cursor = "Ln 1   Col 1"
    @Published private(set) var didSave = false
    let scroll = NSScrollView()
    let view = CodeView()
    private var update: DispatchWorkItem?

    init(_ source:RemoteText) {
        self.source = source
        super.init()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.usesFindBar = true
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width:64,height:19)
        view.drawsBackground = false
        view.textColor = NSColor(white:0.93,alpha:1)
        view.insertionPointColor = NSColor(accentInk)
        view.font = .monospacedSystemFont(ofSize:14,weight:.regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.tabStops = []
        paragraph.defaultTabInterval = ("    " as NSString).size(withAttributes:[.font:view.font!]).width
        view.defaultParagraphStyle = paragraph
        view.highlight = ["conf","config","ini","toml","yaml","yml","json","env","properties","sh"].contains((source.name as NSString).pathExtension.lowercased()) || source.name.hasPrefix(".env")
        if source.text.contains("\r\n") { view.newline = "\r\n" }
        view.string = source.text
        view.setSelectedRange(NSRange(location:0,length:0))
        view.tintCode()
        view.delegate = self
        scroll.documentView = view
    }

    private var tintPending = false
    func textDidChange(_ notification:Notification) {
        tintPending = true
        if !dirty { dirty = true }
        if didSave { didSave = false }
        refresh()
    }
    func textViewDidChangeSelection(_ notification:Notification) { refresh() }
    private func refresh() {
        update?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.tintPending {
                self.tintPending = false
                self.view.tintCode()
                if self.dirty && self.view.string.utf8.elementsEqual(self.source.bytes) { self.dirty = false }
            }
            self.cursor = self.view.position()
        }
        update = task
        DispatchQueue.main.asyncAfter(deadline:.now()+0.12,execute:task)
    }
    func saved(_ result:RemoteText) {
        source = result
        dirty = !view.string.utf8.elementsEqual(result.bytes)
        didSave = !dirty
    }
    func find() {
        let menu = NSMenuItem()
        menu.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        view.performTextFinderAction(menu)
    }
}

private struct CodeSurface:NSViewRepresentable {
    let draft:TextDraft
    let busy:Bool
    func makeNSView(context:Context) -> NSScrollView {
        DispatchQueue.main.async {
            if let window = draft.view.window, window.attachedSheet == nil { window.makeFirstResponder(draft.view) }
        }
        return draft.scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        draft.view.isEditable = !busy
    }
}

struct RemoteEditor:View {
    @ObservedObject var browser:Browser
    @ObservedObject var draft:TextDraft
    @State private var discard = false
    @State private var exporting = false
    @State private var copy:LocalCopy?
    @State private var exportError:String?
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:11) {
                Button { if draft.dirty { discard = true } else { browser.dismissEditor() } } label: {
                    Label("Files",systemImage:"chevron.left")
                }.buttonStyle(QuietButton()).disabled(browser.busy)
                Divider().frame(height:20)
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:7) {
                        Text(draft.source.name).font(.system(size:14,weight:.semibold))
                        if draft.dirty { Circle().fill(accentInk).frame(width:7,height:7).accessibilityLabel("Unsaved") }
                    }
                    Text(browser.host.title + "  ·  " + draft.source.path).font(.system(size:11.5,design:.monospaced))
                        .foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle).help(draft.source.path)
                Spacer()
                IconButton(icon:"magnifyingglass",label:"Find  ⌘F") { draft.find() }.keyboardShortcut("f")
                IconButton(icon:"square.and.arrow.down",label:"Save a local copy") { copy = LocalCopy(bytes:Data(draft.view.string.utf8)); exporting = true }
                if browser.busy {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { browser.cancel() }.buttonStyle(QuietButton())
                } else {
                    Button("Save") { browser.saveDocument() }.buttonStyle(ActionStyle(primary:true))
                        .keyboardShortcut("s").disabled(!draft.dirty).help("Save to server  ⌘S")
                }
            }.padding(.horizontal,16).frame(height:65)
            Divider()
            CodeSurface(draft:draft,busy:browser.busy).background(Color(nsColor:Shell.background))
            Divider()
            HStack(spacing:14) {
                if let warning = browser.problem ?? exportError {
                    Label(warning,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                        .lineLimit(3).help(warning).textSelection(.enabled)
                } else {
                    Text(browser.busy ? "Saving…" : draft.dirty ? "Unsaved changes" : draft.didSave ? "Saved" : "UTF-8")
                        .foregroundStyle(draft.dirty ? accentInk : .secondary)
                }
                Spacer()
                Text(draft.cursor).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }.font(.system(size:12)).padding(.horizontal,21).padding(.vertical,10)
        }
        .alert("Discard unsaved edits?",isPresented:$discard) {
            Button("Keep editing",role:.cancel) {}
            Button("Discard",role:.destructive) { browser.dismissEditor() }
        } message: { Text(draft.source.name) }
        .fileExporter(isPresented:$exporting,document:copy,
                      contentType:.data,defaultFilename:draft.source.name) { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
    }
}

import UniformTypeIdentifiers
private struct LocalCopy:FileDocument {
    static var readableContentTypes:[UTType] { [.data] }
    let bytes:Data
    init(bytes:Data) { self.bytes = bytes }
    init(configuration:ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:bytes)
    }
}
