import AzaSystem
import CryptoKit
import Foundation

/// The speech models there are: their names, what they can do, and where their files are on Hugging Face (Resources/models.json).
nonisolated struct SpeechModel: Codable, Identifiable, Hashable, Sendable {
    let id, name, about, maker, repository, revision, file: String
    let size: Int64, sha256, parameters: String
    let languages: [String]
    /// Words wrong of a hundred, by language.
    let errors: [String: Double]
    /// Seconds of sound read in one, on a modest laptop: only good for telling two models apart.
    let speed: Double?
    let isRecommended: Bool

    static let all: [SpeechModel] = Bundle.main.url(forResource: "models", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([SpeechModel].self, from: $0) } ?? []
    static let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
    static let standard = "parakeet-unified-en-0.6b"

    /// The one chosen.
    static var chosen: SpeechModel? { byID[Pref.dictationModel.value] ?? byID[standard] }

    var url: URL { Store.folder("Models").appendingPathComponent(file) }
    var isThere: Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) == size }
    var source: URL { URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file)")! }
    var page: URL { URL(string: "https://huggingface.co/\(repository)")! }

    var isEnglishOnly: Bool { languages == ["en"] }
    /// It has to be in memory whole, beside everything else.
    var fits: Bool { size < Int64(ProcessInfo.processInfo.physicalMemory) * 5 / 8 }

    var bytes: String { size.formatted(.byteCount(style: .file)) }
    static func name(of language: String) -> String { Locale.current.localizedString(forIdentifier: language)?.capitalizedFirst ?? language }
    var spoken: String { languages.count == 1 ? Self.name(of: languages[0]) : "\(languages.count) languages" }

    /// Of a hundred words, how many are right: in English, or in the one language it's for.
    var accuracy: (language: String, percent: Double)? {
        guard let language = errors["en"] != nil ? "en" : errors.min(by: { $0.value < $1.value })?.key, let error = errors[language] else { return nil }
        return (language, 100 - error)
    }
    var pace: String? { speed.map { $0 >= 20 ? "Very fast" : $0 >= 8 ? "Fast" : $0 >= 3 ? "Medium" : "Slow" } }

    /// The language to tell it: the one set, or for a model that can't hear which it is, this Mac's.
    func hint(_ set: String, detects: Bool, knows: [String]) -> String? {
        if !set.isEmpty, let same = knows.first(where: { $0 == set }) ?? knows.first(where: { $0.hasPrefix(set) }) { return same }
        guard !detects, knows.count > 1 else { return nil }
        let own = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return own.lazy.compactMap { code in knows.first { $0.hasPrefix(code) } }.first ?? knows.first { $0.hasPrefix("en") } ?? knows.first
    }
}

/// Which of them are on this Mac, and those on their way.
@Observable final class SpeechModels {
    static let shared = SpeechModels()
    enum State: Equatable { case missing, coming(Double), checking, there, failed(String) }

    private var states: [String: State] = [:]
    /// The one chosen is being put in memory, and for the first time made ready for the graphics chip.
    private(set) var isLoading = false
    @ObservationIgnored private var downloads: [String: URLSessionDownloadTask] = [:]
    /// Where a download broke off.
    @ObservationIgnored private var halves: [String: Data] = [:]

    private init() { for model in SpeechModel.all + [Embedder.model, Embedder.sight, Judge.model] where model.isThere { states[model.id] = .there } }

    subscript(_ model: SpeechModel) -> State { states[model.id] ?? .missing }
    var isReady: Bool { SpeechModel.chosen.map { self[$0] == .there } ?? false }
    var downloaded: [SpeechModel] { SpeechModel.all.filter { self[$0] == .there } }

    /// Another app may have brought the one chosen: that file is used, in no more room, since the disk keeps one copy.
    func look() async {
        guard let model = SpeechModel.chosen, self[model] == .missing, await Self.adopt(model) else { return }
        states[model.id] = .there
    }

    func use(_ model: SpeechModel) {
        guard self[model] == .there else { return }
        Pref.dictationModel.value = model.id
        if !Pref.dictationLanguage.value.isEmpty, !model.languages.contains(Pref.dictationLanguage.value) { Pref.dictationLanguage.value = "" }
        Task { await prepare() }
        if Pref.dictation.value { Dictation.shared.refresh() }
    }

    /// In memory and warm, so the first words don't wait for it.
    func prepare() async {
        guard let model = SpeechModel.chosen, self[model] == .there else { return }
        isLoading = true
        let isGood = await Speech.shared.warm(model)
        isLoading = false
        if !isGood, SpeechModel.chosen == model { Toast.show("Couldn’t load \(model.name)", symbol: "exclamationmark.triangle") }
    }

