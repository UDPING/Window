import Darwin
import LoginPrompt
import Testing
import Foundation
@testable import Window

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
    return url
}

@Test func storage() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let library = Library(url: root.appendingPathComponent("hosts.json"))
    let h = Host(name:"Build",address:"::1",user:"tester",port:"2222",group:"Lab")
    try library.save([h])
    #expect(try library.load() == [h])
    #expect(try h.arguments(files:true).suffix(3) == ["--","::1","sftp"])
    for address in ["","-x","user@host","host\nmore","a;echo"] {
        #expect(!Host(address:address).valid)
    }
    #expect(!Host(address:"server",port:"65536").valid)
    #expect(!Entry.valid("../escape"))
    #expect(!Entry.valid(".."))
}
@Test func truncated() throws {
    var p = Packet(data:Data([0,0,1,0]))
    #expect(throws:Failure.self) { try p.bytes() }
}
@Test func roundTrip() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let s = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try s.connect()
    defer { s.stop() }
    let path = try s.resolve(".")
    try s.mkdir(path + "/folder ü")
    #expect(try s.list(path).first?.folder == true)
    for n in [0,1,32768,8_388_713] {
        let bytes = Data((0..<n).lazy.map { UInt8(truncatingIfNeeded:$0 ^ ($0 >> 14)) })
        let src = root.appendingPathComponent("original")
        let dst = root.appendingPathComponent("copy-\(n)")
        try bytes.write(to:src)
        let remote = path + "/folder ü/it's $test \(n)"
        try s.transfer(upload:true,local:src,remote:remote) { _,_ in }
        try s.transfer(upload:false,local:dst,remote:remote) { _,_ in }
        #expect(try Data(contentsOf:dst) == bytes)
        try Data([7]).write(to:src)
        #expect(throws:Failure.self) { try s.transfer(upload:true,local:src,remote:remote) { _,_ in } }
        #expect(try Data(contentsOf:URL(fileURLWithPath:remote)) == bytes)
        #expect(throws:Failure.self) { try s.transfer(upload:false,local:dst,remote:remote) { _,_ in } }
    }
    #expect(try s.list(path+"/folder ü").count == 4)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["WINDOW_TEST_DIR"] != nil))
func loopback() throws {
    let env = ProcessInfo.processInfo.environment
    let dir = env["WINDOW_TEST_DIR"]!
    let h = Host(address:"127.0.0.1",port:env["WINDOW_TEST_PORT"]!,key:dir+"/client")
    let isolated = ["-F","/dev/null","-o","UserKnownHostsFile="+dir+"/known","-o","BatchMode=yes"]
    let ssh = Process()
    ssh.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
    ssh.arguments = try isolated + h.arguments(files:false) + ["printf shell-ok"]
    let output = Pipe()
    ssh.standardOutput = output
    ssh.standardInput = FileHandle.nullDevice
    try ssh.run()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    ssh.waitUntilExit()
    #expect(ssh.terminationStatus == 0)
    #expect(String(decoding:result,as:UTF8.self).contains("shell-ok"))
    let client = try SFTP(host:h)
    client.process.arguments = try isolated + h.arguments(files:true)
    try client.connect()
    defer { client.stop() }
    let root = try client.resolve(".")
    #expect(root == dir)
    let src = URL(fileURLWithPath:dir+"/source")
    let dst = URL(fileURLWithPath:dir+"/copy")
    let sample = Data(repeating:0x61,count:4_194_311)
    try sample.write(to:src)
    let remote = dir+"/upload"
    try client.transfer(upload:true,local:src,remote:remote) { _,_ in }
    try client.transfer(upload:false,local:dst,remote:remote) { _,_ in }
    #expect(try Data(contentsOf:dst) == sample)
    #expect(try client.list(dir).contains { $0.name == "upload" })
    let file = URL(fileURLWithPath:dir+"/app.conf")
    try Data("port=8080\n".utf8).write(to:file)
    let before = try client.readText(file.path)
    let after = try client.saveText("port=9080\n",replacing:before)
    #expect(try client.readText(file.path) == after)
    try checkFolders(client,URL(fileURLWithPath:dir))
    #expect(try Data(contentsOf:file) == Data("port=9080\n".utf8))
    client.stop()
    #expect(throws:(any Error).self) { try client.list(dir) }
}

