import AppKit
import AzaSystem
import Carbon.HIToolbox
import SwiftUI

/// The speech models: which are on this Mac, which is used, and the rest to download.
final class ModelsScreen: Screen {
    let title = "Speech models", placeholder = "Search speech models", symbol = "waveform", layout = ScreenLayout.split
    let filters = ["All", "Downloaded", "English", "Multilingual"]
    var initialSelection: String? { SpeechModel.chosen.map { "model:" + $0.id } }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let store = SpeechModels.shared, typed = query.trimmed
        let all = SpeechModel.all.filter { model in
            switch filter {
            case "Downloaded": guard store[model] == .there else { return false }
            case "English": guard model.languages.contains("en") else { return false }
            case "Multilingual": guard model.languages.count > 1 else { return false }
            default: break
            }
            return typed.isEmpty || ([model.name, model.maker] + model.languages.map(SpeechModel.name(of:))).contains { $0.localizedCaseInsensitiveContains(typed) }
        }
        func isHere(_ model: SpeechModel) -> Bool { switch store[model] { case .there, .coming, .checking: true; default: false } }
        // The best first: in English if that is what is asked for, or else as they come.
        let rest = all.filter { !isHere($0) }, sorted = filter == "English" ? rest.sorted { $0.errors["en"] ?? 100 < $1.errors["en"] ?? 100 } : rest
        let sections = [ResultSection(title: "On this Mac", items: all.filter(isHere).map(Self.item)), ResultSection(title: "Recommended", items: sorted.filter(\.isRecommended).map(Self.item)),
                        ResultSection(title: "More models", items: sorted.filter { !$0.isRecommended }.map(Self.item))].filter { !$0.items.isEmpty }
        return sections.isEmpty ? [ResultSection(title: nil, items: [Items.note(filter == "Downloaded" && typed.isEmpty ? "No models downloaded" : "No results", symbol: "waveform")])] : sections
    }

    static func item(_ model: SpeechModel) -> Item {
        let store = SpeechModels.shared, state = store[model], isChosen = SpeechModel.chosen == model
        var actions: [LauncherAction] = [], note = ""
        switch state {
        case .there:
            note = isChosen ? "✓" : ""
            if !isChosen { actions.append(LauncherAction("Use this model", symbol: "checkmark") { store.use(model); return .refresh }) }
            actions.append(LauncherAction("Show in Finder", symbol: "folder", key: .command(kVK_Return)) { NSWorkspace.shared.activateFileViewerSelecting([model.url]); return .close })
        case .coming(let part):
            note = part.formatted(.percent.precision(.fractionLength(0)))
            actions.append(LauncherAction("Cancel download", symbol: "xmark") { store.cancel(model); return .refresh })
        case .checking: note = "Checking…"
        case .missing, .failed:
            if case .failed(let why) = state { note = why }
            if model.fits { actions.append(LauncherAction(note.isEmpty ? "Download" : "Try again", symbol: "arrow.down.circle") { store.fetch(model); return .refresh }) } else { note = "Needs more memory" }
        }
        actions += [
            LauncherAction("Open on Hugging Face", symbol: "safari", key: .command(kVK_ANSI_O)) { NSWorkspace.shared.open(model.page); return .close },
            LauncherAction("Copy link", symbol: "link", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(model.page.absoluteString); return .close },
        ]
        if state == .there {
            actions.append(LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) {
                .push(AskScreen(title: "Delete \(model.name)?", yes: "Delete", symbol: "trash") { store.delete(model) })
            })
        }
        return Item(id: "model:" + model.id, title: model.name, subtitle: (isChosen && state == .there ? store.isLoading ? "Loading · " : "In use · " : "") + "\(model.spoken) · \(model.bytes)", icon: .tile("waveform", state == .there ? .systemRed : .systemGray), accessory: note, actions: actions, learns: false, preview: .model(model))
    }
}

/// What a model is, beside the list.
struct ModelPreview: View {
    let model: SpeechModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x16) {
            VStack(alignment: .leading, spacing: Space.x4) {
                Text(model.name).type(.heading)
                Text(model.about).type(.detail).foregroundStyle(.primary.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.x16, verticalSpacing: Space.x8) {
                line("Made by", model.maker)
                if let right = model.accuracy { line("Accuracy", right.percent.formatted(.number.precision(.fractionLength(1))) + "% in " + SpeechModel.name(of: right.language)) }
                if let pace = model.pace { line("Speed", pace) }
                line("Size", model.bytes)
                line("Parameters", model.parameters)
                line(model.languages.count == 1 ? "Language" : "Languages", languages)
            }
            act
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// What ↩ does, to press.
    @ViewBuilder private var act: some View {
        let item = ModelsScreen.item(model), state = SpeechModels.shared[model]
        if case .coming(let part) = state { ProgressView(value: part).progressViewStyle(.linear).motion(.quick, value: part) }
        if case .checking = state { ProgressView().progressViewStyle(.linear) }
        if case .failed(let why) = state { Text(why).type(.note).foregroundStyle(Color.bad) }
        if !model.fits { Text("Needs more memory than this Mac has").type(.note).foregroundStyle(.primary.opacity(0.7)) }
        // Finder and Hugging Face are for the menu.
        if let action = item.primary, ["checkmark", "xmark", "arrow.down.circle"].contains(action.symbol) {
            Button(action.title) { Launcher.shared.model.run(action, on: nil) }.buttonStyle(.bordered).controlSize(.large)
        }
    }

    private var languages: String {
        let names = model.languages.map(SpeechModel.name(of:)), most = 16
        return names.prefix(most).joined(separator: ", ") + (names.count > most ? " and \(names.count - most) more" : "")
    }

    private func line(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(.primary.opacity(0.7)).gridColumnAlignment(.leading); Text(value).fixedSize(horizontal: false, vertical: true) }.type(.note)
    }
}
