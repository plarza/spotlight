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
case "own":
    // own <index> <ignored>: lists this Mac's own files into a folder given, for `replay` and `find`. Only reads, and not what they say.
    let w = Date(), index = FilesIndex(folder: URL(fileURLWithPath: arguments[1]), scope: Scope(folders: ["~", "/Applications"], ignored: arguments[2].split(separator: ",").map(String.init)), quality: .userInitiated,
                                       tell: { if case .ready = $0.names, ready.at == nil { ready.at = Date() } })
    index.start()
    while index.count == 0 || ready.at == nil { usleep(1 << 14) }
    print("\(index.count) names in \(String(format: "%.2f", ready.at!.timeIntervalSince(w))) s"); usleep(1 << 23)
    index.stop()
case "replay":
    // replay <index>: how high the files opened on this Mac come when they are searched for, in a copy of its own index
    // (`names.idx` and `opened.json`, which are only read). Says nothing of which files they are, unless asked with "aloud".
    let index = FilesIndex(folder: URL(fileURLWithPath: arguments[1]), scope: Scope(folders: [], ignored: []))
    guard index.openSaved() else { print("no index there"); exit(1) }
    for again in [false, true] {
        let all = index.replay(again: again)
        for slips in [false, true] {
            let some = all.filter { $0.hasSlip == slips }, weight = some.reduce(0) { $0 + $1.weight }, ms = some.map(\.ms).sorted()
            guard !some.isEmpty else { continue }
            func part(_ good: (Int) -> Bool) -> String { String(format: "%.1f%%", 100 * some.reduce(0) { $0 + (good($1.place) ? $1.weight : 0) } / weight) }
            print("\(again ? "opened before" : "never opened before"), \(slips ? "with a slip" : "as it is written"): \(some.count) searches, first \(part { $0 == 1 }), in five \(part { (1...5).contains($0) }), not in 64 \(part { $0 == 0 }), \(String(format: "%.2f ms, 95th %.2f", ms[ms.count / 2], ms[ms.count * 95 / 100]))")
        }
        if arguments.last == "aloud", !again { for one in all where one.place != 1 { print("  ", one.place, one.typed, "→", one.path) } }
    }
case "find":
    // find <index> <words> …: what is found in a copy of an index, and how long it takes.
    let index = FilesIndex(folder: URL(fileURLWithPath: arguments[1]), scope: Scope(folders: [], ignored: []))
    guard index.openSaved() else { print("no index there"); exit(1) }
    for query in arguments.dropFirst(2) {
        var hits: [FilesIndex.Hit] = [], ms: [Double] = []
        for _ in 0..<32 { ms.append(time { hits = index.searchNow(query, limit: 8) ?? [] }) }
        print("» \(query)  \(String(format: "%.2f ms", ms.sorted()[16]))")
        for hit in hits { print(String(format: "   %6.2f %@ %@", hit.score, "\(hit.match)", hit.path)) }
    }
case "serve":
    // Commands on the standard input, for tests: search, count, heard, settle, usage, stop.
    let index = open(arguments[1], arguments[2], latency: arguments.count > 3 ? Double(arguments[3])! : 0.1)
    emit(["count": index.count])
    while let line = readLine() {
        let word = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch word[0] {
        case "search": emit(["hits": index.search(word[1], limit: 1000).map(\.path)])
        case "now": emit(["hits": (index.searchNow(word[1], limit: 16) ?? []).map(\.path)])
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
