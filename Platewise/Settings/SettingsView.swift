import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(HealthSync.enabledKey) private var healthEnabled = false
    @AppStorage(HealthSync.addActiveKey) private var addActiveToGoal = true
    @AppStorage("modelID") private var modelID = ClaudeModel.default.id
    @AppStorage("calorieGoal") private var calorieGoal = 2000.0
    @AppStorage("proteinGoal") private var proteinGoal = 110.0
    @AppStorage(WaterSettings.goalKey) private var waterGoalMl = WaterGoal.defaultMl
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"
    @AppStorage(EngineChoice.settingKey) private var useOnDevice = false
    @State private var onDevice = EngineSettings.availability
    @Environment(\.scenePhase) private var scenePhase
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

            photoAnalysisSection

            healthSection

            Section("Daily Goals") {
                Stepper(value: $calorieGoal, in: 800...6000, step: 50) {
                    LabeledContent("Calories", value: "\(calorieGoal.wholeText) kcal")
                }
                Stepper(value: $proteinGoal, in: 20...400, step: 5) {
                    LabeledContent("Protein", value: "\(proteinGoal.wholeText) g")
                }
                let unit = VolumeUnit.current(setting: unitSetting)
                Stepper {
                    LabeledContent("Water", value: unit.text(ml: waterGoalMl))
                } onIncrement: {
                    waterGoalMl = unit.steppedGoal(fromMl: waterGoalMl, up: true)
                } onDecrement: {
                    waterGoalMl = unit.steppedGoal(fromMl: waterGoalMl, up: false)
                }
                .accessibilityIdentifier("waterGoalStepper")
                Picker("Drink Volumes", selection: $unitSetting) {
                    Text("Automatic").tag("auto")
                    Text("Millilitres").tag(VolumeUnit.milliliters.rawValue)
                    Text("Fluid ounces").tag(VolumeUnit.fluidOunces.rawValue)
                }
            }

            Section {
                Label(
                    EngineSettings.wantsOnDevice() && onDevice.showsToggle
                        ? "With on-device analysis on, photos are analysed on this iPhone and are not sent anywhere. A photo, with any LiDAR measurements and note, goes to Anthropic's API only if you tap Try with Claude. Your meal log and anything read from Apple Health stay on this iPhone, apart from the meals you save to Health."
                        : "Photos you analyse, any LiDAR measurements and any note you add are sent to Anthropic's API. Your meal log and anything read from Apple Health stay on this iPhone, apart from the meals you save to Health.",
                    systemImage: "lock.shield"
                )
                Label("Menu Lens reads a menu's text on this iPhone and sends that text, not the picture, to Anthropic to find the dishes. Dish names are then looked up on Wikipedia for photos.", systemImage: "menucard")
                Label("Nutrition figures are estimates made from a photo. They are not medical advice.", systemImage: "info.circle")
            } header: {
                Text("About")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .navigationTitle("Settings")
        .onAppear {
            hasKey = APIKeyStore.hasKey
            onDevice = EngineSettings.availability
        }
        // Apple Intelligence may have been switched on, or the model finished downloading, while away.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { onDevice = EngineSettings.availability }
        }
    }

    /// The on-device option. Not shown below iOS 27, where the system model
    /// cannot read images; shown but switched off, with the reason, when this
    /// iPhone cannot run it right now.
    @ViewBuilder
    private var photoAnalysisSection: some View {
        if onDevice.showsToggle {
            Section {
                // Read through EngineSettings, so a launch argument is ignored in Release; `useOnDevice` keeps the view updating.
                Toggle(isOn: Binding(get: { _ = useOnDevice; return EngineSettings.wantsOnDevice() }, set: { useOnDevice = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use on-device analysis")
                        Text("Private, free, works offline")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                // It cannot be turned on while unavailable, but one left on can always be turned off.
                .disabled(!onDevice.canRun && !EngineSettings.wantsOnDevice())
                .accessibilityValue(EngineSettings.wantsOnDevice() ? "On" : onDevice.canRun ? "Off" : "Unavailable")
                .accessibilityHint(onDevice.reason ?? "Analyses photos on this iPhone with Apple Intelligence, without sending them to Claude")
                .accessibilityIdentifier("onDeviceToggle")
            } header: {
                Text("Photo analysis")
            } footer: {
                if let reason = onDevice.reason {
                    Text(reason).accessibilityIdentifier("onDeviceReason")
                } else {
                    Text("Uses Apple Intelligence on this iPhone. Results can be less accurate than Claude's; when it isn't sure, you can send that photo to Claude with one tap. Claude is used when this is off.")
                }
            }
        }
    }

    @ViewBuilder
    private var healthSection: some View {
        let health = HealthSync.shared
        Section {
            if health.isAvailable {
                Toggle("Use Apple Health", isOn: Binding(
                    get: { healthEnabled },
                    set: { turnOn in
                        guard turnOn else {
                            healthEnabled = false
                            return
                        }
                        Task {
                            // The switch only stays on once Health has said yes.
                            if await health.requestAccess() {
                                healthEnabled = true
                                syncAllMeals()
                            }
                        }
                    }
                ))
                .accessibilityIdentifier("healthToggle")
                if healthEnabled {
                    Toggle("Add Active Calories to Goal", isOn: $addActiveToGoal)
                    Button("Sync All Meals Now", action: syncAllMeals)
                        .disabled(health.pending > 0 || !health.hasWriteAccess)
                    if !health.hasWriteAccess {
                        Label("Meals aren't being saved to Health: no nutrition category is turned on for Platewise in the Health app.", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if health.pending > 0 {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Saving to Apple Health…")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else if let error = health.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else if healthEnabled, let date = health.lastSuccess {
                    Text("Apple Health up to date as of \(date.formatted(date: .omitted, time: .shortened)).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Apple Health isn't available on this device.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Apple Health")
        } footer: {
            Text("Each logged meal and drink is written to Health with its calories, macros, vitamins, minerals, caffeine and water, and follows later edits and deletions. Health gets a drink's fluid; the share that counts toward your water goal and its alcohol stay in Platewise. Sample entries are never written. Platewise reads your activity, steps, workouts, sleep, weight and blood glucose to show them next to your meals; they stay on this iPhone. Turning this off leaves what is already in Health untouched.")
        }
    }

    private func syncAllMeals() {
        do {
            HealthSync.shared.syncAll(try context.fetch(FetchDescriptor<Meal>()))
        } catch {
            HealthSync.shared.report(error)
        }
    }
}
