import AppKit
import Files
import PDFKit

/// File search in the app: the private index (`FilesIndex`) of the folders in Settings, while the setting is on and
/// Full Disk Access is given.
@Observable final class FileIndex: Feature {
    static let shared = FileIndex()
    let setting = Pref.files
    let needsAccessibility = false

    typealias Hit = FilesIndex.Hit
    typealias Line = FilesIndex.Line

    enum State: Equatable {
        case needsAccess, building(Int), ready(Int), off

        /// How many files are indexed; nil when there is no index to search.
        var count: Int? {
            switch self {
            case .building(let count), .ready(let count): count
            case .needsAccess, .off: nil
            }
        }
    }

    private(set) var state = State.off { didSet { show() } }
    /// `state` for a list on screen: `state` changes with every file made or deleted on the Mac, this once a second.
    private(set) var shown = State.off
    @ObservationIgnored private var showing: Task<Void, Never>?

    private func show() {
        guard showing == nil, shown != state else { return }
        shown = state
        showing = Task { [weak self] in try? await Task.sleep(for: .seconds(1)); self?.showing = nil; self?.show() }
    }

    /// Whether there are names to search, also while they are read again. Apart from `state`, which changes with every
    /// file: a search open on screen isn't done again for that.
    private(set) var isSearchable = false
    /// The text in the files: being read, or how many files' text is indexed.
    private(set) var contents = FilesIndex.Text.none
    @ObservationIgnored private var index: FilesIndex?
    @ObservationIgnored private var accessTimer: Timer?
    @ObservationIgnored private var scope: Scope?

    private static var wanted: Scope { Scope(folders: Pref.filesScopes.value, ignored: Pref.filesIgnored.value) }

    func start() {
        guard Permissions.hasFullDiskAccess else {
            state = .needsAccess
            // Granted in System Settings: noticed within a few seconds.
            accessTimer = .onMain(every: 3) { [weak self] in
                guard let self, Permissions.hasFullDiskAccess else { return }
                self.accessTimer?.invalidate()
                self.accessTimer = nil
                self.start()
            }
            return
        }
        Import.tidy(Store.folder)
        open(Self.wanted, in: Store.folder("Files"))
    }

    func open(_ scope: Scope, in folder: URL) {
        self.scope = scope
        state = .building(0)
        let index = FilesIndex(folder: folder, scope: scope, reader: Documents.read, changed: { path in Task { @MainActor in RecallFeature.shared.changed(path) } }, far: { FileIndex.far }) { state in
            Task { @MainActor in FileIndex.shared.told(state, of: scope) }
        }
        self.index = index
        index.start()
    }

    private func told(_ new: FilesIndex.State, of scope: Scope) {
        guard index != nil, scope == self.scope else { return }
        let state: State = switch new.names {
        case .off: .off
        case .building(let count): .building(count)
        case .ready(let count): .ready(count)
        }
        if state != self.state { self.state = state }
        if case .ready = state, !isSearchable { isSearchable = true }
        if new.text != contents { contents = new.text }
    }

    func stop() {
        accessTimer?.invalidate()
        accessTimer = nil
        index?.stop()
        index = nil
        isSearchable = false
        state = .off
        contents = .none
    }

    /// Folders to look in or to leave out may have changed.
    func refresh() {
        guard index != nil, Self.wanted != scope else { return }
        stop()
        start()
    }

    func rebuild() { index?.rebuild() }

    /// Changes still being gathered are asked for as the launcher opens, so what was just saved is found.
    func opening() { index?.refresh() }

    /// By name, off the main thread. Several words narrow it down: each is in the name or in its folders'.
    /// `strong`: only names with a word that starts with the text.
    @concurrent nonisolated func find(_ text: String, limit: Int, strong: Bool = false) async -> [Hit] {
        await index?.search(text, limit: limit, strong: strong, slips: !strong) { Task.isCancelled } ?? []
    }

    /// The same for the key just pressed, in less than a frame; nil when it can't be: then `find` has it a moment later.
    func findNow(_ text: String, limit: Int) -> [Hit]? { index?.searchNow(text, limit: limit) }

    @concurrent nonisolated func paths(_ endings: [Set<String>]) async -> [[(path: String, modified: Date)]] { await index?.files(ending: endings) ?? endings.map { _ in [] } }

    /// By what files say, off the main thread, newest first.
    @concurrent nonisolated func findText(_ text: String, limit: Int) async -> [Line] {
        await index?.lines(text, limit: limit) { Task.isCancelled } ?? []
    }
}

/// The text of PDFs and documents, read by this app run apart (`--read-documents`): a textbook takes hundreds of
/// megabytes, and all of it goes back when the process ends.
nonisolated enum Documents {
    @Sendable static func read(_ paths: [String]) -> [String] {
        guard let executable = Bundle.main.executableURL else { return paths.map { _ in "" } }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["--read-documents"]
        process.qualityOfService = .background
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return paths.map { _ in "" } }
        // The paths fit the pipe or are read as they come: the other side reads all of them first.
        try? input.fileHandleForWriting.write(contentsOf: Data(paths.joined(separator: "\0").utf8))
        try? input.fileHandleForWriting.close()
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        // One that brought the reader down leaves the rest without text, not the index.
        let texts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return paths.indices.map { $0 < texts.count ? texts[$0] : "" }
    }

    static func run() {
        let paths = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).split(separator: "\0").map(String.init)
        for (n, path) in paths.enumerated() {
            let text = autoreleasepool { text(of: URL(fileURLWithPath: path)).replacing("\0", with: " ") }
            FileHandle.standardOutput.write(Data(((n > 0 ? "\0" : "") + text).utf8))
        }
    }

    private static func text(of url: URL) -> String {
        guard url.pathExtension.lowercased() == "pdf" else {
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
        }
        // Page by page, until there is as much as is kept.
        guard let document = PDFDocument(url: url), !document.isLocked else { return "" }
        var text = ""
        for index in 0..<document.pageCount where text.utf8.count < 512 << 10 {
            autoreleasepool { if let page = document.page(at: index)?.string { text += page + "\n" } }
        }
        return text
    }
}
