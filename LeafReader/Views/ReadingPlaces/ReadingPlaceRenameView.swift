import Combine
import SwiftUI

struct ReadingPlaceRenameView: View {
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @Environment(\.readingPlacesPrivacy) private var privacy
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @State private var name: String
    @State private var failed = false
    let areaID: String
    private var language: OfflineMapLanguage { .preferred }

    init(areaID: String, personalName: String?) {
        self.areaID = areaID
        _name = State(initialValue: personalName ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(language.text("Personal name", "自定义名称", "自訂名稱"), text: $name)
                        .focused($editing)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("readingPlacePersonalName")
                } footer: {
                    Text(verbatim: language.text("Leave this blank to use the map’s place name.", "留空即可使用地图上的地点名称。", "留空即可使用地圖上的地點名稱。"))
                }
                Button(action: save) {
                    Text(verbatim: language.text("Save", "保存", "儲存"))
                }.accessibilityIdentifier("saveReadingPlaceName")
            }
            .leafFormStyle()
            .navigationTitle(language.text("Rename place", "重命名地点", "重新命名地點"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .readingPlacesPrivacyShield()
            .onReceive(privacy?.$state.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { state in
                if state.visibility != .visible { editing = false }
            }
            .alert("Could not rename this place", isPresented: $failed) { Button("OK", role: .cancel) {} }
        }
    }

    private func save() {
        guard journal.area(areaID) != nil, journal.setPersonalName(name, area: areaID) else {
            failed = true
            return
        }
        dismiss()
    }
}
