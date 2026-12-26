import Foundation
import Security
import Darwin

protocol PasswordStore {
    func insert(_ password:String, for host:Host) throws
    func remove(_ host:Host) throws
}

struct Keychain: PasswordStore {
    private func query(_ host:Host) throws -> [String:Any] {
        guard let id = host.credential else { throw Failure("Missing password reference.") }
        return [kSecClass as String:kSecClassGenericPassword,
                kSecAttrService as String:"dev.window.ssh.login",
                kSecAttrAccount as String:"\(host.id.uuidString)/\(id.uuidString)/\(host.endpoint)"]
    }
    private func check(_ result:OSStatus) throws {
        if result != errSecSuccess {
            throw Failure(SecCopyErrorMessageString(result,nil) as String? ?? "Keychain error \(result)")
        }
    }
    func insert(_ password:String, for host:Host) throws {
        var request = try query(host)
        request[kSecAttrLabel as String] = "Window · " + host.endpoint
        request[kSecValueData as String] = Data(password.utf8)
        try check(SecItemAdd(request as CFDictionary,nil))
    }
    func read(_ host:Host) throws -> Data {
        var request = try query(host)
        request[kSecReturnData as String] = true
        var item:CFTypeRef?
        try check(SecItemCopyMatching(request as CFDictionary,&item))
        guard let bytes = item as? Data else { throw Failure("Unable to read password.") }
        return bytes
    }
    func remove(_ host:Host) throws {
        let status = SecItemDelete(try query(host) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}

extension Host {
    static var helper:URL {
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app" {
            return URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appending(path:".build/debug/Ask")
        }
        #endif
        return Bundle.main.bundleURL.appending(path:"Contents/MacOS/Ask")
    }
    func askEnvironment(_ base:[String:String], broker:PasswordBroker?) -> [String:String] {
        var env = base
        env["SSH_ASKPASS"] = Host.helper.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["WINDOW_HOST"] = endpoint
        env["WINDOW_SOCKET"] = broker?.path
        env["WINDOW_USER"] = user
        return env
    }
}

// Only the app reads Keychain. A per-connection socket supplies a single answer
// to the bundled askpass helper when it is a child of this connection's ssh.
final class PasswordBroker {
    let path:String
    private let folder:URL
    private let source:DispatchSourceRead
    private let host:Host
    private var sshPID:pid_t = 0
    private let lock = NSLock()
    private var used = false
    private var sshStarted = false
    private let started = DispatchSemaphore(value:0)
    private let lookup:(Host)throws->Data
    init(_ host:Host,lookup:@escaping (Host)throws->Data = Keychain().read) throws {
        self.host = host
        self.lookup = lookup
        folder = URL(fileURLWithPath:"/tmp/window-"+UUID().uuidString)
        path = folder.appendingPathComponent("ask").path
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        addr.sun_len = UInt8(len)
        let bytes = path.utf8
        withUnsafeMutableBytes(of:&addr.sun_path) { $0.copyBytes(from:bytes) }
        let bound = withUnsafePointer(to:&addr) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,len) }
        }
        guard fd >= 0, bound == 0, listen(fd,2) == 0 else {
            if fd >= 0 { close(fd) }
            try? FileManager.default.removeItem(at:folder)
            throw Failure("Cannot open the local Keychain channel.")
        }
        _ = fcntl(fd,F_SETFD,FD_CLOEXEC)
        _ = fcntl(fd,F_SETFL,O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor:fd,queue:DispatchQueue(label:"Window.Ask"))
        source.setCancelHandler { [folder] in close(fd); try? FileManager.default.removeItem(at:folder) }
        source.setEventHandler { [weak self] in self?.acceptRequest(fd) }
        source.resume()
    }
    func attach(_ pid:pid_t) {
        lock.withLock { sshPID = pid }
        started.signal()
    }
    func stop() { source.cancel() }
    deinit { stop() }
    private func acceptRequest(_ server:Int32) {
        let fd = accept(server,nil,nil)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if !sshStarted { sshStarted = started.wait(timeout:.now()+3) == .success }
        let parent = lock.withLock { sshPID }
        var peer:pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard !used, sshStarted, parent > 0,
              getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&peer,&length) == 0 else { return }
        var info = proc_bsdinfo()
        let count = Int32(MemoryLayout<proc_bsdinfo>.size)
        var buffer = [CChar](repeating:0,count:4096)
        guard proc_pidinfo(peer,PROC_PIDTBSDINFO,0,&info,count) == count,
              info.pbi_ppid == UInt32(parent),
              proc_pidpath(peer,&buffer,UInt32(buffer.count)) > 0,
              URL(fileURLWithPath:String(cString:buffer)).resolvingSymlinksInPath() ==
                Host.helper.resolvingSymlinksInPath()
        else { return }
        used = true
        source.cancel()
        _ = fcntl(fd,F_SETNOSIGPIPE,1)
        let channel = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        do {
            let bytes = try lookup(host)
            try channel.write(contentsOf:Data([1])+bytes)
        } catch {
            // Report only the failure class. Do not send Keychain diagnostics to SSH.
            try? channel.write(contentsOf:Data([0]))
        }
    }
}
