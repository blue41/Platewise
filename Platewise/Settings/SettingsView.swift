import SwiftUI

struct SettingsView: View {
    @AppStorage("modelID") private var modelID = ClaudeModel.default.id
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0
    @AppStorage("proteinGoal") private var proteinGoal = 110.0
    @State private var hasKey = APIKeyStore.hasKey
    @State private var keyDraft = ""
    @State private var saveFailed = false

    var body: some View {
        Form {
            Section {
                if hasKey {
                    Label("API key saved on this iPhone", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Button("Remove Key", role: .destructive) {
                        APIKeyStore.delete()
                        hasKey = false
                    }
                } else {
                    SecureField("Paste your API key", text: $keyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("apiKeyField")
                    Button("Save Key") {
                        saveFailed = !APIKeyStore.save(keyDraft)
                        hasKey = APIKeyStore.hasKey
                        if hasKey { keyDraft = "" }
                    }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if saveFailed {
                        Text("Could not save the key to the Keychain.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Claude API Key")
            } footer: {
                Text("Create a key in the Claude Console at platform.claude.com. It is kept in this iPhone's Keychain and sent only to api.anthropic.com. Each photo you analyse is billed to this key.")
            }

            Section {
                Picker("Model", selection: $modelID) {
                    ForEach(ClaudeModel.all) { model in
                        Text(model.name).tag(model.id)
                    }
                }
            } header: {
                Text("Analysis")
            } footer: {
                Text(ClaudeModel.named(modelID).blurb + ".")
            }

            Section("Daily Goals") {
                Stepper(value: $calorieGoal, in: 800...6000, step: 50) {
                    LabeledContent("Calories", value: "\(calorieGoal.wholeText) kcal")
                }
                Stepper(value: $proteinGoal, in: 20...400, step: 5) {
                    LabeledContent("Protein", value: "\(proteinGoal.wholeText) g")
                }
            }

            Section {
                Label("Photos you analyse, any LiDAR measurements and any note you add are sent to Anthropic's API. Your meal log stays on this iPhone.", systemImage: "lock.shield")
                Label("Nutrition figures are estimates made from a photo. They are not medical advice.", systemImage: "info.circle")
            } header: {
                Text("About")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .navigationTitle("Settings")
        .onAppear { hasKey = APIKeyStore.hasKey }
    }
}
