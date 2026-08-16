import SwiftData
import SwiftUI
import HomeBarKit

struct SettingsView: View {
    var store: HomeBarStore

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \WatchedEntity.sortOrder) private var watched: [WatchedEntity]

    @State private var baseURL = ""
    @State private var token = ""
    @State private var newEntityID = ""
    @State private var loginItemEnabled = LoginItem.isEnabled

    var body: some View {
        TabView {
            Form {
                TextField("Base URL", text: $baseURL, prompt: Text("http://homeassistant.local:8123"))
                SecureField("Long-lived access token", text: $token)
                Button("Save & Reconnect") {
                    store.saveConfig(baseURL: baseURL, token: token)
                }
                Divider()
                Toggle("Start HomeBar at login", isOn: $loginItemEnabled)
                    .onChange(of: loginItemEnabled) { _, newValue in LoginItem.setEnabled(newValue) }
            }
            .padding()
            .tabItem { Text("Connection") }

            VStack(spacing: 0) {
                List {
                    ForEach(watched) { entity in
                        Text(entity.entityID)
                    }
                    .onDelete(perform: deleteEntities)
                }
                HStack {
                    TextField("light.kitchen", text: $newEntityID)
                        .onSubmit(addEntity)
                    Button("Add", action: addEntity)
                }
                .padding()
            }
            .tabItem { Text("Entities") }
        }
        .frame(width: 420, height: 340)
        .onAppear {
            baseURL = store.config?.baseURL ?? ""
            token = store.config?.token ?? ""
        }
    }

    private func addEntity() {
        let id = newEntityID.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return }
        modelContext.insert(WatchedEntity(entityID: id, sortOrder: watched.count))
        try? modelContext.save()
        newEntityID = ""
        store.entitiesChanged()
    }

    private func deleteEntities(at offsets: IndexSet) {
        for index in offsets { modelContext.delete(watched[index]) }
        try? modelContext.save()
        store.entitiesChanged()
    }
}