@Test func quickConnect() {
    #expect(Host.destination("ssh dev@build.example:2244")?.port == "2244")
    #expect(Host.destination("ssh://user@[2001:db8::1]:22")?.address == "2001:db8::1")
    #expect(Host.destination("my-alias")?.address == "my-alias")
    for raw in ["host:0","-v","dev@","@host","ssh -v host","user:password@host","host:"] {
        #expect(Host.destination(raw) == nil)
    }
}

@Test func cancellation() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let client = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try client.connect()
    let src = root.appendingPathComponent("large")
    try Data(repeating:42,count:2_097_153).write(to:src)
    let dst = root.appendingPathComponent("partial")
    #expect(throws:(any Error).self) {
        try client.transfer(upload:false,local:dst,remote:src.path) { _,_ in client.stop() }
    }
    #expect(!FileManager.default.fileExists(atPath:dst.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path) == ["large"])
}

private final class MemoryVault:PasswordStore {
    var entries = [UUID:String]()
    func insert(_ password:String,for host:Window.Host) throws { entries[host.credential!] = password }
    func remove(_ host:Window.Host) throws { entries[host.credential!] = nil }
}

@Test func passwordLifecycle() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let lib = Library(url:root.appendingPathComponent("hosts.json"))
    let vault = MemoryVault()
    let app = Workspace(library:lib,passwords:vault)
    let first = try app.commit(Host(address:"a.example",user:"test"),password:"test-secret",clear:false)
    #expect(try lib.load() == [first])
    #expect(!(try String(contentsOf:lib.url,encoding:.utf8)).contains("test-secret"))
    #expect(!first.askEnvironment([:],broker:nil).values.contains("test-secret"))
    var edit = first
    edit.name = "Test"
    let same = try app.commit(edit,password:"",clear:false)
    #expect(same.credential == first.credential)
    var new = try app.commit(same,password:"replacement",clear:false)
    #expect(vault.entries.count == 1)
    #expect(new.credential != first.credential)
    new.address = "other.example"
    let moved = try app.commit(new,password:"",clear:false)
    #expect(moved.credential == nil && vault.entries.count == 1)
    var back = moved
    back.address = "a.example"
    let restored = try app.commit(back,password:"",clear:false)
    #expect(restored.credential == new.credential)
    let replaced = try app.commit(moved,password:"test",clear:false)
    app.remove(replaced)
    #expect(vault.entries.isEmpty)
    #expect(try lib.load().isEmpty)
}

@Test func tabClose() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let app = Workspace(library:Library(url:root.appendingPathComponent("hosts.json")))
    for i in 1...4 { app.open(Host(address:"test-\(i)"),files:true) }
    let tabs = app.sessions
    app.active = tabs[1].id
    app.close(tabs[1])
    #expect(app.active == tabs[2].id)
    app.close(tabs[0])
    #expect(app.active == tabs[2].id)
    app.close(tabs[3])
    app.close(tabs[2])
    #expect(app.active == nil)
}

