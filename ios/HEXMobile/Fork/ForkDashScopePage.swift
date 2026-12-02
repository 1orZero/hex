import SwiftUI

/// Qwen's settings: the form that saves the API key and the host, then the page that
/// configures recognition, the hotwords and the connection.
struct ForkDashScopePage: View {
    @State private var hasKey = false
    @State private var isEnabled = false
    @State private var model = ForkDashScopeModel.stream
    @State private var language = ForkDashScopeLanguage.auto
    @State private var disfluencyRemoval = false
    @State private var superWords = ""
    @State private var vocabularyID = ""
    @State private var wordCount = 0
    @State private var host = ForkDashScopeSettings.defaultHost
    @State private var fallback: ForkDashScopeSettings.Fallback?
    @State private var keyText = ""
    @State private var isBusy = false
    @State private var keyError: String?
    @State private var hostError: String?
    @State private var confirmingDelete = false
    @FocusState private var hostFocused: Bool

    var body: some View {
        SettingsPageScaffold(title: "Qwen（阿里雲百煉）") {
            if hasKey {
                enableCard
                SettingsSectionHeader(title: "辨識")
                recognitionCard
                SettingsSectionHeader(title: "熱詞")
                hotwordsCard
                SettingsSectionHeader(title: "連線")
                connectionCard
                deleteCard
            } else {
                setupForm
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: reload)
    }

    // MARK: - Setup

    private var setupForm: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    label("API 金鑰")
                    SecureField(text: $keyText, prompt: placeholder("sk-…")) {
                        Text(verbatim: "API 金鑰")
                    }
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .fieldStyle(isInvalid: keyError != nil)
                    .accessibilityIdentifier("qwen-api-key")
                    error(keyError)
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("主機")
                    TextField(text: $host, prompt: placeholder(ForkDashScopeSettings.defaultHost)) {
                        Text(verbatim: "主機")
                    }
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .fieldStyle(isInvalid: hostError != nil)
                    .onChange(of: host) { _, value in
                        hostError = ForkDashScopeHost.isBeijing(ForkDashScopeHost.normalized(value)) ? nil : ForkDashScopeSetupError.invalidHost.message
                    }
                    .accessibilityIdentifier("qwen-host")
                    error(hostError)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                HexTheme.bgBase,
                in: RoundedRectangle(cornerRadius: HexTheme.cardRadius, style: .continuous)
            )

            Button(action: save) {
                Group {
                    if isBusy {
                        ProgressView().tint(HexTheme.textContrast)
                    } else {
                        Text(verbatim: "儲存")
                            .font(.system(size: 17, weight: .semibold))
                    }
                }
                .foregroundStyle(HexTheme.textContrast)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(HexTheme.bgContrast, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .accessibilityIdentifier("qwen-save")
            .padding(.top, 8)
        }
    }

    private var canSave: Bool {
        !isBusy
            && !keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ForkDashScopeHost.isBeijing(ForkDashScopeHost.normalized(host))
    }

    private func save() {
        isBusy = true
        keyError = nil
        hostError = nil
        Task {
            defer { isBusy = false }
            do {
                try await ForkDashScopeRecognition().save(key: keyText, host: host)
                keyText = ""
                reload()
            } catch let failure as ForkDashScopeSetupError {
                if failure == .invalidHost {
                    hostError = failure.message
                } else {
                    keyError = failure.message
                }
            } catch {
                keyError = ForkDashScopeSetupError.unavailable.message
            }
        }
    }

    // MARK: - Configured

    private var enableCard: some View {
        SettingsCard {
            SettingsToggleRow(
                title: "使用 Qwen 辨識",
                isOn: Binding(
                    get: { isEnabled },
                    set: { value in
                        ForkDashScopeSettings().isEnabled = value
                        isEnabled = value
                    }
                )
            )
        }
    }

    private var recognitionCard: some View {
        SettingsCard {
            row("模型") {
                Menu {
                    Picker(selection: Binding(
                        get: { model },
                        set: { value in
                            ForkDashScopeSettings().model = value
                            model = value
                        }
                    )) {
                        ForEach(ForkDashScopeModel.allCases, id: \.self) { option in
                            Text(verbatim: option.title).tag(option)
                        }
                    } label: {
                        EmptyView()
                    }
                } label: {
                    SettingsMenuValue(value: model.title)
                }
                .accessibilityIdentifier("qwen-model")
            }
            SettingsDivider()
            row("語言") {
                Menu {
                    ForEach(ForkDashScopeLanguage.allCases, id: \.self) { option in
                        Button(option.title) {
                            ForkDashScopeSettings().language = option
                            language = option
                        }
                    }
                } label: {
                    SettingsMenuValue(value: language.title)
                }
            }
            if model == .stream {
                SettingsDivider()
                SettingsToggleRow(
                    title: "過濾語氣詞並潤色",
                    isOn: Binding(
                        get: { disfluencyRemoval },
                        set: { value in
                            ForkDashScopeSettings().disfluencyRemoval = value
                            disfluencyRemoval = value
                        }
                    )
                )
            }
        }
    }

