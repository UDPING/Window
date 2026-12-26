import LoginPrompt
import AppKit

// End any outstanding challenge along with its SSH process.
let parent = getppid()
guard parent > 1 else { exit(1) }
let monitor = DispatchSource.makeProcessSource(identifier:parent,eventMask:.exit,queue:.global())
monitor.setEventHandler { exit(1) }
monitor.resume()
guard getppid() == parent else { exit(1) }

let env = ProcessInfo.processInfo.environment
var unavailable = false
let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
if let path = env["WINDOW_SOCKET"], let user = env["WINDOW_USER"],
   LoginPrompt.requestsPassword(prompt,user:user.isEmpty ? NSUserName() : user,mode:env["SSH_ASKPASS_PROMPT"]) {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    address.sun_len = UInt8(len)
    guard path.utf8.count < MemoryLayout.size(ofValue:address.sun_path) else { exit(1) }
    withUnsafeMutableBytes(of:&address.sun_path) { $0.copyBytes(from:path.utf8) }
    let fd = socket(AF_UNIX,SOCK_STREAM,0)
    if fd >= 0 {
        let connected = withUnsafePointer(to:&address) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { connect(fd,$0,len) }
        }
        if connected == 0 {
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            if let data = try? handle.readToEnd(), !data.isEmpty {
                if data.first == 1 && data.count > 1 {
                    FileHandle.standardOutput.write(data.dropFirst() + Data([10]))
                    exit(0)
                }
                unavailable = true
            }
        } else { close(fd) }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let alert = NSAlert()
alert.messageText = "Window · " + (env["WINDOW_HOST"] ?? "")
alert.informativeText = unavailable ? "Keychain access failed. Enter a password for this session only.\n\n" + prompt : prompt
let confirm = env["SSH_ASKPASS_PROMPT"] == "confirm" || prompt.contains("(yes/no")
let field = NSSecureTextField(frame:NSRect(x:0,y:0,width:360,height:24))
if !confirm {
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
}
alert.addButton(withTitle: confirm ? "Trust Host" : "Continue")
alert.addButton(withTitle:"Cancel").keyEquivalent = "\u{1b}"
app.activate(ignoringOtherApps:true)
guard alert.runModal() == .alertFirstButtonReturn else { exit(1) }
print(confirm ? "yes" : field.stringValue)