@Test(.enabled(if:ProcessInfo.processInfo.environment["WINDOW_PASSWORD_FIXTURE"] != nil))
func savedLogin() throws {
    let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["WINDOW_PASSWORD_FIXTURE"]!)
    func fixture(_ name:String) throws -> String { try String(contentsOf:root.appendingPathComponent(name),encoding:.utf8) }
    let host = Host(address:"127.0.0.1",user:"demo",port:try fixture("port"),credential:UUID())
    let store = Keychain()
    try store.insert(try fixture("sample"),for:host)
    defer { try? store.remove(host) }
    let options = ["-F","/dev/null","-o","UserKnownHostsFile="+root.appendingPathComponent("known").path]
    let broker = try PasswordBroker(host)
    let ssh = Process()
    ssh.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
    ssh.arguments = try options + host.arguments(files:false)
    ssh.environment = host.askEnvironment(ProcessInfo.processInfo.environment,broker:broker)
    ssh.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    ssh.standardOutput = pipe
    try ssh.run()
    broker.attach(ssh.processIdentifier)
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    ssh.waitUntilExit()
    try #require(String(decoding:output,as:UTF8.self).contains("auth-ok"))
    let client = try SFTP(host:host)
    defer { client.stop() }
    client.process.arguments = try options + host.arguments(files:true)
    try client.connect()
    #expect(try client.resolve(".") == "/")
}

@Test func passwordChallenges() {
    for prompt in ["Password: ","demo@server's password: ","(demo@server) Password: ","(demo@::1) password:"] {
        #expect(LoginPrompt.requestsPassword(prompt,user:"demo",mode:nil))
    }
    for prompt in ["(demo@server) Verification code:","(admin@server) Password:", "Enter passphrase for key:", "New password:", "Password: \nOTP:", "(demo@server) Password + OTP:"] {
        #expect(!LoginPrompt.requestsPassword(prompt,user:"demo",mode:nil))
    }
    #expect(!LoginPrompt.requestsPassword("Password:",user:"demo",mode:"confirm"))
}

@Test func legacyHost() throws {
    let host = Host(name:"Existing",address:"server",credential:UUID())
    var object = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(host)) as? [String:Any])
    object["favorite"] = true
    let restored = try JSONDecoder().decode(Window.Host.self,from:JSONSerialization.data(withJSONObject:object))
    #expect(restored == host)
}

@Test func loginFailureMessage() {
    let failure = "demo@host: Permission denied (publickey,keyboard-interactive)."
    #expect(Shell.rejection(in:failure+"\n\n") == failure)
    #expect(Shell.rejection(in:"banner\n"+failure.replacingOccurrences(of:"keyboard-",with:"keyboard-\n")) == failure)
    #expect(Shell.rejection(in:"cat: private.txt: Permission denied") == nil)
    #expect(Shell.rejection(in:"Connection timed out") == nil)
}

@Test func pastedEndpoints() throws {
    let source = Host(address:" ssh://demo@[2001:db8::1]:2200/ ",group:" Lab ",credential:UUID())
    let clean = source.normalized
    #expect(clean.valid && clean.endpoint == "demo@[2001:db8::1]:2200")
    #expect(clean.credential == nil && clean.group == "Lab")
    #expect(Host(address:"server",user:"test",port:"2022").normalized.endpoint == "test@server:2022")
    for value in ["demo@@host","abc:def:4","[example.com]:22","ssh example.com ls","host:+22","[-a]","foo:22:23"] {
        #expect(Host.destination(value) == nil)
    }
    #expect(Shell.textSize(0) == 11)
    #expect(Shell.textSize(40) == 32)
    let args = try clean.arguments(files:true)
    #expect(args.contains("StrictHostKeyChecking=ask"))
    #expect(args.contains("ForkAfterAuthentication=no"))
    #expect(args.contains("StdinNull=no"))
}

@Test func closeWhileSwitching() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let app = Workspace(library:Library(url:root.appendingPathComponent("hosts.json")))
    app.open(Host(address:"local"),files:true)
    app.switching = true
    #expect(app.closeCurrent())
    #expect(!app.switching && app.sessions.count == 1)
    let session = try #require(app.current)
    app.select("All hosts")
    #expect(app.closeCurrent())
    #expect(app.sessions.count == 1)
    app.active = session.id
    #expect(app.closeCurrent())
    #expect(app.sessions.isEmpty)
    #expect(!app.closeCurrent())
}

