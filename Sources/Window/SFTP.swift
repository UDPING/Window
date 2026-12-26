import Foundation
import Darwin

struct Entry: Identifiable, Hashable {
    let name: String
    let folder: Bool
    let size: UInt64
    var id: Entry { self }
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

private func number<T: FixedWidthInteger>(_ n: T) -> Data {
    var value = n.bigEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}
private func u(_ n: UInt32) -> Data { number(n) }
private func blob(_ d: Data) -> Data { u(UInt32(d.count)) + d }
private func str(_ s: String) -> Data { blob(Data(s.utf8)) }

struct Packet {
    let data: Data
    private(set) var cursor = 0
    var remaining:Int { data.count-cursor }
    init(data:Data) { self.data = data }
    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw Failure("Invalid SFTP response.") }
        let start = data.startIndex+cursor
        cursor += count
        return data[start..<(start+count)]
    }
    mutating func int() throws -> UInt32 {
        guard remaining >= 4 else { throw Failure("Truncated SFTP integer.") }
        defer { cursor += 4 }
        return data.withUnsafeBytes { UInt32(bigEndian:$0.loadUnaligned(fromByteOffset:cursor,as:UInt32.self)) }
    }
    mutating func bytes() throws -> Data {
        let n = try int()
        return try take(Int(n))
    }
    mutating func text() throws -> String {
        guard let s = String(data: try bytes(), encoding: .utf8) else { throw Failure("The server sent a non-UTF-8 path.") }
        return s
    }
    mutating func attrs() throws -> (UInt64, UInt32) {
        let flags = try int()
        var size: UInt64 = 0
        if flags & 1 != 0 { size = try take(8).withUnsafeBytes { UInt64(bigEndian:$0.loadUnaligned(as: UInt64.self)) } }
        if flags & 2 != 0 { _ = try take(8) }
        let perms = flags & 4 != 0 ? try int() : 0
        if flags & 8 != 0 { _ = try take(8) }
        if flags & 0x80000000 != 0 {
            for _ in 0..<(try int()) { _ = try bytes(); _ = try bytes() }
        }
        return (size,perms)
    }
}

