import AppKit
import Carbon.HIToolbox
import Private

/// Global keyboard shortcuts. A shortcut that macOS also uses for one of its
/// own actions (⌘Tab, ⌃←, …) has the system action switched off for as long as
/// MacUtils holds it, and switched back on when it lets go.
final class Hotkeys {
    static let shared = Hotkeys()

    private struct Registration {
        let number: UInt32
        let shortcut: Shortcut
        let press: () -> Void
        let release: (() -> Void)?
        /// Takes the shortcut from macOS if macOS uses it too.
        let overridesSystem: Bool
        var reference: EventHotKeyRef?
    }

    private var registrations: [String: Registration] = [:]
    private var names: [UInt32: String] = [:]
    private var nextNumber: UInt32 = 1
    private var handlerInstalled = false
    private let signature: OSType = 0x4D55_544C  // 'MUTL'

    /// While the settings window records a new shortcut, nothing is held, so
    /// the keys reach the recorder.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            for name in registrations.keys { isPaused ? unregister(name) : register(name) }
            SystemShortcuts.hold(isPaused ? [] : held)
        }
    }

    /// Binds `name` to `shortcut`, replacing whatever it was bound to. A nil
    /// shortcut unbinds it.
    ///
    /// - Parameter overridesSystem: false for a key held only for a moment
    ///   (⎋ while a panel is open), which macOS has no use for. Checking the
    ///   system's shortcuts takes the window server a while.
    func set(
        _ name: String, _ shortcut: Shortcut?, overridesSystem: Bool = true,
        press: @escaping () -> Void, release: (() -> Void)? = nil
    ) {
        guard registrations[name]?.shortcut != shortcut else { return }
        remove(name)
        guard let shortcut else { return }
        installHandler()
        registrations[name] = Registration(
            number: nextNumber, shortcut: shortcut, press: press, release: release,
            overridesSystem: overridesSystem, reference: nil)
        names[nextNumber] = name
        nextNumber += 1
        if !isPaused {
            register(name)
            if overridesSystem { SystemShortcuts.hold(held) }
        }
    }

    func remove(_ name: String) {
        unregister(name)
        guard let removed = registrations.removeValue(forKey: name) else { return }
        names[removed.number] = nil
        if !isPaused, removed.overridesSystem { SystemShortcuts.hold(held) }
    }

    /// The shortcuts to take from macOS.
    private var held: [Shortcut] { registrations.values.filter(\.overridesSystem).map(\.shortcut) }

    private func register(_ name: String) {
        guard var registration = registrations[name], registration.reference == nil else { return }
        RegisterEventHotKey(
            UInt32(registration.shortcut.keyCode), registration.shortcut.carbonModifiers,
            EventHotKeyID(signature: signature, id: registration.number),
            GetEventDispatcherTarget(), 0, &registration.reference)
        registrations[name] = registration
    }

    private func unregister(_ name: String) {
        guard var registration = registrations[name], let reference = registration.reference else { return }
        UnregisterEventHotKey(reference)
        registration.reference = nil
        registrations[name] = registration
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                return Hotkeys.shared.dispatch(id, pressed: pressed) ? noErr : OSStatus(eventNotHandledErr)
            }, types.count, &types, nil, nil)
    }

    private func dispatch(_ id: EventHotKeyID, pressed: Bool) -> Bool {
        guard id.signature == signature, let name = names[id.id], let registration = registrations[name]
        else { return false }
        if pressed { registration.press() } else { registration.release?() }
        return true
    }
}

/// The macOS shortcut table. MacUtils switches off only entries it found
/// switched on, and remembers them so a crash cannot leave them off.
enum SystemShortcuts {
    private static let key = "systemShortcutsHeld"
    private static var held: Set<Int32> = []

    /// Hands back anything a previous run was still holding when it died.
    static func recover() {
        for id in Pref.store.array(forKey: key) as? [Int] ?? [] {
            _ = CGSSetSymbolicHotKeyEnabled(Int32(id), true)
        }
        Pref.store.removeObject(forKey: key)
    }

    /// Keys that always carry the "function" flag, pressed with fn or not.
    private static let functionFlagged: Set<UInt16> = Set(
        [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
         kVK_ForwardDelete, kVK_Help].map { UInt16($0) } + Shortcut.functionKeys.map { UInt16($0) })
    private static let functionFlag: UInt32 = 0x80_0000
    /// Entries from here up are the newer window-tiling shortcuts. For an
    /// arrow key the table cannot tell fn⌃← (tile left) from ⌃← (previous
    /// Space), so those are left alone.
    private static let firstTilingEntry: Int32 = 190

    /// Makes the set of switched-off system shortcuts exactly those matching
    /// `shortcuts`.
    static func hold(_ shortcuts: [Shortcut]) {
        let wanted = Set(shortcuts)
        var matching: Set<Int32> = []
        for id in Int32(0)..<512 {
            var character: UInt32 = 0, keyCode: UInt32 = 0, flags: UInt32 = 0
            guard CGSGetSymbolicHotKeyValue(id, &character, &keyCode, &flags) == .success, keyCode < 0xFFFF
            else { continue }
            let key = UInt16(keyCode)
            let inherent = functionFlagged.contains(key)
            // An entry that needs fn held is a different combination.
            guard (flags & functionFlag != 0) == inherent, !inherent || id < firstTilingEntry else { continue }
            if wanted.contains(Shortcut(key: key, NSEvent.ModifierFlags(rawValue: UInt(flags)))) { matching.insert(id) }
        }
        let stale = held.subtracting(matching)
        let fresh = matching.subtracting(held).filter { CGSIsSymbolicHotKeyEnabled($0) }
        guard !stale.isEmpty || !fresh.isEmpty else { return }
        for id in stale { _ = CGSSetSymbolicHotKeyEnabled(id, true) }
        held.subtract(stale)
        // Written before the change, so a crash in between still gets undone.
        Pref.store.set((held.union(fresh)).map { Int($0) }, forKey: key)
        for id in fresh { _ = CGSSetSymbolicHotKeyEnabled(id, false) }
        held.formUnion(fresh)
    }

    static func releaseAll() { hold([]) }
}
