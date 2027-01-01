import QuietDeckCore
import SwiftUI

/// The Mac's equalizer, for headphones without their own.
struct MacEqualizerSection: View {
    let model: MacEqualizerModel

    var body: some View {
        DeckGroup {
            DeckRow {
                Text("Preset")
                Spacer()
                Menu(presetName) {
                    Button("Flat") { model.apply(Array(repeating: 0, count: model.gains.count)) }
                    ForEach(MacEqualizerModel.presets) { preset in
                        Button(String(localized: preset.name)) { model.apply(preset.gains) }
                    }
                }
                .fixedSize()
            }
        }
        HStack(spacing: 0) {
            ForEach(Array(MacEqualizerModel.bandNames.enumerated()), id: \.offset) { band, name in
                VerticalBand(
                    band: EqualizerBand(id: band, name: name),
                    value: model.gains[band],
                    range: MacEqualizerModel.range
                ) {
                    model.setGain($0, band: band)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 16)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        Text(status)
            .font(.callout)
            .foregroundStyle(model.hasFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    }

    private var presetName: String {
        if model.gains.allSatisfy({ $0 == 0 }) { return String(localized: "Flat") }
        return MacEqualizerModel.presets.first { $0.gains == model.gains }.map { String(localized: $0.name) }
            ?? String(localized: "Edited")
    }

    private var status: LocalizedStringKey {
        if model.hasFailed {
            return "The equalizer couldn't start. Allow QuietDeck to record system audio in System Settings."
        }
        if model.isRunning {
            return "This Mac's audio goes through the equalizer."
        }
        return "Works while the headphones are this Mac's sound output."
    }
}
