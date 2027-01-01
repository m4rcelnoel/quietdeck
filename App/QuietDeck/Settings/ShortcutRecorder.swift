import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Records one key combination. Escape cancels.
struct ShortcutRecorder: View {
    @Binding var combo: KeyCombo?
    /// Says why a combination can't be used, or `nil` if it can.
    var rejection: (KeyCombo) -> LocalizedStringKey? = { _ in nil }

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var hint: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            recorder
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var recorder: some View {
        HStack(spacing: 6) {
            Button {
                isRecording ? stop() : start()
            } label: {
                if isRecording {
                    Text("Press keys…")
                } else if let combo {
                    Text(verbatim: combo.display)
                } else {
                    Text("Record")
                }
            }
            .frame(minWidth: 96)
            if combo != nil {
                Button {
                    combo = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove shortcut")
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        isRecording = true
        hint = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape {
                stop()
            } else if let recorded = KeyCombo(event: event) {
                // A refused combination keeps the recorder open for another try.
                if let reason = rejection(recorded) {
                    hint = reason
                } else {
                    combo = recorded
                    stop()
                }
            } else if !event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                hint = "Include Control or Option, so other apps keep their shortcuts."
            }
            return nil
        }
    }

    private func stop() {
        isRecording = false
        hint = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
