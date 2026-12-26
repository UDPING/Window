import Foundation
import Darwin

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Host: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = "", address = "", user = "", port = "", group = "", key = ""
    var persistent = false
    var credential: UUID?
    // References only. Never forward a password across endpoints.
    var savedEndpoints: [String:UUID]?
    var references:[String:UUID] {
        var map = savedEndpoints ?? [:]
        if let credential { map[endpoint] = credential }
        return map
    }
    var title: String { name.isEmpty ? address : name }
    var endpoint: String {
        (user.isEmpty ? "" : user + "@") + (address.contains(":") ? "[\(address)]" : address) + (port.isEmpty ? "" : ":\(port)")
    }
    var valid: Bool {
        func safe(_ s: String, extra: String) -> Bool {
            !s.hasPrefix("-") && s.utf8.count < 256 && s.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || extra.contains($0))
            }
        }
        if address.contains(":") {
            var bytes = in6_addr()
            guard inet_pton(AF_INET6,address,&bytes) == 1 else { return false }
        }
        guard !user.hasPrefix("@"), !user.hasSuffix("@"), !user.contains("@@") else { return false }
        return !address.isEmpty && safe(address, extra: ".-_:") && safe(user, extra: "._-@+")
            && (port.isEmpty || (port.allSatisfy { $0.isASCII && $0.isNumber } && (UInt16(port) ?? 0) > 0))
            && (key.isEmpty || (key.hasPrefix("/") && !key.contains("%") && !key.contains(where:{ $0.isNewline || $0 == "\0" })))
    }

    func arguments(files: Bool) throws -> [String] {
        guard valid else { throw Failure("Check the host address, username, port and key path.") }
        let interval = Preferences.integer("keepAlive",15,5...60)
        let timeout = Preferences.integer("connectTimeout",12,5...60)
        var args = ["-o","ServerAliveInterval=\(interval)","-o","ServerAliveCountMax=4",
                    "-o","ConnectTimeout=\(timeout)","-o","TCPKeepAlive=yes",
                    "-o","StrictHostKeyChecking=ask","-o","ControlMaster=no",
                    "-o","ControlPath=none","-o","PermitLocalCommand=no",
                    "-o","ClearAllForwardings=yes","-o","ForwardAgent=no",
                    "-o","RemoteCommand=none","-o","StdinNull=no",
                    "-o","ForkAfterAuthentication=no"]
        if !port.isEmpty { args += ["-p",port] }
        if !user.isEmpty { args += ["-l",user] }
        if !key.isEmpty { args += ["-o","IdentitiesOnly=yes","-i",key] }
        if credential != nil {
            args += ["-o","PreferredAuthentications=password,keyboard-interactive,publickey","-o","NumberOfPasswordPrompts=1"]
        }
        if files { return args + ["-T","-s","--",address,"sftp"] }
        return args + ["-o","SessionType=default","-tt","--",address] + (persistent ? ["tmux new-session -A -s window"] : [])
    }
}

struct Library {
    let url: URL
    init(url: URL = URL.applicationSupportDirectory.appending(path: "Window/hosts.json")) { self.url = url }
    func load() throws -> [Host] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Host].self, from: Data(contentsOf: url))
    }
    // Serialize the compare-and-swap across multiple copies of the app.
    func replace(_ hosts:[Host],expected:[Host]) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let lock = Darwin.open(folder.appendingPathComponent(".library.lock").path,O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard lock >= 0 else { throw Failure("Cannot lock the host library.") }
        defer { close(lock) }
        guard flock(lock,LOCK_EX | LOCK_NB) == 0 else { throw Failure("The host library is busy. Try again.") }
        // A concurrent fork may temporarily retain the open file description
        // until exec closes its copy. Release explicitly before closing ours.
        defer { _ = flock(lock,LOCK_UN) }
        guard try load() == expected else { throw Failure("Hosts changed in another window. Review the updated list and try again.") }
        try save(hosts)
    }
    func save(_ hosts: [Host]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(hosts).write(to: url, options: .atomic)
    }
}

extension Host {
    // A pasted endpoint may include a username or port. Keep separate fields
    // when omitted, and never carry a credential over to a changed endpoint.
    var normalized: Host {
        var result = self
        result.name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        result.group = group.trimmingCharacters(in:.whitespacesAndNewlines)
        result.port = port.trimmingCharacters(in:.whitespacesAndNewlines)
        result.user = user.trimmingCharacters(in:.whitespacesAndNewlines)
        if let target = Self.destination(address) {
            result.address = target.address
            if !target.user.isEmpty { result.user = target.user }
            if !target.port.isEmpty { result.port = target.port }
        }
        if result.endpoint != endpoint { result.credential = nil }
        return result
    }

    static func destination(_ raw: String) -> Host? {
        var value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if value.hasPrefix("ssh ") {
            value = String(value.dropFirst(4)).trimmingCharacters(in:.whitespaces)
        }
        if value.hasPrefix("ssh://") {
            value.removeFirst(6)
            if value.hasSuffix("/") { value.removeLast() }
        }
        var host = Host()
        if let at = value.lastIndex(of:"@") {
            host.user = String(value[..<at])
            guard !host.user.isEmpty else { return nil }
            value = String(value[value.index(after:at)...])
        }
        if value.hasPrefix("[") {
            guard let end = value.firstIndex(of:"]") else { return nil }
            host.address = String(value[value.index(after:value.startIndex)..<end])
            guard host.address.contains(":") else { return nil }
            let tail = value[value.index(after:end)...]
            if !tail.isEmpty {
                guard tail.first == ":", tail.count > 1 else { return nil }
                host.port = String(tail.dropFirst())
            }
        } else if value.filter({ $0 == ":" }).count == 1, let colon = value.firstIndex(of:":") {
            host.address = String(value[..<colon])
            host.port = String(value[value.index(after:colon)...])
            if host.port.isEmpty { return nil }
        } else { host.address = value }
        return host.valid ? host : nil
    }
}