    private var hotwordsCard: some View {
        SettingsCard {
            row("字典") {
                Text(verbatim: "\(wordCount) 個詞")
                    .font(.system(size: 15))
                    .foregroundStyle(HexTheme.textMuted)
            }
            SettingsDivider()
            fieldRow("超級熱詞", text: $superWords, prompt: "逗號分隔，最多 50 個", id: "qwen-super-words") {
                ForkDashScopeSettings().superWordsText = $0
                wordCount = Self.dictionarySize()
            }
            SettingsDivider()
            fieldRow("預編譯熱詞 ID", text: $vocabularyID, prompt: "vocab-…", id: "qwen-vocabulary-id") {
                ForkDashScopeSettings().vocabularyID = $0
            }
        }
    }

    private var connectionCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                row("主機") {
                    TextField(text: $host, prompt: placeholder(ForkDashScopeSettings.defaultHost)) {
                        Text(verbatim: "主機")
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(HexTheme.textMuted)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($hostFocused)
                    .onSubmit(commitHost)
                    .onChange(of: hostFocused) { _, focused in
                        if !focused { commitHost() }
                    }
                    .accessibilityIdentifier("qwen-host")
                }
                if let hostError {
                    error(hostError).padding(.horizontal, 16).padding(.bottom, 10)
                }
            }
            SettingsDivider()
            row("API 金鑰") {
                Text(verbatim: "已儲存")
                    .font(.system(size: 15))
                    .foregroundStyle(HexTheme.textMuted)
            }
            if let fallback {
                SettingsDivider()
                Text(verbatim: "上次改用 Apple 辨識：\(fallback.reason)（\(Self.relative(fallback.at))）")
                    .font(.system(size: 13))
                    .foregroundStyle(HexTheme.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
    }

    private var deleteCard: some View {
        SettingsCard {
            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Text(verbatim: "刪除金鑰")
                    .font(.system(size: 15))
                    .foregroundStyle(HexTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("qwen-delete")
            .confirmationDialog("刪除 Qwen 的 API 金鑰？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("刪除金鑰", role: .destructive) {
                    Task {
                        await ForkDashScopeRecognition().remove()
                        keyText = ""
                        reload()
                    }
                }
            }
        }
    }

    /// Moves to the typed host when DashScope accepts the saved key there; else the page goes
    /// back to the host in use and says why.
    private func commitHost() {
        guard !isBusy else { return }
        isBusy = true
        hostError = nil
        Task {
            defer { isBusy = false }
            do {
                try await ForkDashScopeRecognition().updateHost(host)
            } catch let failure as ForkDashScopeSetupError {
                hostError = failure.message
            } catch {
                hostError = ForkDashScopeSetupError.unavailable.message
            }
            host = ForkDashScopeSettings().host ?? ForkDashScopeSettings.defaultHost
        }
    }

    // MARK: - Pieces

    private func row<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: title)
                .font(.system(size: 15))
                .foregroundStyle(HexTheme.textBase)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }

    private func fieldRow(
        _ title: String,
        text: Binding<String>,
        prompt: String,
        id: String,
        onChange: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            label(title)
            TextField(text: text, prompt: placeholder(prompt)) {
                Text(verbatim: title)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .fieldStyle(isInvalid: false)
            .accessibilityIdentifier(id)
            .onChange(of: text.wrappedValue) { _, value in onChange(value) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 15))
            .foregroundStyle(HexTheme.textBase)
    }

    private func placeholder(_ text: String) -> Text {
        Text(verbatim: text).foregroundStyle(HexTheme.textMuted)
    }

    @ViewBuilder
    private func error(_ message: String?) -> some View {
        if let message {
            Text(verbatim: message)
                .font(.system(size: 13))
                .foregroundStyle(HexTheme.danger)
        }
    }

    private func reload() {
        let settings = ForkDashScopeSettings()
        hasKey = ForkDashScopeKeychain().apiKey() != nil
        isEnabled = settings.isEnabled
        model = settings.model
        language = settings.language
        disfluencyRemoval = settings.disfluencyRemoval
        superWords = settings.superWordsText
        vocabularyID = settings.vocabularyID
        host = settings.host ?? ForkDashScopeSettings.defaultHost
        fallback = settings.lastFallback
        wordCount = Self.dictionarySize()
    }

    private static func dictionarySize() -> Int {
        min(ForkDashScopeVocabulary.words(hints: []).all.count, ForkDashScopeWords.limit)
    }

    private static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .wide).locale(Locale(identifier: "zh_Hant_TW")))
    }
}

private extension View {
    func fieldStyle(isInvalid: Bool) -> some View {
        font(.system(size: 15))
            .foregroundStyle(HexTheme.textBase)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(HexTheme.layer02, in: RoundedRectangle(cornerRadius: HexTheme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: HexTheme.controlRadius, style: .continuous)
                    .strokeBorder(isInvalid ? HexTheme.danger : HexTheme.textFaint, lineWidth: 1)
            }
    }
}
