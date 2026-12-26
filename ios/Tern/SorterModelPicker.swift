import SwiftUI

/// Which AI model sorts new mail, in Settings on both apps. The server lists the companies and
/// their models, so a new one shows here without an app update.
struct SorterModelPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let sorter = model.sorter, let chosen = sorter.model, let providers = sorter.providers {
            AIModelPicker(title: "Sort with", chosen: chosen, providers: providers) { id in
                Task { await model.setSorter(model: id) }
            }
        }
    }
}

/// The AI models there are, by company.
struct AIModelPicker: View {
    let title: String
    let chosen: String
    let providers: [AIProvider]
    let choose: (String) -> Void

    var body: some View {
        #if os(iOS)
        ChoiceRow(title: title, value: providers.flatMap(\.models).first { $0.id == chosen }?.name ?? "") { picker }
        #else
        picker
        #endif
    }

    private var picker: some View {
        Picker(title, selection: Binding(get: { chosen }, set: choose)) {
            ForEach(providers) { provider in
                Section(provider.name) {
                    ForEach(provider.models) { Text($0.name).tag($0.id) }
                }
            }
        }
    }
}

extension SorterStatus {
    /// Who sorts the mail that Gmail's tabs don't settle, for the text beside the sorting settings.
    var modelNote: String {
        let provider = providers?.first { $0.models.contains { $0.id == model } }
        let name = provider?.name ?? "Claude"
        switch claude {
        case "demo": return "In the demo, simple word rules stand in for the AI."
        case "connected": return "Gmail's tabs settle what they can. The text of other new emails goes to \(name) to sort, with the subjects of that sender's emails whose category you changed."
        default: return "For now only Gmail's tabs are used. To sort with \(name), add its API key to the server as \(provider?.secret ?? "ANTHROPIC_API_KEY")."
        }
    }
}
