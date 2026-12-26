import AppKit
import ApplicationServices
import Private
import SwiftUI

/// The spelling of a text view that belongs to another process, off every display: read, found on screen and put right as in any app.
enum FieldCheck {
    static let text = "I think there going to be late. The meeting is no Tuesday.\nCan you sent me the file? Thanks fro the lift yesterday.\n\nEverything here is fine as it is."

    /// macOS tells nobody of a window that can't be seen: the app names the view as the one with the keyboard itself.
    private final class Host: NSApplication {
        nonisolated(unsafe) static var field: NSTextView?
        nonisolated override var accessibilityFocusedUIElement: Any? { Self.field }
    }

    static func host() -> Never {
        let app = Host.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let scroll = NSTextView.scrollableTextView()
        window.contentView = scroll
        let view = scroll.documentView as! NSTextView
        view.string = text; view.font = .systemFont(ofSize: 15); view.allowsUndo = true
        view.setSelectedRange(NSRange(location: 31, length: 0))
        Unseen.open(window)
        window.makeFirstResponder(view)
        Host.field = view
        print("open"); fflush(stdout)
        app.run()
        exit(0)
    }

    /// The field a page has, with or without the keyboard.
    private static func search(_ at: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
        if at.role == kAXTextAreaRole { return at }
        guard depth < 32 else { return nil }
        for one in at.value(kAXChildrenAttribute) as [AXUIElement]? ?? [] { if let found = search(one, depth + 1) { return found } }
        return nil
    }

    /// `other`: a browser started for this, its page a text area with `text` in it.
    static func run(_ folder: URL?, in other: pid_t? = nil) -> Int32 {
        var failed: Int32 = 0
        func say(_ what: String, _ good: Bool, _ more: String = "") { print("\(good ? "ok  " : "FAIL")  \(what)  \(more)"); if !good { failed += 1 } }
        guard AXIsProcessTrusted() else { print("not allowed to look into other apps: nothing checked"); return 2 }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { print("the screen is locked, and macOS shows no app's windows to another: nothing checked"); return 2 }
        let process = Process(), out = Pipe()
        if other == nil {
        process.executableURL = Bundle.main.executableURL; process.arguments = ["--field-host"]; process.standardOutput = out
        guard (try? process.run()) != nil else { return 1 }
        _ = out.fileHandleForReading.availableData
        }
        defer { if other == nil { process.terminate() } }
        var field: AXUIElement?
        if let other {
            guard let app = NSRunningApplication(processIdentifier: other)?.bundleURL, let web = Field.web(app) else { say("It is known for a browser", false); return 1 }
            CLI.wait { await Field.shared.open(other, web) }
            let from = CACurrentMediaTime()
            CLI.wait(upTo: 12) { field = CLI.wait { await Field.shared.focused(other) } ?? search(.application(other)); return field != nil }
            print("found after \(Int((CACurrentMediaTime() - from) * 1000)) ms, with the keyboard: \(CLI.wait { await Field.shared.focused(other) } != nil)")
        } else { CLI.wait(upTo: 3) { field = CLI.wait { await Field.shared.focused(process.processIdentifier) }; return field != nil } }
        guard let field, let seen = CLI.wait({ await Field.shared.read(field) }) else { say("The text view is found", false); return 1 }
        say("What it says is read", seen.text == text); say("The caret", other != nil || seen.caret == 31, "\(seen.caret)"); say("It is a text field", Field.isText(field))
        let whole = text as NSString
        var marks: [(NSRange, Mistake)] = [], at = 0
        while at < whole.length {
            let line = whole.paragraphRange(for: NSRange(location: at, length: 0))
            for one in CLI.wait({ await Speller.check(whole.substring(with: line)) }) { marks.append((NSRange(location: line.location + one.range.location, length: one.range.length), one)) }
            at = line.location + line.length
        }
        say("Its mistakes", marks.map(\.1.word) == ["there", "no", "sent", "fro"], marks.map { "\($0.1.word) → \($0.1.instead)" }.joined(separator: ", "))
        var places: [CGRect?] = []
        let asked = CACurrentMediaTime()
        CLI.wait(upTo: 8) { places = CLI.wait { await Field.shared.places(field, marks.map(\.0)) }; return places.allSatisfy { $0 != nil } }
        print("placed after \(Int((CACurrentMediaTime() - asked) * 1000)) ms")
        say("Where they are", places.allSatisfy { $0 != nil && seen.frame.contains($0!) }, places.map { $0.map { "\(Int($0.minX - seen.frame.minX)),\(Int($0.minY - seen.frame.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "none" }.joined(separator: "  "))
        if other != nil {
            say("It is in a page", Field.isInPage(field))
            // Chrome takes no text but what is typed, and a test types nothing: each word is selected, and left for typing.
            for (range, one) in marks.reversed() {
                let start = CACurrentMediaTime(), done = CLI.wait { await Field.shared.replace(field, range, one.word, one.instead[0]) }, took = Int((CACurrentMediaTime() - start) * 1000), chosen: String? = field.value(kAXSelectedTextAttribute)
                say("\(one.word) is selected to be typed over", done == .typed && chosen == one.word, "\(done), \(chosen ?? "nothing"), \(took) ms")
            }
            CLI.wait { await Field.shared.select(field, 33) }
            CLI.wait(upTo: 1) { CLI.wait { await Field.shared.read(field) }?.caret == 33 }
            say("The caret goes where it's put", CLI.wait { await Field.shared.read(field) }?.caret == 33)
            say("A word that isn't there is left alone", CLI.wait { await Field.shared.replace(field, NSRange(location: 8, length: 5), "their", "there") } == .gone)
            return failed
        }
        for (range, one) in marks.reversed() { let done = CLI.wait { await Field.shared.replace(field, range, one.word, one.instead[0]) }; say("\(one.word) becomes \(one.instead[0])", done == .done, "\(done)") }
        let now = CLI.wait { await Field.shared.read(field) }?.text ?? ""
        say("All of it", now == "I think they're going to be late. The meeting is on Tuesday.\nCan you send me the file? Thanks for the lift yesterday.\n\nEverything here is fine as it is.", now.replacingOccurrences(of: "\n", with: " / "))
        CLI.wait { await Field.shared.select(field, 33) }
        say("The caret goes where it's put", CLI.wait { await Field.shared.read(field) }?.caret == 33)
        say("A word that has changed meanwhile is left alone", CLI.wait { await Field.shared.replace(field, NSRange(location: 8, length: 5), "there", "their") } == .gone)
        if let folder { picture(folder) }
        return failed
    }

    /// The marks and what is offered, on a page of text drawn here.
    private static func picture(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .darkAqua); LauncherView.isPicture = true
        let mistake = Mistake(range: NSRange(location: 0, length: 5), word: "there", instead: ["they're", "there"]), model = Bubble.Model()
        model.mark = Proofreader.Mark(mistake: mistake, range: mistake.range, place: nil); model.isShown = true
        let size = BubbleView.size(model.mark!), panel = OverlayPanel { BubbleView(model: model, pick: { _, _ in }, ignore: { _ in }) }
        panel.setFrame(NSRect(origin: Unseen.origin, size: size), display: false); Unseen.open(panel)
        for _ in 0..<8 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); panel.displayIfNeeded() }
        try? Unseen.picture(of: panel)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("bubble.png"))
        panel.orderOut(nil)
    }
}