struct Offline: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// A single serial worker owns each SFTP v3 stream. Only stop() crosses queues.
final class SFTP {
    let process = Process()
    private var broker:PasswordBroker?
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var serial: UInt32 = 0
    private let lock = NSLock()
    private var stopped = false
    private var ready = false
    private(set) var atomicReplace = false
    private var outstanding = Set<UInt32>()
    // Only consult this on the stream's serial queue, between operations.
    var reusable: Bool {
        ready && outstanding.isEmpty && lock.withLock { !stopped && process.isRunning }
    }
    private var log = Data()
    private let chunk = 32768
    init(host: Host) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = try host.arguments(files: true)
        if host.credential != nil { broker = try PasswordBroker(host) }
        process.environment = host.askEnvironment(ProcessInfo.processInfo.environment,broker:broker)
    }
    init(localServer: URL, directory: URL) {
        process.executableURL = localServer
        process.currentDirectoryURL = directory
    }
    func connect() throws {
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let bytes = h.availableData
            if bytes.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.withLock { self.log = (self.log + bytes).suffix(4096) }
        }
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            try process.run()
            broker?.attach(process.processIdentifier)
        }
        let fd = input.fileHandleForWriting.fileDescriptor
        guard fcntl(fd,F_SETNOSIGPIPE,1) == 0,
              fcntl(fd,F_SETFL,O_NONBLOCK) == 0,
              fcntl(output.fileHandleForReading.fileDescriptor,F_SETFL,O_NONBLOCK) == 0 else { throw lost() }
        try write(Data([1]) + u(3))
        var greeting = Packet(data:try frame())
        guard try greeting.take(1).first == 2, try greeting.int() == 3 else { throw Failure("SFTP v3 is required.") }
        while greeting.remaining > 0 {
            let name = try greeting.bytes()
            let version = try greeting.bytes()
            if name == Data("posix-rename@openssh.com".utf8), version == Data("1".utf8) {
                atomicReplace = true
            }
        }
        ready = true
    }
    func stop() {
        lock.withLock {
            stopped = true
            broker?.stop()
            if process.isRunning { process.terminate() }
        }
    }
    deinit { stop() }
    private func lost() -> Offline {
        let detail = lock.withLock { String(decoding: log, as: UTF8.self) }
        return Offline(message: detail.isEmpty ? "SFTP connection closed. Reconnect to try again." : detail)
    }
    // A stalled SSH child must never pin the serial worker after Cancel.
    private func wait(_ fd: Int32, _ events: Int32) throws {
        let deadline = DispatchTime.now() + .seconds(120)
        while DispatchTime.now() < deadline {
            if lock.withLock({ stopped }) { throw CancellationError() }
            var p = pollfd(fd:fd, events:Int16(events), revents:0)
            let result = poll(&p,1,250)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0, p.revents & Int16(events) != 0 else { throw lost() }
            return
        }
        throw Offline(message:"SFTP timed out.")
    }
    private func write(_ body: Data) throws {
        try writeFrame(blob(body))
    }
    private func writeFrame(_ frame:Data) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        try frame.withUnsafeBytes { bytes in
            var pos = 0
            while pos < bytes.count {
                if lock.withLock({ stopped }) { throw CancellationError() }
                let n = Darwin.write(fd,bytes.baseAddress!.advanced(by:pos),bytes.count-pos)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == EAGAIN { try wait(fd,POLLOUT); continue }
                guard n > 0 else { throw lost() }
                pos += n
            }
        }
    }
    private func read(_ count: Int) throws -> Data {
        var data = Data(count:count)
        try data.withUnsafeMutableBytes { ptr in
            var pos = 0
            let fd = output.fileHandleForReading.fileDescriptor
            while pos < count {
                let n = Darwin.read(fd,ptr.baseAddress!.advanced(by:pos),count-pos)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == EAGAIN { try wait(fd,POLLIN); continue }
                guard n > 0 else { throw lost() }
                pos += n
            }
        }
        return data
    }
    private func frame() throws -> Data {
        var header = Packet(data:try read(4))
        let n = try header.int()
        guard n > 0 && n <= 4_194_304 else { throw Failure("Unexpected SFTP frame length.") }
        return try read(Int(n))
    }
    private func send(_ type: UInt8,_ payload: Data) throws -> UInt32 {
        serial &+= 1
        outstanding.insert(serial)
        try write(Data([type]) + u(serial) + payload)
        return serial
    }
    // Fill the payload directly in the framed WRITE request. No autoreleased
    // FileHandle buffers or copies for each layer of the protocol.
    private func sendFileChunk(_ file:Int32,_ handle:Data,_ offset:UInt64,_ count:Int) throws -> UInt32 {
        serial &+= 1
        var frame = Data(capacity:21+handle.count+count)
        frame.append(u(UInt32(17+handle.count+count)))
        frame.append(6)
        frame.append(u(serial))
        frame.append(handle)
        frame.append(number(offset))
        frame.append(u(UInt32(count)))
        let start = frame.count
        frame.count += count
        try frame.withUnsafeMutableBytes { bytes in
            var pos = 0
            while pos < count {
                let n = pread(file,bytes.baseAddress!+start+pos,count-pos,off_t(offset)+off_t(pos))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure("Local file changed or became unreadable.") }
                pos += n
            }
        }
        outstanding.insert(serial)
        try writeFrame(frame)
        return serial
    }

    private func reply(_ type: UInt8, eof: Bool = false, missing: Bool = false) throws -> (UInt32,Packet?) {
        var r = Packet(data:try frame())
        let kind = try r.take(1).first
        let id = try r.int()
        guard outstanding.remove(id) != nil else {
            ready = false
            throw Failure("Unexpected SFTP request ID.")
        }
        if kind == 101 {
            let status = try r.int()
            if (status == 1 && eof) || (status == 2 && missing) { return (id,nil) }
            if status != 0 {
                let detail = try r.text()
                switch status {
                case 2: throw Failure("File or folder not found.")
                case 3: throw Failure("Permission denied for this file or folder.")
                case 6, 7: ready = false; throw lost()
                default: throw Failure("SFTP \(status) · \(detail.prefix(256))")
                }
            }
        }
        guard kind == type else { ready = false; throw Failure("Unexpected SFTP packet.") }
        return (id,r)
    }
    @discardableResult private func call(_ type: UInt8,_ payload: Data,_ expected: UInt8 = 101) throws -> Packet {
        let id = try send(type,payload)
        let (got,r) = try reply(expected)
        guard got == id, let r else { throw Failure("Unexpected request ID.") }
        return r
    }
    func resolve(_ path: String) throws -> String {
        var r = try call(16,str(path),104)
        guard try r.int() == 1 else { throw Failure("Invalid remote path.") }
        let full = try r.text()
        guard full.hasPrefix("/"), !full.contains("\0") else { throw Failure("Invalid remote path.") }
        return full
    }
    func list(_ path: String) throws -> [Entry] {
        var result = [Entry]()
        var open = try call(11,str(path),102)
        let h = blob(try open.bytes())
        defer { if reusable { _ = try? call(4,h) } }
        while true {
            let id = try send(12,h)
            let (got,packet) = try reply(104,eof:true)
            guard id == got else { throw Failure("Unexpected directory response.") }
            guard var r = packet else { break }
            let count = try r.int()
            if count == 0 { break }
            for _ in 0..<count {
                let name = try r.text()
                _ = try r.bytes()
                let (size,mode) = try r.attrs()
                if Entry.valid(name) { result.append(Entry(name:name,folder:mode & 0o170000 == 0o040000,size:size)) }
            }
        }
        return result
    }
    func mkdir(_ path:String) throws { try call(14,str(path)+u(0)) }

    // Bounded 1 MiB window. Match replies by ID since a server may reorder them.
    func transfer(upload: Bool, local: URL, remote: String, progress: (UInt64,UInt64)->Void) throws {
        let suffix = ".window-" + UUID().uuidString + ".part"
        let stage = local.deletingLastPathComponent().appendingPathComponent(suffix)
        let fs = FileManager.default
        let temp = (remote as NSString).deletingLastPathComponent as NSString
        let target = upload ? temp.appendingPathComponent(suffix) : remote
        if upload {
            // LSTAT also detects dangling links. RENAME still protects against
            // another client creating the destination during transfer.
            _ = try send(7,str(remote))
            guard try reply(105,missing:true).1 == nil else {
                throw Failure("A remote file already has this name.")
            }
        } else {
            guard !fs.fileExists(atPath: local.path) else { throw Failure("A local file already has this name.") }
        }
        let file: FileHandle
        if upload {
            let fd = Darwin.open(local.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Failure("Cannot open this local file.") }
            file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            var info = stat()
            guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw Failure("Select a regular local file.")
            }
        } else {
            let fd = Darwin.open(stage.path,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0o600)
            guard fd >= 0 else { throw Failure("Cannot create a local file here.") }
            file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        }
        defer {
            try? file.close()
            if !upload { try? fs.removeItem(at:stage) }
        }
        var open = try call(3,str(target)+(upload ? u(42)+u(4)+u(0o600) : u(1)+u(0)),102)
        let h = blob(try open.bytes())
        var done = false
        defer {
            if !done && reusable { _ = try? call(4,h) }
            if upload && !done && reusable { _ = try? call(13,str(target)) }
        }
        var total: UInt64
        if upload {
            total = try file.seekToEnd()
            try file.seek(toOffset:0)
        } else {
            var stat = try call(8,h,105)
            var flags = stat
            guard try flags.int() & 1 != 0 else { throw Failure("Missing file size.") }
            let attrs = try stat.attrs()
            guard attrs.1 & 0o170000 == 0o100000 else { throw Failure("Select a regular file.") }
            guard attrs.0 <= Int64.max else { throw Failure("File exceeds local filesystem limits.") }
            total = attrs.0
        }
        var offset: UInt64 = 0, completed: UInt64 = 0
        var pending = [UInt32:(UInt64,Int)]()
        var last = Date.distantPast
        do {
            while completed < total {
                while pending.count < 32 && offset < total {
                    let length = Int(min(UInt64(chunk),total-offset))
                    let id = try upload ? sendFileChunk(file.fileDescriptor,h,offset,length)
                        : send(5,h+number(offset)+u(UInt32(length)))
                    pending[id] = (offset,length)
                    offset += UInt64(length)
                }
                let (id,response) = try reply(upload ? 101 : 103)
                guard let (pos,len) = pending.removeValue(forKey:id), var packet = response else { throw Failure("Invalid transfer response.") }
                if !upload {
                    let bytes = try packet.bytes()
                    guard bytes.count > 0, bytes.count <= len else { throw Failure("Invalid read length.") }
                    guard pos <= Int64.max, UInt64(bytes.count) <= UInt64(Int64.max)-pos else {
                        throw Failure("File exceeds local filesystem limits.")
                    }
                    try bytes.withUnsafeBytes { block in
                        var written = 0
                        while written < block.count {
                            let n = pwrite(file.fileDescriptor,block.baseAddress!+written,block.count-written,off_t(pos)+off_t(written))
                            if n < 0 && errno == EINTR { continue }
                            guard n > 0 else { throw Failure("Cannot write download. " + String(cString:strerror(errno))) }
                            written += n
                        }
                    }
                    if bytes.count < len {
                        let next = pos + UInt64(bytes.count), left = len - bytes.count
                        pending[try send(5,h+number(next)+u(UInt32(left)))] = (next,left)
                    }
                    completed += UInt64(bytes.count)
                } else { completed += UInt64(len) }
                if Date().timeIntervalSince(last) > 0.08 || completed == total {
                    last = Date()
                    progress(completed,total)
                }
            }
        } catch {
            // Outstanding packets make the stream unusable for subsequent commands.
            if !outstanding.isEmpty { stop() }
            throw error
        }
        if upload, try file.seekToEnd() != total { throw Failure("Local file size changed during upload.") }
        try call(4,h)
        done = true
        if upload {
            do { try call(18,str(target)+str(remote)) }
            catch { if reusable { _ = try? call(13,str(target)) }; throw error }
        } else {
            try file.synchronize()
            try file.close()
            guard renamex_np(stage.path,local.path,UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw Failure("A local file already has this name.") }
                throw Failure("Couldn’t save the download. " + String(cString:strerror(errno)))
            }
        }
    }
}

