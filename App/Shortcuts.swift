import AppKit
import Carbon.HIToolbox
import SwiftUI

private let signature: OSType = 0x50474453
extension Notification.Name {
    static let paglaShortcut = Self("PaglaDisplayShortcut")
}

@MainActor
final class ShortcutService {
    private var handler: EventHandlerRef?
    private var registrations: [Action: EventHotKeyRef] = [:]

    func register(_ bindings: [String: KeyBinding]) -> [Action: String] {
        stop()
        guard !bindings.isEmpty else { return [:] }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == signature, let index = Int(exactly: id.id),
                  Action.allCases.indices.contains(index) else { return OSStatus(eventNotHandledErr) }
            let action = Action.allCases[index]
            Task { @MainActor in NotificationCenter.default.post(name: .paglaShortcut, object: action.rawValue) }
            return noErr
        }, 1, &type, nil, &handler)
        var errors: [Action: String] = [:]
        for (index, action) in Action.allCases.enumerated() {
            guard let binding = bindings[action.rawValue] else { continue }
            guard status == noErr else { errors[action] = "Handler unavailable (\(status))"; continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: signature, id: UInt32(index))
            let result = RegisterEventHotKey(binding.key, binding.modifiers, id, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &ref)
            if result == noErr, let ref { registrations[action] = ref }
            else { errors[action] = "Unavailable or in use (\(result))" }
        }
        return errors
    }

    func stop() {
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

struct KeyRecorder: NSViewRepresentable {
    let onKey: (KeyBinding?) -> Void
    func makeNSView(context: Context) -> InputView { InputView(onKey: onKey) }
    func updateNSView(_ view: InputView, context: Context) { view.onKey = onKey }

    final class InputView: NSView {
        var onKey: (KeyBinding?) -> Void
        init(onKey: @escaping (KeyBinding?) -> Void) { self.onKey = onKey; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == kVK_Escape { onKey(nil); return }
            var mods: UInt32 = 0
            for (flag, bit): (NSEvent.ModifierFlags, Int) in [(.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)] {
                if event.modifierFlags.contains(flag) { mods |= UInt32(bit) }
            }
            onKey(KeyBinding(key: UInt32(event.keyCode), modifiers: mods))
        }
    }
}
