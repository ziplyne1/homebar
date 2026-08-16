// One row in the menu bar dropdown for a single watched entity: name, live
// state/percentage, and inline controls (on/off toggle, brightness/position
// slider) for domains that support them. Toggling or dragging sends a
// service call through HomeBarStore; the resulting state change comes back
// over the websocket like any other update, so this view doesn't optimistically
// mutate state - only the slider thumb tracks the drag locally while dragging.
import SwiftUI
import HomeBarKit

struct EntityRowView: View {
    let entity: WatchedEntity
    let snapshot: EntitySnapshot?
    let store: HomeBarStore

    @State private var sliderValue: Double = 0
    @State private var isDragging = false

    private var domain: String {
        String(entity.entityID.split(separator: ".", maxSplits: 1).first ?? "")
    }

    private var state: String { snapshot?.state ?? "…" }
    private var isOn: Bool { state == "on" }
    private var isAvailable: Bool { state != "unavailable" && state != "unknown" && snapshot != nil }

    private var percentage: Int? {
        guard let attrs = snapshot?.attributes else { return nil }
        switch domain {
        case "light":
            guard case .double(let brightness)? = attrs["brightness"] else { return nil }
            return Int((brightness / 255 * 100).rounded())
        case "fan":
            guard case .double(let pct)? = attrs["percentage"] else { return nil }
            return Int(pct.rounded())
        case "cover":
            guard case .double(let pos)? = attrs["current_position"] else { return nil }
            return Int(pos.rounded())
        default:
            return nil
        }
    }

    private var supportsToggle: Bool {
        ["light", "switch", "fan", "input_boolean"].contains(domain)
    }

    private var supportsSlider: Bool {
        domain != "cover" ? (percentage != nil && isOn) : percentage != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(entity.displayName)
                    .lineLimit(1)
                Spacer()
                Text(percentage.map { "\($0)%" } ?? state)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if supportsToggle {
                    Toggle("", isOn: Binding(get: { isOn }, set: { toggle($0) }))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .disabled(!isAvailable)
                }
            }
            .font(.system(size: 12))

            if supportsSlider {
                Slider(
                    value: Binding(
                        get: { sliderValue },
                        set: { sliderValue = $0; isDragging = true }
                    ),
                    in: 0...100,
                    step: 1,
                    onEditingChanged: { editing in
                        if !editing { commitSlider() }
                    }
                )
                .controlSize(.mini)
                .disabled(!isAvailable)
            }
        }
        .onAppear { syncSlider() }
        .onChange(of: snapshot) { _, _ in
            if !isDragging { syncSlider() }
        }
    }

    private func syncSlider() {
        sliderValue = Double(percentage ?? 0)
    }

    private func toggle(_ on: Bool) {
        store.call(domain: domain, service: on ? "turn_on" : "turn_off", entityID: entity.entityID)
    }

    private func commitSlider() {
        isDragging = false
        let value = Double(Int(sliderValue))
        switch domain {
        case "light":
            store.call(domain: "light", service: "turn_on", entityID: entity.entityID, data: ["brightness_pct": .double(value)])
        case "fan":
            store.call(domain: "fan", service: "set_percentage", entityID: entity.entityID, data: ["percentage": .double(value)])
        case "cover":
            store.call(domain: "cover", service: "set_cover_position", entityID: entity.entityID, data: ["position": .double(value)])
        default:
            break
        }
    }
}
