import AtlasCore
import SwiftUI

/// Chooses what the selected project does with something it inherits. Claude only.
struct ProjectChoicePicker: View {
    let model: AppModel
    let content: SkillRow.Content

    var body: some View {
        if let choice = model.choice(for: content), let name = model.loadedProjectName {
            Picker("Claude in \(name)", selection: Binding(get: { choice.own }, set: { new in
                Task { await model.setHere(content, to: new) }
            })) {
                Text((choice.fallbackIsShared ? "Project's shared settings" : "Same as everywhere") + (choice.fallback ? " (on)" : " (off)"))
                    .tag(Bool?.none)
                Text("On here").tag(Bool?.some(true))
                Text("Off here").tag(Bool?.some(false))
            }
            .disabled(model.isBusy(content))
        }
    }
}
