import Darwin
import Files
import Foundation

// The file index on invented folders, from the command line. No window and no app: it can't take the keyboard.

let arguments = Array(CommandLine.arguments.dropFirst())
func lines(_ path: String) -> [String] { try! String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init) }
func emit(_ value: [String: Any]) {
    FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8))
}
func usage() -> rusage_info_v6 {
    var info = rusage_info_v6()
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
    return info
}
func cpu() -> Double {
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}
func time(_ work: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    autoreleasepool { work() }
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}
/// When the names could first be searched.
final class Moment: @unchecked Sendable { var at: Date? }
let ready = Moment()
func open(_ scope: String, _ folder: String, latency: Double = 1) -> FilesIndex {
    precondition(!scope.hasPrefix(NSHomeDirectory()), "invented folders only")
    let index = FilesIndex(folder: URL(fileURLWithPath: folder), scope: Scope(folders: scope.split(separator: ":").map(String.init), ignored: ["node_modules", "Library"]),
                           quality: .userInitiated, latency: latency,
                           reader: { $0.map { $0.hasSuffix(".pdf") ? "" : (try? String(contentsOfFile: $0, encoding: .utf8)) ?? "" } },
                           tell: { if case .ready = $0.names, ready.at == nil { ready.at = Date() } })
    index.start()
    index.settle()
    return index
}
func search(_ index: FilesIndex, _ queries: String, _ times: Int) {
    for query in lines(queries) {
        for (strong, limit) in [(true, 9), (false, 60)] {
            var ms: [Double] = [], hits: [FilesIndex.Hit] = []
            for _ in 0..<times { ms.append(time { hits = index.search(query, limit: limit, strong: strong) }) }
            emit(["q": query, "strong": strong, "ms": ms, "hits": hits.map { [$0.path, String(format: "%.6f", $0.score)] }])
        }
    }
}

switch arguments.first {
case "names":
    // names <scope> <folder>: walks, or opens what is there.
    let (c, w) = (cpu(), Date())
    let index = open(arguments[1], arguments[2])
    let (wall, spent) = (Date().timeIntervalSince(w), cpu() - c), info = usage()
    emit(["names": index.count, "namesWall": ready.at!.timeIntervalSince(w), "wall": wall, "cpu": spent, "peakMB": Double(info.ri_lifetime_max_phys_footprint) / 1_048_576,
          "footprintMB": Double(info.ri_phys_footprint) / 1_048_576, "writtenMB": Double(info.ri_logical_writes) / 1_048_576])
    index.stop()
case "search":
    let index = open(arguments[1], arguments[2])
    search(index, arguments[3], Int(arguments[4])!)
    index.stop()
case "text":
    // text <scope> <folder> <queries> <times>: waits until all is read, then searches in the text.
    let (c, w) = (cpu(), Date())
    let index = open(arguments[1], arguments[2])
    while index.isReading { usleep(20000) }
    let info = usage()
    emit(["text": index.texts, "names": index.count, "namesWall": ready.at!.timeIntervalSince(w), "wall": Date().timeIntervalSince(w), "cpu": cpu() - c, "peakMB": Double(info.ri_lifetime_max_phys_footprint) / 1_048_576,
          "footprintMB": Double(info.ri_phys_footprint) / 1_048_576, "writtenMB": Double(info.ri_logical_writes) / 1_048_576])
    for query in lines(arguments[3]) {
        var ms: [Double] = [], hits: [FilesIndex.Line] = []
        for _ in 0..<Int(arguments[4])! { ms.append(time { hits = index.lines(query) }) }
        emit(["q": query, "ms": ms, "hits": hits.map { [$0.path, $0.line] }])
    }
    index.stop()
case "serve":
    // Commands on the standard input, for tests: search, count, heard, settle, usage, stop.
    let index = open(arguments[1], arguments[2], latency: arguments.count > 3 ? Double(arguments[3])! : 0.1)
    emit(["count": index.count])
    while let line = readLine() {
        let word = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch word[0] {
        case "search": emit(["hits": index.search(word[1], limit: 1000).map(\.path)])
        case "dump": try! index.paths().joined(separator: "\0").write(toFile: word[1], atomically: true, encoding: .utf8); emit(["count": index.count])
        case "lines": emit(["lines": index.lines(word[1], limit: 1000).map(\.path)])
        case "count": emit(["count": index.count])
        case "heard": emit(["heard": index.heard.load(ordering: .relaxed), "read": index.read.load(ordering: .relaxed)])
        case "settle": index.settle(); emit(["count": index.count])
        case "refresh": index.refresh(); emit(["count": index.count])
        case "rebuild": index.rebuild(); index.settle(); emit(["count": index.count])
        case "usage":
            let i = usage()
            emit(["cpu": cpu(), "footprintMB": Double(i.ri_phys_footprint) / 1_048_576, "writtenMB": Double(i.ri_logical_writes) / 1_048_576,
                  "wakes": Int(i.ri_pkg_idle_wkups + i.ri_interrupt_wkups)])
        case "busy":
            // Stopped in the middle of reading everything.
            index.rebuild(); usleep(20000)
            emit(["ms": time { index.stop() }]); exit(0)
        case "stop": index.stop(); emit(["stopped": true]); exit(0)
        default: emit(["error": line])
        }
    }
default: exit(64)
}