@MainActor @Test func browserRecovery() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let local = root.appendingPathComponent("local",isDirectory:true)
    let remote = root.appendingPathComponent("remote",isDirectory:true)
    for folder in [local,remote] { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true) }
    let names = ["one.txt","two.bin"]
    for name in names { try Data(name.utf8).write(to:local.appendingPathComponent(name)) }
    var clients = [SFTP]()
    let browser = Browser(Host(address:"test")) {
        let client = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:remote)
        clients.append(client)
        return client
    }
    defer { browser.stop() }
    func settle() async throws {
        for _ in 0..<500 {
            if !browser.scanning && !browser.busy { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Failure("Browser operation timed out.")
    }
    browser.local = local
    browser.start()
    try await settle()
    #expect(browser.locals.count == 2 && browser.problem == nil)
    let path = browser.remote
    browser.browse(path+"/missing")
    try await settle()
    #expect(browser.problem != nil && !browser.disconnected && browser.remote == path)
    browser.copy(browser.locals,upload:true)
    try await settle()
    #expect(browser.problem == nil && browser.entries.count == 2)
    browser.copy(browser.locals,upload:true)
    try await settle()
    #expect(browser.problem != nil && !browser.disconnected)
    browser.copy(browser.entries,upload:false)
    try await settle()
    #expect(browser.problem != nil && !browser.disconnected)
    #expect(clients.count == 1)
    let output = root.appendingPathComponent("downloads",isDirectory:true)
    try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
    browser.loadLocal(output)
    try await settle()
    browser.copy(browser.entries,upload:false)
    try await settle()
    #expect(browser.locals.count == 2 && browser.problem == nil)
    for name in names {
        #expect(try Data(contentsOf:output.appendingPathComponent(name)) == Data(name.utf8))
    }
    // A real broken pipe on the next directory read should reconnect exactly once.
    let first = try #require(clients.first)
    first.process.terminate()
    first.process.waitUntilExit()
    browser.refresh()
    try await settle()
    #expect(clients.count == 2 && browser.problem == nil && browser.entries.count == 2)
    let second = try #require(clients.last)
    second.process.terminate()
    second.process.waitUntilExit()
    browser.make("do-not-replay")
    try await settle()
    #expect(browser.disconnected && clients.count == 2)
    browser.refresh()
    try await settle()
    #expect(clients.count == 3 && browser.entries.count == 2)
}

@Test func downloadCollisionAtCommit() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let s = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try s.connect()
    defer { s.stop() }
    let src = root.appendingPathComponent("source")
    let dst = root.appendingPathComponent("name")
    let link = root.appendingPathComponent("link")
    try Data(repeating:1,count:16384).write(to:src)
    let existing = Data([2,3,4])
    #expect(throws:Failure.self) {
        try s.transfer(upload:false,local:dst,remote:src.path) { _,_ in
            try? existing.write(to:dst)
        }
    }
    #expect(try Data(contentsOf:dst) == existing)
    try FileManager.default.createSymbolicLink(at:link,withDestinationURL:src)
    #expect(throws:Failure.self) {
        try s.transfer(upload:true,local:link,remote:root.appendingPathComponent("copy").path) { _,_ in }
    }
    #expect(s.reusable)
    #expect(try s.list(root.path).count == 3)
}

