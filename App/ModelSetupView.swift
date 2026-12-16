import ActionModels
import SwiftUI

extension ModelChoice {
    var providerTitle: String { providers.map(\.title).joined(separator: " + ") }

    fileprivate var detail: String {
        switch self {
        case .astraHigh: "Default · High reasoning can take longer and cost more per step."
        case .deepSeekFlash: "Fast tiers only. Retries once for an empty reply."
        case .terraPriority: "OpenAI priority tier, then standard if needed."
        case .deepSeekThenTerra: "If Flash fails before its first action, GPT-6.1 Terra takes over."
        case .inkling: "Cerebras · Standard reasoning."
        case .terra: "GMI Cloud · Direct connection."
        case .flashLite: "GMI Cloud · Uses normalized screen coordinates."
        case .inklingThenTerra: "If Inkling fails before its first action, Terra takes over on GMI Cloud."
        }
    }
}

/// Changing the checkmark is a draft until the user chooses Save.
struct ModelSetupView: View {
    @EnvironmentObject private var session: SessionController
    @Environment(\.dismiss) private var dismiss
    @State var selection: ModelChoice?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    keyRow("OpenRouter", stored: session.keys["openrouter"] == true)
                    LabeledContent("Speech", value: session.keys["soniox"] == true ? "Soniox" : "Apple Speech")
                } footer: {
                    Text("Use tools/push_keys.sh from your Mac to add keys to the iPhone Keychain. Key presence doesn’t guarantee model access.")
                }

                Section {
                    choices(openRouter: true)
                } header: {
                    Text("OpenRouter")
                } footer: {
                    Text("Only options marked “fallback” can switch models. Your instructions, screenshots and screen text go to the selected provider.")
                }

                Section {
                    choices(openRouter: false)
                } header: {
                    Text("Direct providers")
                } footer: {
                    Text("Each direct provider needs its own key. You can change models between sessions.")
                }
            }
            .navigationTitle("Model setup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let selection { session.select(selection) }
                        dismiss()
                    }
                    .disabled(selection == nil || session.lifecycle.state != .idle)
                }
            }
            .onAppear { session.refreshSetup() }
        }
    }

    private func keyRow(_ title: String, stored: Bool) -> some View {
        LabeledContent(title) {
            Label(stored ? "Key saved" : "Key needed", systemImage: stored ? "checkmark.circle" : "key")
                .foregroundStyle(stored ? Color.green : .orange)
        }
    }

    private func choices(openRouter: Bool) -> some View {
        ForEach(ModelChoice.allCases.filter { $0.providers.contains(.openrouter) == openRouter }, id: \.self) { choice in
            let selected = selection == choice
            Button {
                selection = choice
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(choice.title).font(.headline)
                        Text(choice.detail).font(.subheadline).foregroundStyle(.secondary)
                        if !openRouter {
                            ForEach(choice.providers, id: \.self) { provider in
                                if session.keys[provider.rawValue] != true {
                                    Text("Needs a \(provider.title) key").font(.footnote).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("model-\(choice.rawValue)")
        }
    }
}
