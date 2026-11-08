import SwiftUI

/// One save model for every settings page: all pages save automatically except
/// the AI configuration, which contains a key and prompts and needs an explicit
/// save. Pages state that rule with these sentences so the copy cannot drift.
enum SettingsSaveHint {
    static let automatic = "更改自动保存。"
    static let manual = "更改需手动保存。"
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var category = SettingsCategory.general
    let ai = AISettingsModel()
    var didSave: (() -> Void)?

    func close() {
        ai.close()
    }
}