@Test func remoteEditor() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let fs = FileManager.default
    let s = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try s.connect()
    defer { s.stop() }
    #expect(s.atomicReplace)
    let file = root.appendingPathComponent("script ü.txt")
    try Data("before\r\n".utf8).write(to:file)
    try fs.setAttributes([.posixPermissions:0o751],ofItemAtPath:file.path)
    var document = try s.readText(file.path)
    #expect(document.text == "before\r\n")
    for text in ["","سلام\r\n","\u{feff}hello\r\n",String(repeating:"x",count:RemoteText.limit)] {
        document = try s.saveText(text,replacing:document)
        #expect(try Data(contentsOf:file) == Data(text.utf8))
        #expect(document.mode & 0o777 == 0o751)
        #expect(try s.readText(file.path) == document)
    }
    try Data(repeating:65,count:RemoteText.limit).write(to:file)
    #expect(throws:Failure.self) { try s.saveText("don't overwrite",replacing:document) }
    #expect(try Data(contentsOf:file).first == 65)
    #expect(try fs.contentsOfDirectory(atPath:root.path) == [file.lastPathComponent])
    for invalid in [Data([255]),Data([0,1]),Data(repeating:65,count:RemoteText.limit+1)] {
        try invalid.write(to:file)
        #expect(throws:Failure.self) { try s.readText(file.path) }
    }
    let link = root.appendingPathComponent("link")
    try Data("ok".utf8).write(to:file)
    try fs.createSymbolicLink(at:link,withDestinationURL:file)
    #expect(throws:Failure.self) { try s.readText(link.path) }
    #expect(s.reusable)
}

private func checkFolders(_ client:SFTP,_ root:URL) throws {
    let fs = FileManager.default
    let src = root.appendingPathComponent("source tree")
    let dst = root.appendingPathComponent("restored")
    let remote = root.appendingPathComponent("remote tree").path
    try fs.createDirectory(at:src.appendingPathComponent("一级/empty"),withIntermediateDirectories:true)
    try Data().write(to:src.appendingPathComponent(".hidden"))
    let bytes = Data(repeating:87,count:2_100_013)
    try bytes.write(to:src.appendingPathComponent("一级/a b"))
    var count = 0
    try client.transferFolder(upload:true,local:src,remote:remote) { n,_ in count = n }
    #expect(count == 2)
    try client.transferFolder(upload:false,local:dst,remote:remote) { _,_ in }
    #expect(try Data(contentsOf:dst.appendingPathComponent("一级/a b")) == bytes)
    #expect(try Data(contentsOf:dst.appendingPathComponent(".hidden")).isEmpty)
    #expect(try fs.contentsOfDirectory(atPath:dst.appendingPathComponent("一级/empty").path).isEmpty)
    #expect(throws:Failure.self) { try client.transferFolder(upload:true,local:src,remote:remote) { _,_ in } }
    #expect(throws:Failure.self) { try client.transferFolder(upload:false,local:dst,remote:remote) { _,_ in } }
    #expect(client.reusable)
}
@Test func nestedFolders() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let client = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try client.connect()
    defer { client.stop() }
    try checkFolders(client,root)
    let src = root.appendingPathComponent("links")
    let dst = root.appendingPathComponent("partial")
    try FileManager.default.createDirectory(at:src,withIntermediateDirectories:true)
    try FileManager.default.createSymbolicLink(at:src.appendingPathComponent("loop"),withDestinationURL:src)
    for upload in [true,false] {
        #expect(throws:Failure.self) {
            try client.transferFolder(upload:upload,local:upload ? src : dst,remote:upload ? dst.path : src.path) { _,_ in }
        }
        #expect(!FileManager.default.fileExists(atPath:dst.path))
    }
}

@Test func staleHostWrite() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let lib = Library(url:root.appendingPathComponent("hosts.json"))
    let vault = MemoryVault()
    let first = Workspace(library:lib,passwords:vault)
    let stale = Workspace(library:lib,passwords:vault)
    let saved = try first.commit(Host(address:"one.example"),password:"first",clear:false)
    #expect(throws:Failure.self) {
        try stale.commit(Host(address:"two.example"),password:"second",clear:false)
    }
    #expect(vault.entries.count == 1)
    #expect(try lib.load() == [saved])
    var edited = saved
    edited.port = "2222"
    let other = try first.commit(edited,password:"other",clear:false)
    #expect(other.credential != saved.credential)
    let loaded = Workspace(library:lib,passwords:vault)
    let restored = try loaded.commit(saved,password:"",clear:false)
    #expect(restored.credential == saved.credential)
    let cleared = try loaded.commit(restored,password:"",clear:true)
    #expect(cleared.credential == nil && vault.entries.count == 1)
    loaded.remove(cleared)
    #expect(vault.entries.isEmpty)
}

