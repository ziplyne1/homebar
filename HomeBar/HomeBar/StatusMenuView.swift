import AppKit
import SwiftData
import SwiftUI
import HomeBarKit

struct StatusMenuView: View {
    var store: HomeBarStore
    @Query(sort: \WatchedEntity.sortOrder) private var watched: [WatchedEntity]
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.caption)
                Spacer()
            }

            if !store.configured {
                Text("No Home Assistant server configured.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if watched.isEmpty {
                Text("No entities added yet. Add some in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Divider()
                ForEach(watched) { entity in
                    EntityRowView(entity: entity, snapshot: store.entities[entity.entityID], store: store)
                }
            }

            Divider()
            HStack {
                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                .buttonStyle(.plain)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
        }
        .padding(12)
        .frame(width: 280)
    }

    private var statusColor: Color {
        switch store.connectionState {
        case .connected: return .green
        case .connecting: return .yellow
        case .disconnected: return .red
        }
    }

    private var statusText: String {
        switch store.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Disconnected"
        }
    }
}

#Preview {
    StatusMenuView(store: HomeBarStore())
        .modelContainer(for: WatchedEntity.self, inMemory: true)
}