struct RemoteText: Equatable {
    static let limit = 1_048_576
    let path: String
    let bytes: Data
    let mode: UInt32
    let owner: Data
    let modified: UInt32
    var name: String { (path as NSString).lastPathComponent }
    var text: String { String(decoding:bytes,as:UTF8.self) }

    static func validate(_ bytes: Data) throws {
        guard bytes.count <= limit else { throw Failure("The editor supports files up to 1 MiB.") }
        guard !bytes.contains(0), String(data:bytes,encoding:.utf8) != nil else {
            throw Failure("Choose a UTF-8 text file. Use Download for binary files.")
        }
    }
}

extension SFTP {
    private struct FileInfo: Equatable {
        let size: Int
        let owner: Data
        let mode: UInt32
        let modified: UInt32
        init(_ packet:Packet) throws {
            var p = packet
            guard try p.int() & 15 == 15 else { throw Failure("The server omitted file attributes.") }
            guard try p.int() == 0, case let n = try p.int(), n <= RemoteText.limit else {
                throw Failure("The editor supports files up to 1 MiB.")
            }
            size = Int(n)
            owner = try p.take(8)
            mode = try p.int()
            guard mode & 0o170000 == 0o100000 else {
                throw Failure("Only regular files can be edited. Open the link target directly.")
            }
            _ = try p.int()
            modified = try p.int()
        }
    }

