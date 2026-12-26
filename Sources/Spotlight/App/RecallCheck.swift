import AppKit
import Files
import Foundation
import QuartzCore

/// Invented notes, clips and pages, and what someone would type who half remembers them: how often the right one is first.
enum RecallCheck {
    static func run(_ things: String, _ queries: String) {
        func rows(_ file: String) -> [[String]] { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }.filter { $0.count == 2 } }
        let folder = Store.folder("check-recall")
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: old) }
        let recall = Recall(folder), all = rows(things)
        func now() -> Double { CACurrentMediaTime() * 1000 }
        var from = now()
        guard CLI.wait({ await Embedder.shared.load() }) else { return print("no model: put \(Embedder.model.file) in \(Store.folder("Models").path)") }
        print("loaded in \(Int(now() - from)) ms"); from = now()
        CLI.wait {
            var made: [Recall.Made] = []
            for row in all { let text = row[1]; made.append(await Recall.read(Recall.Thing(source: .clip, key: row[0], stamp: "1", title: nil) { _ in text }, beginning: false)) }
            let found = await Embedder.reader.things(made.flatMap { $0.parts.map { (title: nil, text: $0) } }, turn: { _ in 2048 }) ?? []
            var from = 0
            await recall.keep(made.map { one in defer { from += one.parts.count }; return (one, Array(found[from..<(from + one.parts.count)])) })
        }
        print(String(format: "%d things read, %.1f ms each", all.count, (now() - from) / Double(all.count)))
        var first = 0, three = 0, times: [Double] = []
        let asked = rows(queries)
        for row in asked {
            from = now()
            let found = CLI.wait { await recall.find(row[0], least: 0) }
            times.append(now() - from)
            let at = found.firstIndex { $0.key == row[1] } ?? 99
            if at == 0 { first += 1 } else { print("  \(row[0]): \(at + 1), after \(found.first?.part.prefix(48) ?? "")") }
            if at < 3 { three += 1 }
        }
        print(String(format: "first %d of %d, in the first three %d, %.1f ms a search", first, asked.count, three, times.sorted()[times.count / 2]))
        CLI.wait { await recall.forget(.clip, ["h1"]) }
        print("deleted is gone: \(!CLI.wait { await recall.find("hotel wifi", least: 0) }.contains { $0.key == "h1" })")
        let long = (0..<900).map { "word\($0)" }.joined(separator: " ")
        print("a long text without a full stop: \(Recall.parts(long, most: 16).map { $0.split(separator: " ").count })")
    }

    /// Real files, read from nothing: how soon they can be found, how long a search takes meanwhile, and how soon a new one is.
    static func scale(_ folders: [String]) {
        let files = FileManager.default, place = Store.folder("check-files"), index = Store.folder("check-index")
        for old in [place, index] { for one in (try? files.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? [] { try? files.removeItem(at: one) } }
        CLI.wait { await Recall.shared.forgetAll() }
        (Pref.files.value, Pref.recall.value, Pref.clipboard.value, Pref.rewind.value) = (true, true, false, false)
        FileIndex.shared.open(Scope(folders: [place.path] + folders, ignored: Pref.filesIgnored.value), in: index)
        CLI.wait(upTo: 20) { FileIndex.shared.isSearchable }
        let listing = CACurrentMediaTime(), all = CLI.wait { await FileIndex.shared.documents() }
        print("listed in \(Int((CACurrentMediaTime() - listing) * 1000)) ms: \(all.count) files: " + Recall.Source.allCases.map { one in "\(one) \(all.count { $0.source == one })" }.joined(separator: ", "))
        let from = CACurrentMediaTime()
        func since(_ at: Double) -> String { String(format: "%.1f s", CACurrentMediaTime() - at) }
        // `only`: how long the listing takes, on more files than can be read here.
        if folders.last == "only" { return }
        RecallFeature.shared.start()
        var times: [Double] = []
        CLI.wait(upTo: 24) {
            CLI.wait(upTo: 3) { false }
            let at = CACurrentMediaTime(); _ = CLI.wait { await Recall.shared.find("how the \(["waveform", "calendar", "keyboard", "password"].randomElement()!) \(times.count) works") }; times.append((CACurrentMediaTime() - at) * 1000)
            return CLI.wait { await Recall.shared.count } >= all.count
        }
        print("\(CLI.wait { await Recall.shared.count }) can be found after \(since(from)); a search meanwhile: \(times.sorted().map { "\(Int($0))" }.joined(separator: " ")) ms")
        print("spent: \(RecallFeature.shared.spent)")
        func soon(_ name: String, _ query: String, _ make: (URL) -> Void) {
            let file = place.appendingPathComponent(name)
            make(file); CLI.wait(upTo: 0.25) { false }; FileIndex.shared.opening()
            let at = CACurrentMediaTime()
            var heard: String?
            CLI.wait(upTo: 12) { heard = CLI.wait { await FileIndex.shared.find(name, limit: 1) }.first?.path.hasSuffix(name) == true ? since(at) : nil; return heard != nil }
            print("  in the file index after \(heard ?? "never")")
            CLI.wait(upTo: 20) { CLI.wait(upTo: 0.2) { false }; return CLI.wait { await Recall.shared.find(query) }.first?.key.hasSuffix(name) == true }
            let found = CLI.wait { await Recall.shared.find(query) }.first
            print("\(found?.key.hasSuffix(name) == true ? "ok  " : "FAIL") new \(name), “\(query)”: \(since(at)), \(String(format: "%.2f", found?.near ?? 0)) \(found?.part.prefix(120).replacingOccurrences(of: "\n", with: " / ") ?? "")")
        }
        soon("Kiln.md", "what temperature to fire the pottery") { try? "The bisque goes to 1000 degrees, the glaze to 1240. Leave the lid shut until morning.".write(to: $0, atomically: true, encoding: .utf8) }
        for (name, query) in [("Tahoe Day", "photo of a lake with mountains")] {
            let folder = "/System/Library/Desktop Pictures", one = (try? files.contentsOfDirectory(atPath: folder))?.filter { $0.hasSuffix(".heic") }.sorted() ?? []
            print("pictures there: \(one.joined(separator: ", ")) \(name) \(query)")
            for pic in one.prefix(3) { print("  \(pic): \(CLI.wait { await Seeing.shared.words(folder + "/" + pic) }?.prefix(160) ?? "nothing")") }
        }
        soon("IMG_4021.png", "screenshot of a budget with oven and fridge prices") { file in if let made = Showcase.Made.budget.picture { try? NSBitmapImageRep(cgImage: made).representation(using: .png, properties: [:])?.write(to: file) } }
        let screen = FilesScreen(query: "")
        for query in ["how dictation decides when a sentence is settled", "code that draws the waveform", "keeping the mac awake"] {
            let at = CACurrentMediaTime(), out = CLI.wait { await screen.later(for: query, filter: nil) { _ in } } ?? []
            print("files, \(query) [\(Int((CACurrentMediaTime() - at) * 1000)) ms]: " + out.map { ($0.title ?? "-") + " " + $0.items.prefix(4).map { ($0.id as NSString).lastPathComponent }.joined(separator: ", ") }.joined(separator: " | "))
        }
        print("after \(since(from)), \(RecallFeature.shared.left) still to be read whole")
        RecallFeature.shared.stop(); FileIndex.shared.stop()
        CLI.wait { await Recall.shared.forgetAll() }
        Pref.files.value = false
    }

    /// All of it together: files on a disk, dictations and pages, read in the background as in the app, then found and deleted.
    static func whole(_ folder: URL?) {
        let files = FileManager.default, place = Store.folder("check-files"), index = Store.folder("check-index")
        for old in [place, index] { for one in (try? files.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? [] { try? files.removeItem(at: one) } }
        CLI.wait { await Recall.shared.forgetAll() }
        for (name, text) in [("Boiler.md", "The plumber said the boiler pressure should stay between 1 and 1.5 bar. Call him if it drops again."), ("Moving.txt", "Redirect the post, cancel the internet, book a van and hand back the keys."),
                             ("Tides.md", "The harbour empties twice a day. By six the boats lean on their keels."), ("code.swift", "let boiler = Boiler(pressure: 1.5)")] { try? text.write(to: place.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let had = Pref.clipboard.value
        Pref.clipboard.value = false
        defer { Pref.clipboard.value = had }
        (Pref.files.value, Pref.recall.value, Pref.dictation.value, Pref.dictationKeep.value) = (true, true, true, 256)
        FileIndex.shared.open(Scope(folders: [place.path], ignored: []), in: index)
        CLI.wait(upTo: 8) { FileIndex.shared.isSearchable }
        let history = Transcripts.shared
        history.clear()
        for text in ["Pick up milk, eggs and the good bread on the way home.", "Can you move the meeting to Thursday at 3?"] { history.add(text, [Float](repeating: 0, count: 90_000), app: "Notes") }
        Showcase.remember(ago: 3600 * 24)
        let from = CACurrentMediaTime()
        RecallFeature.shared.start()
        CLI.wait(upTo: 40) { RecallFeature.shared.isReady && RecallFeature.shared.left == 0 }
        print(String(format: "read %d things in %.1f s", CLI.wait { await Recall.shared.count }, CACurrentMediaTime() - from))
        func ask(_ query: String, _ wanted: String) {
            let at = CACurrentMediaTime(), found = CLI.wait { await Everything.find(query) }, took = (CACurrentMediaTime() - at) * 1000
            print(String(format: "%@  %@ → %@  [%.0f ms]", found.first?.title.contains(wanted) == true ? "ok  " : "FAIL", query, found.prefix(3).map { String($0.title.prefix(28)) }.joined(separator: " | "), took))
        }
        ask("heating pressure", "Boiler"); ask("groceries for tonight", "milk"); ask("things to do when we move house", "Moving"); ask("holiday in portugal", "Lisbon"); ask("rossio", "Lisbon"); ask("baking a loaf", "Slow bread"); ask("Tides", "Tide")
        print("nothing sure for something unrelated: \(CLI.wait { await Everything.find("football scores tonight", sure: true) }.isEmpty)")
        let model = LauncherModel()
        for query in ["heating pressure", "holiday in portugal", "safari", "lunch with sam friday 1pm", "football scores"] {
            model.reset(to: [RootScreen.shared]); model.setQuery(query); CLI.wait(upTo: 8) { model.pending == nil }
            print("main search, \(query): " + model.sections.map { ($0.title ?? "-") + " " + $0.items.prefix(3).map { String($0.title.prefix(24)) }.joined(separator: ", ") }.joined(separator: " | "))
        }
        history.clear(); try? files.removeItem(at: place.appendingPathComponent("Boiler.md"))
        CLI.wait(upTo: 3) { false }
        print("deleted dictations are gone: \(CLI.wait { await Recall.shared.known(.said) }.isEmpty)")
        if let folder {
            Bench.pictures(folder, [("everything", EverythingScreen(query: "holiday in portugal")), ("everything-empty", EverythingScreen()), ("everything-docs", EverythingScreen(query: "heating pressure"))])
        }
        CLI.wait { await Rewind.shared.forgetAll(); await Recall.shared.forgetAll() }
        (Pref.files.value, Pref.rewind.value) = (false, false)
        FileIndex.shared.stop()
    }
}
