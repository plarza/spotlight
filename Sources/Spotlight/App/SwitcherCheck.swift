import AppKit

/// `Spotlight --check-switcher <report>`: the switcher's order, checked on
/// real windows. Two helper apps (this binary with `--window-host`) open
/// windows; they are brought forward, focused without raising, switched to,
/// minimized and hidden the ways a person would, and after each step the
/// order the switcher works from must be the one Windows' Alt-Tab would show.
/// Writes what it saw to the report and exits 0 when every step held.
///
/// Run through `open`, so it has the app's own Accessibility grant:
/// `Tests/switcher.sh` does that.
enum SwitcherCheck {
    static func run(report path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var lines: [String] = []
        var failed = false
        let log = { (line: String) in
            lines.append(line)
            try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        // It opens real windows and moves them about: only for whoever sits at this Mac, never for an agent.
        guard CommandLine.arguments.contains("--on-my-screen") else {
            log("FAIL it opens windows on the display: Tests/switcher.sh --on-my-screen, by the person in front of it")
            exit(1)
        }
        let previous = NSWorkspace.shared.frontmostApplication
        _ = WindowWatcher.shared.start { _ in }
        guard AXIsProcessTrusted() else {
            log("FAIL no Accessibility: run it through open, as Tests/switcher.sh does")
            exit(1)
        }

        guard let one = WindowHost(name: "one"), let two = WindowHost(name: "two") else {
            log("FAIL the helper apps did not start")
            exit(1)
        }
        let finish = { (code: Int32) -> Never in
            one.quit()
            two.quit()
            previous?.activate()
            exit(code)
        }
        // Every window is opened, then brought forward once, so each step
        // starts from a known order.
        let a = one.open("A"), b = one.open("B"), c = two.open("C")
        guard let a, let b, let c else {
            log("FAIL the helper windows did not open")
            finish(1)
        }
        var names = [a: "A", b: "B", c: "C"]
        // What the switcher would show: the history, only these windows.
        let order = { () -> String in
            WindowWatcher.shared.recent.compactMap { names[$0] }.joined()
        }
        let step = { (what: String, expected: String, act: () -> Void) in
            act()
            // Long enough for the window server and the watcher's own
            // looks after a switch.
            pause(WindowHistory.expectation + 0.4)
            let seen = order()
            let ok = seen.hasPrefix(expected)
            if !ok { failed = true }
            log("\(ok ? "ok  " : "FAIL") \(what): expected \(expected), saw \(seen)")
        }

        step("bring A, then C, then B forward", "BCA") {
            one.raise("A"); pause(0.3)
            two.raise("C"); pause(0.3)
            one.raise("B")
        }
        step("another app's window brought forward", "CBA") { two.raise("C") }
        step("within one app", "ACB") { one.raise("A") }
        step("focus follows mouse: C gets the keyboard, not raised", "ACB") {
            WindowActions.focusWithoutRaising(c, pid: two.pid)
        }
        // The app being switched to can bring its other window forward as
        // it activates: that is the switch, not a use of that window.
        step("switch to C, then back to B", "BCA") {
            focus(c, pid: two.pid); pause(WindowHistory.expectation + 0.3)
            focus(b, pid: one.pid)
        }
        step("switch to A", "ABC") { focus(a, pid: one.pid) }
        step("minimize A: it goes last", "BCA") { one.minimize("A") }
        step("bring A back", "ABC") { one.restore("A") }
        step("hide the app with C: it goes last", "ABC") { two.hide() }
        let d = one.open("D")
        if let d { names[d] = "D" }
        // macOS can refuse the helper's activation, so D may open behind
        // other windows: it leads only when it really opened in front.
        pause(0.3)
        if WindowServer.windows(onScreenOnly: true).first?.id == d {
            step("open a new window D in front", "DABC") {}
        } else {
            step("open a new window D behind others: it goes last", "ABCD") {}
        }

        // Apps running now that turn accessibility away (some Electron and
        // Tauri apps) still get a card for each window on screen, not an
        // icon as if they had none.
        let server = WindowServer.windows()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            var answer: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                AXUIElement.application(pid), kAXWindowsAttribute as CFString, &answer) == .apiDisabled
            else { continue }
            let onScreen = Set(server.filter { $0.pid == pid && $0.isOnScreen }.map(\.id))
            let listed = Set(AppWindows.list(pid, from: server).map(\.id))
            let ok = onScreen.isSubset(of: listed)
            if !ok { failed = true }
            log("\(ok ? "ok  " : "FAIL") \(app.localizedName ?? "\(pid)") turns accessibility away: "
                + "\(onScreen.count) on screen, \(listed.count) listed")
            // And switching to its window brings that window to the top, from
            // behind one of the helper's.
            guard let window = AppWindows.list(pid).first else { continue }
            one.raise("A")
            pause(0.5)
            WindowActions.activate(app, window: window)
            pause(1.0)
            let top = WindowServer.windows(onScreenOnly: true).first?.id
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let switched = top == window.id && front == pid
            if !switched { failed = true }
            log("\(switched ? "ok  " : "FAIL") switch to \(app.localizedName ?? "\(pid)"): its window on top (top \(top ?? 0), want \(window.id), front \(front ?? 0), want \(pid))")
        }
        log(failed ? "FAIL" : "PASS")
        finish(failed ? 1 : 0)
    }

    /// Switches as the switcher does.
    private static func focus(_ window: CGWindowID, pid: pid_t) {
        WindowActions.focus(AppWindow(id: window, pid: pid, title: "", hiddenSpace: nil, element: nil))
    }

    /// Lets the main run loop (and the watcher's notifications) run.
    static func pause(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

/// A helper app with windows, driven over its standard input.
private final class WindowHost {
    let pid: pid_t
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()

    init?(name: String) {
        process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--window-host", name]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        guard (try? process.run()) != nil else { return nil }
        pid = process.processIdentifier
        guard ask("ready") == "ready" else { return nil }
    }

    func open(_ title: String) -> CGWindowID? { ask("open \(title)").flatMap { CGWindowID($0) } }
    func raise(_ title: String) { _ = ask("raise \(title)") }
    func minimize(_ title: String) { _ = ask("minimize \(title)") }
    func restore(_ title: String) { _ = ask("restore \(title)") }
    func hide() { _ = ask("hide") }
    func quit() { input.write("quit\n".data(using: .utf8)!); process.waitUntilExit() }

    /// Sends a command and waits for its one-line answer.
    private func ask(_ command: String) -> String? {
        input.write((command + "\n").data(using: .utf8)!)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let newline = buffer.firstIndex(of: 0x0a) {
                let line = String(decoding: buffer[..<newline], as: UTF8.self)
                buffer.removeSubrange(...newline)
                return line
            }
            let chunk = output.availableData
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
        }
        return nil
    }

    /// `--window-host`: a regular app that opens and moves windows as told.
    static func run() {
        NSApplication.shared.setActivationPolicy(.regular)
        // Commands arrive on stdin, one per line; windows are the main thread's.
        Thread {
            while let line = readLine() {
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                DispatchQueue.main.async { MainActor.assumeIsolated { handle(parts) } }
            }
            exit(0)
        }.start()
        NSApplication.shared.run()
    }

    private static var windows: [String: NSWindow] = [:]

    private static func reply(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private static func handle(_ parts: [String]) {
        let app = NSApplication.shared
        let title = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "ready":
            reply("ready")
        case "open":
            let index = CGFloat(windows.count)
            let window = NSWindow(
                contentRect: NSRect(x: 200 + index * 60, y: 200 + index * 40, width: 420, height: 300),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Switcher check \(title)"
            window.isReleasedWhenClosed = false
            windows[title] = window
            app.activate()
            window.makeKeyAndOrderFront(nil)
            reply("\(window.windowNumber)")
        case "raise":
            app.activate()
            windows[title]?.makeKeyAndOrderFront(nil)
            reply("ok")
        case "minimize":
            windows[title]?.miniaturize(nil)
            reply("ok")
        case "restore":
            app.activate()
            windows[title]?.deminiaturize(nil)
            reply("ok")
        case "hide":
            app.hide(nil)
            reply("ok")
        default:
            exit(0)
        }
    }
}

enum WindowHostTool {
    static func run() { WindowHost.run() }
}