    // Keep drafts entirely in memory, including while the connection is down.
    func readText(_ path:String) throws -> RemoteText {
        let info = try FileInfo(call(7,str(path),105))
        var opened = try call(3,str(path)+u(1)+u(0),102)
        let h = blob(try opened.bytes())
        defer { if reusable { _ = try? call(4,h) } }
        let changed = Failure("The file changed while opening. Try again.")
        guard try FileInfo(call(8,h,105)) == info else { throw changed }
        var bytes = Data(count:info.size)
        var pending = [UInt32:Range<Int>]()
        var offset = 0
        while offset < info.size || !pending.isEmpty {
            while pending.count < 8 && offset < info.size {
                let end = min(offset+chunk,info.size)
                pending[try send(5,h+number(UInt64(offset))+u(UInt32(end-offset)))] = offset..<end
                offset = end
            }
            let (id,response) = try reply(103)
            guard let range = pending.removeValue(forKey:id), var packet = response else { throw changed }
            let data = try packet.bytes()
            guard !data.isEmpty, data.count <= range.count else { throw changed }
            let end = range.lowerBound+data.count
            bytes.replaceSubrange(range.lowerBound..<end,with:data)
            if end < range.upperBound {
                pending[try send(5,h+number(UInt64(end))+u(UInt32(range.upperBound-end)))] = end..<range.upperBound
            }
        }
        guard try FileInfo(call(8,h,105)) == info else { throw changed }
        try RemoteText.validate(bytes)
        return RemoteText(path:path,bytes:bytes,mode:info.mode,owner:info.owner,modified:info.modified)
    }