@Test func adaptiveLayoutAndColors() {
    let short = [Host(name:"Studio",address:"dev.example")]
    let long = [Host(name:String(repeating:"W",count:32),address:"test")]
    #expect(HostGrid.columns(width:680,preference:3,hosts:short) == 2)
    #expect(HostGrid.columns(width:920,preference:0,hosts:short) == 3)
    #expect(HostGrid.columns(width:920,preference:0,hosts:long) == 2)
    #expect(HostGrid.columns(width:1120,preference:2,hosts:short) == 2)
    for palette in TerminalTheme.allCases {
        #expect(Set(palette.colors).count == 16)
    }
}

@MainActor @Test func mixedFolderSelection() async throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let fs = FileManager.default
    let local = root.appendingPathComponent("source",isDirectory:true)
    let remote = root.appendingPathComponent("server",isDirectory:true)
    let download = root.appendingPathComponent("download",isDirectory:true)
    for path in [local.appendingPathComponent("docs/sub"),remote,download] {
        try fs.createDirectory(at:path,withIntermediateDirectories:true)
    }
    for name in ["docs/sub/config.ini","notes.txt"] {
        try Data(name.utf8).write(to:local.appendingPathComponent(name))
    }
    let browser = Browser(Host(address:"test")) {
        SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:remote)
    }
    defer { browser.stop() }
    func settle() async throws {
        for _ in 0..<500 {
            if !browser.busy && !browser.scanning { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Failure("Folder operation timeout.")
    }
    browser.local = local
    browser.start()
    try await settle()
    try #require(browser.locals.count == 2)
    browser.copy(browser.locals,upload:true)
    try await settle()
    try #require(browser.entries.count == 2 && browser.problem == nil)
    browser.loadLocal(download)
    try await settle()
    browser.copy(browser.entries,upload:false)
    try await settle()
    #expect(browser.locals.count == 2 && browser.problem == nil)
    for name in ["docs/sub/config.ini","notes.txt"] {
        #expect(try Data(contentsOf:download.appendingPathComponent(name)) == Data(name.utf8))
    }
    browser.copy(browser.entries,upload:false)
    try await settle()
    #expect(browser.problem != nil && !browser.disconnected)
}

@Test func interruptedFolderDownload() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let src = root.appendingPathComponent("data")
    let dst = root.appendingPathComponent("output")
    try FileManager.default.createDirectory(at:src,withIntermediateDirectories:false)
    try Data(repeating:0x44,count:1<<20).write(to:src.appendingPathComponent("payload"))
    let s = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try s.connect()
    s.stop()
    #expect(throws:CancellationError.self) {
        try s.transferFolder(upload:false,local:dst,remote:src.path) { _,_ in }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path) == ["data"])
}

@Test func lockedLibraryRollback() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let lib = Library(url:root.appendingPathComponent("hosts.json"))
    let vault = MemoryVault()
    let app = Workspace(library:lib,passwords:vault)
    let saved = try app.commit(Host(address:"demo.example"),password:"original",clear:false)
    let fd = Darwin.open(root.appendingPathComponent(".library.lock").path,O_RDWR)
    try #require(fd >= 0)
    defer { close(fd) }
    try #require(flock(fd,LOCK_EX | LOCK_NB) == 0)
    #expect(throws:Failure.self) { try app.commit(saved,password:"new",clear:false) }
    #expect(try lib.load() == [saved])
    #expect(vault.entries.count == 1 && vault.entries.values.first == "original")
    try #require(flock(fd,LOCK_UN) == 0)
    let updated = try app.commit(saved,password:"replacement",clear:false)
    #expect(vault.entries.count == 1 && updated.credential != saved.credential)
}
