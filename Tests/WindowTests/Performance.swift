import Foundation
import Testing
@testable import Window

// Run the same workload under -c release. Keep I/O and fixture generation
// outside the directory parsing measurements.
@Test(.enabled(if:ProcessInfo.processInfo.environment["WINDOW_BENCH"] == "1"))
func performanceSample() throws {
    let fs = FileManager.default
    let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fs.removeItem(at:root) }
    let src = root.appendingPathComponent("src")
    let block = Data(repeating:65,count:1<<20)
    try block.write(to:src)
    let f = try FileHandle(forWritingTo:src)
    for _ in 0..<64 { try f.write(contentsOf:block) }
    try f.close()
    let s = SFTP(localServer:URL(fileURLWithPath:"/usr/libexec/sftp-server"),directory:root)
    try s.connect()
    defer { s.stop() }
    let dir = root.appendingPathComponent("listing")
    try fs.createDirectory(at:dir,withIntermediateDirectories:false)
    for i in 0..<2500 { _ = fs.createFile(atPath:dir.appendingPathComponent("file-\(i).txt").path,contents:nil) }
    func measure(_ name:String,_ work:()throws->Void) throws {
        var times = [Double]()
        var cpu = [Double]()
        for _ in 0..<5 {
            let tic = DispatchTime.now().uptimeNanoseconds
            let c = clock()
            try work()
            times.append(Double(DispatchTime.now().uptimeNanoseconds-tic)/1e6)
            cpu.append(Double(clock()-c)*1000/Double(CLOCKS_PER_SEC))
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF,&usage)
        print("SAMPLE",name,"median ms",times.sorted()[2],"cpu ms",cpu.sorted()[2],"process peak RSS",usage.ru_maxrss)
    }
    try measure("listing") {
        guard try s.list(dir.path).count == 2500 else { throw Failure("Incomplete listing") }
    }
    try measure("transfer") {
        let remote = root.appendingPathComponent(UUID().uuidString)
        let copy = root.appendingPathComponent(UUID().uuidString)
        try s.transfer(upload:true,local:src,remote:remote.path) { _,_ in }
        try s.transfer(upload:false,local:copy,remote:remote.path) { _,_ in }
        try fs.removeItem(at:remote)
        try fs.removeItem(at:copy)
    }
}