    func saveText(_ text:String, replacing original:RemoteText) throws -> RemoteText {
        let data = Data(text.utf8)
        try RemoteText.validate(data)
        guard atomicReplace else { throw Failure("This server lacks atomic rename. Save a local copy instead.") }
        guard original.mode & 0o7000 == 0 else { throw Failure("Special permissions require an external editor.") }
        // Require write access to the target even when the containing directory
        // permits rename. OPEN with WRITE alone neither truncates nor creates.
        guard original.mode & 0o222 != 0 else { throw Failure("The remote file is read-only.") }
        let existing = try FileInfo(call(7,str(original.path),105))
        guard existing.owner == original.owner, existing.mode == original.mode else {
            throw Failure("Ownership or permissions changed. Your edits are still here.")
        }
        var check = try call(3,str(original.path)+u(2)+u(0),102)
        try call(4,blob(try check.bytes()))
        let folder = (original.path as NSString).deletingLastPathComponent
        let temp = (folder as NSString).appendingPathComponent(".window-\(UUID().uuidString).part")
        var opened = try call(3,str(temp)+u(42)+u(4)+u(0o600),102)
        let h = blob(try opened.bytes())
        var closed = false, replaced = false
        defer {
            if !closed && reusable { _ = try? call(4,h) }
            if !replaced && reusable { _ = try? call(13,str(temp)) }
        }
        var offset = 0
        while offset < data.count {
            var ids = Set<UInt32>()
            while offset < data.count && ids.count < 8 {
                let end = min(data.count,offset+chunk)
                ids.insert(try send(6,h+number(UInt64(offset))+blob(data[offset..<end])))
                offset = end
            }
            while !ids.isEmpty {
                guard try ids.remove(reply(101).0) != nil else { throw Failure("Unexpected write response.") }
            }
        }
        let staged = try FileInfo(call(8,h,105))
        guard staged.owner == original.owner else {
            throw Failure("Cannot preserve ownership. Save a local copy instead.")
        }
        try call(10,h+u(4)+u(original.mode & 0o777))
        let info = try FileInfo(call(8,h,105))
        guard info.size == data.count, info.owner == original.owner, info.mode == original.mode else {
            throw Failure("Cannot preserve ownership or permissions. Save a local copy instead.")
        }
        closed = true
        try call(4,h)
        // Compare raw bytes as timestamps only have one-second resolution in v3.
        guard try readText(original.path) == original else {
            throw Failure("The server copy changed. Your edits are still here. Save a copy before reloading.")
        }
        try call(200,str("posix-rename@openssh.com")+str(temp)+str(original.path))
        replaced = true
        return RemoteText(path:original.path,bytes:data,mode:info.mode,owner:info.owner,modified:info.modified)
    }
}