    func fetch(_ model: SpeechModel) {
        switch self[model] { case .coming, .checking, .there: return; case .missing, .failed: break }
        states[model.id] = .coming(0)
        Task {
            if await Self.adopt(model) { return arrived(model) }
            guard case .coming = self[model] else { return }
            let free = (try? Store.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
            guard free > model.size + 1 << 30 else { return states[model.id] = .failed("Not enough disk space") }
            let done: @Sendable (URL?, URLResponse?, (any Error)?) -> Void = { file, answer, error in
                // The file is gone once this returns.
                let kept = file.flatMap { from -> URL? in
                    let to = model.url.appendingPathExtension("part")
                    try? FileManager.default.removeItem(at: to)
                    return (try? FileManager.default.moveItem(at: from, to: to)) == nil ? nil : to
                }
                let isGood = [200, 206].contains((answer as? HTTPURLResponse)?.statusCode), half = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                Task { @MainActor in await SpeechModels.shared.landed(model, isGood ? kept : nil, half: half) }
            }
            let task = halves.removeValue(forKey: model.id).map { URLSession.shared.downloadTask(withResumeData: $0, completionHandler: done) } ?? URLSession.shared.downloadTask(with: model.source, completionHandler: done)
            downloads[model.id] = task
            task.resume()
            // As often as it can be seen to change.
            while downloads[model.id] === task {
                try? await Task.sleep(for: .milliseconds(256))
                let part = Double(task.countOfBytesReceived) / Double(model.size)
                if case .coming(let was) = self[model], Int(part * 100) != Int(was * 100), downloads[model.id] === task { states[model.id] = .coming(min(part, 1)) }
            }
        }
    }

    func cancel(_ model: SpeechModel) {
        guard case .coming = self[model] else { return }
        states[model.id] = .missing
        downloads.removeValue(forKey: model.id)?.cancel(byProducingResumeData: { half in Task { @MainActor in SpeechModels.shared.halves[model.id] = half } })
    }

    func delete(_ model: SpeechModel) {
        guard self[model] == .there else { return }
        try? FileManager.default.removeItem(at: model.url)
        states[model.id] = .missing
        guard SpeechModel.chosen == model else { return }
        Task { await Speech.shared.free() }
        // Another that is here takes over.
        if let next = downloaded.first(where: \.isRecommended) ?? downloaded.first { use(next) } else { Dictation.shared.refresh() }
    }

    private func landed(_ model: SpeechModel, _ file: URL?, half: Data?) async {
        guard downloads.removeValue(forKey: model.id) != nil else { file.map { try? FileManager.default.removeItem(at: $0) }; return }
        guard let file else { halves[model.id] = half; return states[model.id] = .failed("Download failed") }
        states[model.id] = .checking
        guard await Self.isWhole(file, model) else {
            try? FileManager.default.removeItem(at: file)
            return states[model.id] = .failed("The file was damaged on the way")
        }
        try? FileManager.default.removeItem(at: model.url)
        try? FileManager.default.moveItem(at: file, to: model.url)
        arrived(model)
    }

    private func arrived(_ model: SpeechModel) {
        guard model.isThere else { return states[model.id] = .failed("Download failed") }
        let isFirst = !isReady
        states[model.id] = .there
        if model != Embedder.sight { Toast.show("\(model.name) downloaded", symbol: "checkmark") }
        if model == Embedder.model || model == Embedder.sight { return RecallFeature.shared.again() }
        if model == Judge.model { return }
        if isFirst || SpeechModel.chosen == model { use(model); if Pref.dictation.value { Dictation.shared.start() } }
    }

    @concurrent private nonisolated static func isWhole(_ file: URL, _ model: SpeechModel) async -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        var hash = SHA256()
        while let part = autoreleasepool(invoking: { try? handle.read(upToCount: 1 << 23) }), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == model.sha256
    }

    @concurrent private nonisolated static func adopt(_ model: SpeechModel) async -> Bool {
        let files = FileManager.default, cache = URL(fileURLWithPath: "~/.cache/huggingface/hub/models--\(model.repository.replacingOccurrences(of: "/", with: "--"))/snapshots".expandingTilde)
        for folder in (try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [] {
            let found = folder.appendingPathComponent(model.file).resolvingSymlinksInPath()
            if files.fileExists(atPath: found.path), (try? files.copyItem(at: found, to: model.url)) != nil { return model.isThere }
        }
        return false
    }
}
