import SwiftData
import SwiftUI

/// The confirm screen for a drink logged by photo. Nothing on it is typed:
/// the size and the type are changed by tapping, and Log saves it.
struct DrinkPhotoView: View {
    /// The day on screen when the photo was taken; the drink is logged to it.
    let day: Date
    /// Called with what was saved, after the sheet has been told to close.
    var onLogged: (Meal) -> Void = { _ in }
    /// Called when the person wants another photo; the sheet closes first.
    var onRetake: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage(VolumeUnit.settingKey) private var unitSetting = "auto"
    @State private var model: DrinkPhotoModel
    @State private var attempt = 0
    @State private var showAdvanced = false
    @State private var showSettings = false
    @State private var hasKey = APIKeyStore.hasKey

    init(draft: DrinkPhotoDraft, day: Date, onLogged: @escaping (Meal) -> Void = { _ in }, onRetake: @escaping () -> Void = {}) {
        self.day = day
        self.onLogged = onLogged
        self.onRetake = onRetake
        _model = State(initialValue: DrinkPhotoModel(draft: draft))
    }

    private var unit: VolumeUnit { VolumeUnit.current(setting: unitSetting) }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Drink")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Retake", action: retake)
                            .disabled(model.phase == .reading)
                            .accessibilityHint("Closes this and opens the camera again")
                    }
                }
        }
        .task(id: attempt) { await model.read() }
        .sheet(isPresented: $showAdvanced) {
            // The full sheet, for setting exact figures by hand.
            DrinkLogView(day: day, starting: model.drink?.item, isSample: model.isSample) { meal in
                dismiss()
                onLogged(meal)
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { hasKey = APIKeyStore.hasKey }) {
            // Adding a key from here keeps the photo and the result where they are.
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } }
                    }
            }
        }
        .alert("Couldn't Save", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.saveError ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .reading:
            VStack(spacing: 18) {
                thumbnail(width: 150, height: 200)
                ProgressView()
                Text("Reading your drink…").font(.headline)
                Text(model.draft.geometry == nil ? "Working out what it is and how much there is from the photo." : "Working out what it is and how much there is, with LiDAR measurements.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .ready:
            if let drink = model.drink {
                confirm(drink)
            }
        case let .noDrink(seen):
            ContentUnavailableView {
                Label("I couldn't see a drink in this photo.", systemImage: "cup.and.saucer")
            } description: {
                if !seen.isEmpty { Text(seen) }
                Text("Nothing was logged.")
            } actions: {
                Button("Retake", action: retake)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Log a Drink") { showAdvanced = true }
                    .frame(minHeight: 44)
                    .accessibilityHint("Opens a form to enter a drink by hand")
                claudeButton
            }
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't Read This Photo", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                Text("Nothing was logged. You can still add water without a photo.")
            } actions: {
                Button("Try Again") { attempt += 1 }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                ForEach(unit.quickAdds, id: \.self) { amount in
                    Button("Add \(amount.wholeText) \(unit.symbol) of Water") { addWater(ml: unit.ml(from: amount)) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .tint(MacroColor.water)
                }
                claudeButton
            }
        }
    }

    // MARK: Confirm

    private func confirm(_ drink: DrinkDraft) -> some View {
        List {
            Section {
                HStack(spacing: 14) {
                    thumbnail(width: 72, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(drink.headline)
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("drinkHeadline")
                        Text("\(drink.kind.label) · \(drink.reading.container.noun.capitalized)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { resultTags }
                            VStack(alignment: .leading, spacing: 6) { resultTags }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if let fallback = model.fallback {
                Section {
                    Label(fallback.message, systemImage: "questionmark.circle")
                        .font(.subheadline)
                        .accessibilityIdentifier("fallbackMessage")
                    claudeButton
                } footer: {
                    Text(canTryClaude ? "This sends the photo to Anthropic. Nothing is sent unless you tap." : "Your photo and this result stay here while you add a key.")
                }
            }

            Section {
                Text(drink.sizeText(unit: unit))
                    .font(.title3.weight(.semibold))
                    .contentTransition(.numericText())
                    .accessibilityLabel("Size: \(drink.sizeText(unit: unit))")
                    .accessibilityIdentifier("drinkSizeText")
                    .listRowSeparator(.hidden)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { stepButtons(drink) }
                    VStack(spacing: 8) { stepButtons(drink) }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .listRowSeparator(.hidden)
                ChipRow {
                    ForEach(drink.sizes(unit: unit), id: \.self) { size in
                        Button(unit.text(ml: size)) { change { $0.setVolume(ml: size) } }
                            .buttonStyle(ChipStyle(isSelected: drink.isSelected(sizeMl: size)))
                            .accessibilityAddTraits(drink.isSelected(sizeMl: size) ? .isSelected : [])
                            .accessibilityHint("Sets the size")
                    }
                }
                .accessibilityIdentifier("drinkSizeChips")
            } header: {
                Text("How much")
            }

            Section {
                ChipRow {
                    ForEach(drink.chipKinds) { kind in
                        Button(kind.label) { change { $0.setKind(kind) } }
                            .buttonStyle(ChipStyle(isSelected: drink.kind == kind))
                            .accessibilityAddTraits(drink.kind == kind ? .isSelected : [])
                            .accessibilityHint("Changes the drink type")
                    }
                    otherTypes(drink)
                }
                .accessibilityIdentifier("drinkTypeChips")
            } header: {
                Text("Drink type")
            } footer: {
                Text("Changing the type fills in typical figures for that kind of drink.")
            }

            Section {
                let totals = drink.totals
                if totals.caffeineMg >= 0.5 {
                    LabeledContent("Caffeine", value: "\(totals.caffeineMg.wholeText) mg")
                }
                if totals.sugarG >= 0.05 {
                    LabeledContent("Sugar", value: "\(totals.sugarG.shortText) g")
                }
                if totals.alcoholG > 0 {
                    LabeledContent("Alcohol", value: totals.alcoholText)
                }
                LabeledContent("Counts toward water", value: unit.text(ml: totals.hydrationMl))
            } header: {
                Text("In this drink")
            }

            Section {
                Button("Advanced") { showAdvanced = true }
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityHint("Opens a form to set the exact amount and nutrition by hand")
                    .accessibilityIdentifier("drinkAdvancedButton")
            } footer: {
                if !drink.reading.note.isEmpty { Text(drink.reading.note) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: log) {
                Text("Log").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
            .accessibilityLabel("Log \(unit.text(ml: drink.volumeMl)) of \(DrinkWords.midSentence(drink.name))")
            .accessibilityIdentifier("drinkLogButton")
        }
    }

    @ViewBuilder private var resultTags: some View {
        if let engine = model.resultEngine { EngineBadge(engine: engine) }
        if model.isSample { Tag(text: "Sample data", tint: .purple) }
    }

    private var canTryClaude: Bool { hasKey }

    /// "Try with Claude": shown only when the on-device engine fell short, and
    /// the only thing that sends this photo to Claude.
    @ViewBuilder private var claudeButton: some View {
        if model.fallback != nil {
            if let failure = model.claudeFailure {
                Label("Claude couldn't do it either. \(failure)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button(ClaudeFallback.buttonTitle(hasKey: canTryClaude)) {
                if canTryClaude {
                    Task { await model.tryWithClaude() }
                } else {
                    showSettings = true
                }
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
            .accessibilityHint(canTryClaude ? "Sends this photo to Claude for a second opinion" : "Opens Settings to add a key. Your photo and this result are kept")
            .accessibilityIdentifier("tryWithClaudeButton")
        }
    }

    @ViewBuilder private func stepButtons(_ drink: DrinkDraft) -> some View {
        Button { change { $0.step(up: false, unit: unit) } } label: {
            Label("Smaller", systemImage: "minus").frame(maxWidth: .infinity)
        }
        .disabled(!drink.canGoSmaller)
        .accessibilityIdentifier("drinkSmallerButton")
        Button { change { $0.step(up: true, unit: unit) } } label: {
            Label("Bigger", systemImage: "plus").frame(maxWidth: .infinity)
        }
        .disabled(!drink.canGoBigger)
        .accessibilityIdentifier("drinkBiggerButton")
    }

    /// The types that have no chip of their own. Shows the picked one when it is among them.
    private func otherTypes(_ drink: DrinkDraft) -> some View {
        let picked = drink.otherKinds.contains(drink.kind)
        return Menu {
            ForEach(drink.otherKinds) { kind in
                Button { change { $0.setKind(kind) } } label: {
                    if drink.kind == kind { Label(kind.label, systemImage: "checkmark") } else { Text(kind.label) }
                }
            }
        } label: {
            Label(picked ? drink.kind.label : "Other", systemImage: "chevron.down")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(ChipStyle(isSelected: picked))
        .accessibilityLabel(picked ? "Other drink type: \(drink.kind.label)" : "Other drink types")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func thumbnail(width: CGFloat, height: CGFloat) -> some View {
        Image(uiImage: model.draft.image)
            .resizable()
            .scaledToFill()
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("Your photo")
    }

    // MARK: Actions

    private func change(_ edit: (inout DrinkDraft) -> Void) {
        guard var drink = model.drink else { return }
        edit(&drink)
        withAnimation(.snappy) { model.drink = drink }
    }

    private func log() {
        guard let meal = model.log(on: day, in: context) else { return }
        dismiss()
        onLogged(meal)
    }

    private func addWater(ml: Double) {
        let failures = SaveFailures()
        guard let meal = DrinkLog.logWater(ml: ml, on: day, in: context, failures: failures) else {
            model.saveError = failures.message
            return
        }
        dismiss()
        onLogged(meal)
    }

    private func retake() {
        dismiss()
        onRetake()
    }
}

/// A row of chips. When they all fit it is a plain row. When they don't, it
/// scrolls sideways and its trailing edge fades out, so a chip at the edge
/// reads as "there is more this way" and not as a clipped label. Extra space
/// after the last chip lets it scroll clear of the fade.
struct ChipRow<Content: View>: View {
    @ViewBuilder var content: Content

    private static var fadeWidth: CGFloat { 44 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { content }
                    .padding(.trailing, Self.fadeWidth)
            }
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: Self.fadeWidth)
                }
            }
        }
    }
}

/// A pill that is filled when it is the current choice. At least 44 pt tall.
struct ChipStyle: ButtonStyle {
    var isSelected = false
    var tint = MacroColor.waterStrong

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(isSelected ? tint : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}