// Each selected folder is published by one rename. No merge, overwrite or link
// traversal. Work scales with directory depth and the current directory listings.
extension SFTP {
    private func checkActive() throws {
        if lock.withLock({ stopped }) { throw CancellationError() }
    }

    private func verifySource(_ local:URL,_ remote:String,upload:Bool,folder:Bool) throws {
        let type:UInt32
        if upload {
            var info = stat()
            guard lstat(local.path,&info) == 0 else { throw Failure("Cannot inspect " + local.lastPathComponent) }
            type = UInt32(info.st_mode)
        } else {
            var attrs = try call(7,str(remote),105)
            type = try attrs.attrs().1
        }
        guard type & 0o170000 == (folder ? 0o040000 : 0o100000) else {
            throw Failure("Only regular files and directories are supported. Check " + local.lastPathComponent)
        }
    }

    func transferFolder(upload:Bool,local:URL,remote:String,progress:(Int,UInt64)->Void) throws {
        try checkActive()
        let fs = FileManager.default
        let suffix = ".window-" + UUID().uuidString + ".part"
        let stage = local.deletingLastPathComponent().appendingPathComponent(suffix,isDirectory:true)
        let target = ((remote as NSString).deletingLastPathComponent as NSString).appendingPathComponent(suffix)
        if upload {
            _ = try send(7,str(remote))
            guard try reply(105,missing:true).1 == nil else { throw Failure("Destination already exists.") }
        } else {
            var info = stat()
            guard lstat(local.path,&info) != 0 && errno == ENOENT else { throw Failure("Destination already exists.") }
        }
        var completed = 0, transferred:UInt64 = 0
        var created = false
        var last = DispatchTime.now().uptimeNanoseconds
        func report(_ extra:UInt64 = 0) {
            let now = DispatchTime.now().uptimeNanoseconds
            if now-last >= 100_000_000 {
                last = now
                progress(completed,transferred &+ extra)
            }
        }
        func walk(_ dir:URL,_ path:String,_ depth:Int) throws {
            try checkActive()
            guard depth < 128 else { throw Failure("Folder tree exceeds 128 levels.") }
            try verifySource(dir,path,upload:upload,folder:true)
            if upload { try call(14,str(path)+u(4)+u(0o700)) }
            else { try fs.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]) }
            if depth == 0 { created = true }
            let children:[Entry]
            if upload {
                let keys:Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey]
                children = try fs.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys)).map { url in
                    try checkActive()
                    let values = try url.resourceValues(forKeys:keys)
                    guard values.isSymbolicLink == false, values.isDirectory == true || values.isRegularFile == true else {
                        throw Failure("Unsupported file or link · " + url.lastPathComponent)
                    }
                    return Entry(name:url.lastPathComponent,folder:values.isDirectory == true,size:0)
                }
            } else { children = try list(path) }
            for item in children {
                try checkActive()
                guard Entry.valid(item.name) else { throw Failure("Invalid path component.") }
                let child = dir.appendingPathComponent(item.name,isDirectory:item.folder)
                let next = path + "/" + item.name
                if item.folder { try walk(child,next,depth+1) }
                else {
                    if !upload { try verifySource(child,next,upload:false,folder:false) }
                    var bytes:UInt64 = 0
                    try autoreleasepool {
                        try transfer(upload:upload,local:child,remote:next) { n,_ in
                            bytes = n
                            report(n)
                        }
                    }
                    completed += 1
                    transferred &+= bytes
                    report()
                }
            }
        }
        do {
            try walk(upload ? local : stage,upload ? target : remote,0)
            try checkActive()
            if upload { try call(18,str(target)+str(remote)) }
            else if renamex_np(stage.path,local.path,UInt32(RENAME_EXCL)) != 0 {
                throw Failure("Cannot publish folder. " + String(cString:strerror(errno)))
            }
        } catch {
            if created && !upload { try? fs.removeItem(at:stage) }
            if created && upload {
                throw Failure(error.localizedDescription + " Check the temporary folder " + suffix)
            }
            throw error
        }
        progress(completed,transferred)
    }
}
