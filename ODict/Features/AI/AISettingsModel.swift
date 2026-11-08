import SwiftUI

enum AIConnectionVerificationState: Equatable {
    case idle, checking, success, failure(String), cancelled
}

@MainActor
final class AISettingsModel: ObservableObject {
    @Published var configuration: AIConfiguration
    @Published var key = ""
    @Published var profiles: [AIServiceProfile]
    @Published var selectedID: UUID
    @Published private(set) var activeID: UUID
    @Published private(set) var savedActiveID: UUID
    @Published private(set) var savedActiveName: String
    /// Anything that would be lost when the window closes: unsaved prompts, or
    /// an auto-save that has not yet settled. Profile and language changes are
    /// saved immediately, so they do not stay dirty.
    @Published private(set) var hasChanges = false
    // Keep service edits/save failures separate so reverting a prompt cannot
    // clear another change that still needs to be persisted.
    private var hasUnsavedServiceChanges = false {
        didSet { refreshHasChanges() }
    }
    private func refreshHasChanges() {
        let changed = hasUnsavedServiceChanges || hasUnsavedPrompts
        if hasChanges != changed { hasChanges = changed }
    }
    @Published private(set) var shared: AISharedPreferences
    var selectedName: String { profileName(selectedID) }
    var activeName: String { profileName(activeID) }
    private func profileName(_ id: UUID) -> String {
        let name = profiles.first(where: { $0.id == id })?.name ?? ""
        return name.isEmpty ? "未命名配置" : name
    }
    /// The two prompts are the only fields that need an explicit save; compare
    /// the editable copy against the last persisted one.
    var hasUnsavedPrompts: Bool {
        shared.wordPrompt != savedPrompts.word || shared.translationPrompt != savedPrompts.translation
    }
    @Published private(set) var availableModels: [String] = []
    @Published private(set) var isFetchingModels = false
    @Published private(set) var modelsMessage: String?
    private struct EditorSnapshot {
        let profiles: [AIServiceProfile]
        let selectedID: UUID
        let configuration: AIConfiguration
        let key: String
        let keys: [UUID: String]
        let loaded: Bool
        let hasUnsavedServiceChanges: Bool
    }
    private var editorSnapshot: EditorSnapshot?
    private var draftKeys: [UUID: String] = [:]
    private var modelsTask: Task<Void, Never>?
    private var modelsRevision = UUID()
    @Published private(set) var loaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published private(set) var verificationState: AIConnectionVerificationState = .idle
    var isVerifying: Bool { verificationState == .checking }
    @Published private(set) var message: String?
    @Published private(set) var succeeded = false
    private let client: AIQueryServing
    private let loadSettings: () async throws -> AISavedSettings
    private let saveLibrary: ((AIServiceLibrary, [UUID: String]) async throws -> Void)?
    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var verification: Task<Void, Never>?
    private var revision = UUID()
    private var verificationRevision = UUID()
    // The last persisted prompt values; the editable copy lives in `shared`.
    private var savedPrompts: (word: String, translation: String)
    // Writes are serialized: at most one is in flight and the latest state is
    // written once it settles, so rapid changes never race each other.
    private var needsSave = false
    private var pendingIncludesPrompts = false
    private var pendingSuccessMessage: String?
    private var saveCompletions: [(Bool) -> Void] = []

    init(client: AIQueryServing = AIClient(),
         loadSettings: @escaping () async throws -> AISavedSettings = { try await AISettingsStore.load() },
         saveLibrary: ((AIServiceLibrary, [UUID: String]) async throws -> Void)? = nil) {
        let library = AISettingsStore.library
        configuration = library.effectiveConfiguration
        profiles = library.profiles
        selectedID = library.selectedID
        activeID = library.selectedID
        savedActiveID = library.selectedID
        savedActiveName = library.selected.name
        shared = library.preferences
        savedPrompts = (library.preferences.wordPrompt, library.preferences.translationPrompt)
        self.client = client
        self.loadSettings = loadSettings
        self.saveLibrary = saveLibrary
    }

    func load() {
        guard !loaded, !isLoading else { return }
        isLoading = true
        let token = revision
        let loadSettings = loadSettings
        let profile = profiles.first(where: { $0.id == selectedID })
        let useSelected = selectedID != AISettingsStore.library.selectedID
        loadTask = Task { [weak self] in
            do {
                let saved: AISavedSettings
                if useSelected, let profile {
                    saved = AISavedSettings(configuration: profile.configuration,
                                            key: try await KeychainStore.loadSecret(account: profile.keyAccount))
                } else { saved = try await loadSettings() }
                guard !Task.isCancelled, let self, self.revision == token else { return }
                self.configuration = saved.configuration
                self.key = saved.key
                self.loaded = true
                self.isLoading = false
                self.loadTask = nil
                if self.needsSave { self.beginPersist() }
            } catch {
                guard !Task.isCancelled, let self, self.revision == token else { return }
                self.isLoading = false; self.loadTask = nil
                self.message = error.localizedDescription; self.succeeded = false
                self.failDeferredSave()
            }
        }
    }

    /// Validates and trims the currently selected profile's configuration. When
    /// `usingPromptDrafts` is false (auto-saves and verification), the last saved
    /// prompts stand in for any in-progress prompt edits so they cannot block an
    /// unrelated change or connection check.
    private func draft(usingPromptDrafts: Bool) throws -> AISavedSettings {
        var effective = shared
        if !usingPromptDrafts {
            effective.wordPrompt = savedPrompts.word
            effective.translationPrompt = savedPrompts.translation
        }
        var value = effective.applying(to: configuration)
        value.address = value.address.trimmingCharacters(in: .whitespacesAndNewlines)
        value.model = value.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try AISettingsStore.validate(value, key: secret)
        return AISavedSettings(configuration: value, key: secret)
    }

    private func validatePromptDrafts() throws {
        let word = shared.wordPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = shared.translationPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !translation.isEmpty,
              shared.wordPrompt.count <= AIConfiguration.maximumPrompt,
              shared.translationPrompt.count <= AIConfiguration.maximumPrompt else {
            throw AIError.validation("解释和翻译提示语不能为空，且每份最多 \(AIConfiguration.maximumPrompt) 字。")
        }
    }

    /// Explicit save for the prompts (and any other state that happens to be
    /// pending). Everything else saves automatically, so this is the only
    /// user-facing save action on the AI page.
    func save(completion: ((Bool) -> Void)? = nil) {
        cancelModels(); cancelVerification(clearFeedback: true)
        succeeded = false
        do { try validatePromptDrafts() }
        catch {
            message = error.localizedDescription
            completion?(false)
            return
        }
        persistNow(includePromptDrafts: true, successMessage: "已保存提示语。", completion: completion)
    }

    /// Persists profile changes made in the editor sheet, immediately.
    func saveProfileChanges() {
        persistNow(includePromptDrafts: false)
    }

    private func persistNow(includePromptDrafts: Bool,
                            successMessage: String? = nil,
                            completion: ((Bool) -> Void)? = nil) {
        if let completion { saveCompletions.append(completion) }
        pendingIncludesPrompts = pendingIncludesPrompts || includePromptDrafts
        if let successMessage { pendingSuccessMessage = successMessage }
        message = nil; succeeded = false
        guard !isSaving else { needsSave = true; return }
        // Wait out a pending keychain read (for example after deleting the
        // selected interface); the load completion flushes the deferred write.
        if isLoading { needsSave = true; return }
        beginPersist()
    }

    private func beginPersist() {
        needsSave = false
        let includePrompts = pendingIncludesPrompts
        pendingIncludesPrompts = false
        let successMessage = pendingSuccessMessage
        pendingSuccessMessage = nil
        guard loaded else {
            succeeded = false
            message = "尚未读取钥匙串，请先读取钥匙串后重试。"
            finishSave(success: false)
            return
        }
        var persistedShared = shared
        if !includePrompts {
            persistedShared.wordPrompt = savedPrompts.word
            persistedShared.translationPrompt = savedPrompts.translation
        }
        syncDraft()
        let library = AIServiceLibrary(profiles: profiles, selectedID: activeID, shared: persistedShared)
        let keys = draftKeys
        let saveLibrary = saveLibrary
        isSaving = true
        saveTask = Task { [weak self] in
            do {
                if let saveLibrary { try await saveLibrary(library, keys) }
                else { try await AISettingsStore.saveLibrary(library, keys: keys) }
                guard !Task.isCancelled, let self else { return }
                self.isSaving = false; self.saveTask = nil
                let savedName = library.profiles.first(where: { $0.id == library.selectedID })?.name ?? ""
                self.savedActiveID = library.selectedID
                self.savedActiveName = savedName.isEmpty ? "未命名配置" : savedName
                if includePrompts {
                    self.savedPrompts = (persistedShared.wordPrompt, persistedShared.translationPrompt)
                }
                if let successMessage {
                    self.succeeded = true; self.message = successMessage
                } else {
                    self.succeeded = false; self.message = nil
                }
                self.hasUnsavedServiceChanges = false
                self.refreshHasChanges()
                if self.needsSave { self.beginPersist() }
                else { self.finishSave(success: true) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isSaving = false; self.saveTask = nil
                self.succeeded = false; self.message = error.localizedDescription
                self.refreshHasChanges()
                self.needsSave = false
                self.pendingIncludesPrompts = false; self.pendingSuccessMessage = nil
                self.finishSave(success: false)
            }
        }
    }

    private func finishSave(success: Bool) {
        let completions = saveCompletions
        saveCompletions.removeAll()
        for completion in completions { completion(success) }
    }

    /// A save was deferred until a keychain read finished, but that read failed:
    /// settle it so a close/termination waiter can never hang.
    private func failDeferredSave() {
        guard needsSave else { return }
        needsSave = false
        pendingIncludesPrompts = false
        pendingSuccessMessage = nil
        hasUnsavedServiceChanges = true
        finishSave(success: false)
    }

    /// Waits for the in-flight save to settle without starting another write,
    /// so a close/termination that lands during a save never re-persists.
    func waitForSave(completion: @escaping (Bool) -> Void) {
        if isSaving { saveCompletions.append(completion) }
        else { completion(true) }
    }

    func verify() {
        guard !isSaving, !isVerifying else { return }
        guard loaded else {
            verificationState = .failure("请先读取钥匙串，再验证连接。")
            return
        }
        let saved: AISavedSettings
        do { saved = try draft(usingPromptDrafts: false) }
        catch { verificationState = .failure(error.localizedDescription); return }
        verificationState = .checking
        let token = verificationRevision
        let client = client
        verification = Task { [weak self] in
            do {
                _ = try await client.answer(text: "Hello.", kind: .translation, target: nil, settings: saved)
                guard !Task.isCancelled, let self, token == self.verificationRevision else { return }
                self.verification = nil
                self.verificationState = .success
            } catch {
                guard !Task.isCancelled, let self, token == self.verificationRevision else { return }
                self.verification = nil
                let text = (error as? URLError)?.code == .timedOut
                    ? "请求超时，请检查服务或思考设置后重试。" : error.localizedDescription
                self.verificationState = .failure(text)
            }
        }
    }

    private func snapshotEditor() {
        editorSnapshot = EditorSnapshot(profiles: profiles, selectedID: selectedID,
            configuration: configuration, key: key, keys: draftKeys, loaded: loaded, hasUnsavedServiceChanges: hasUnsavedServiceChanges)
    }
    func beginEditingProfile(_ id: UUID) {
        guard !isSaving, !isLoading, editorSnapshot == nil,
              profiles.contains(where: { $0.id == id }) else { return }
        snapshotEditor()
        cancelModels(); cancelVerification(clearFeedback: true); message = nil; succeeded = false
        if loaded { select(id) } else { activate(id) }
    }
    func beginAddingProfile() {
        guard loaded, !isSaving, profiles.count < AISettingsStore.maximumProfiles, editorSnapshot == nil else { return }
        snapshotEditor()
        addProfile()
    }
    func finishEditingProfile() -> Bool {
        guard loaded, !isSaving else { return false }
        do {
            let saved = try draft(usingPromptDrafts: false)
            configuration = saved.configuration; key = saved.key
            syncDraft()
            editorSnapshot = nil
            cancelModels(); cancelVerification(clearFeedback: true)
            message = nil; succeeded = false
            return true
        } catch {
            message = error.localizedDescription; succeeded = false
            return false
        }
    }
    func cancelEditingProfile() {
        // Never cancel an in-flight save: the editor sheet closes right after the
        // save starts, so the draft reverting must not race the keychain write.
        guard !isSaving, let snapshot = editorSnapshot else { return }
        cancelModels(); cancelVerification(clearFeedback: true)
        loadTask?.cancel(); loadTask = nil; revision = UUID()
        profiles = snapshot.profiles; selectedID = snapshot.selectedID
        configuration = snapshot.configuration; key = snapshot.key; draftKeys = snapshot.keys
        loaded = snapshot.loaded; hasUnsavedServiceChanges = snapshot.hasUnsavedServiceChanges; isLoading = false
        editorSnapshot = nil; message = nil; succeeded = false
    }
    func setDefaultProfile(_ id: UUID) {
        guard !isSaving, !isLoading, editorSnapshot == nil,
              profiles.contains(where: { $0.id == id }), activeID != id else { return }
        activeID = id; hasUnsavedServiceChanges = true; message = nil; succeeded = false
    }
    func removeProfile(_ id: UUID) {
        guard !isSaving, !isLoading, editorSnapshot == nil, profiles.count > 1,
              profiles.contains(where: { $0.id == id }) else { return }
        if id == selectedID { removeProfile(); return }
        profiles.removeAll { $0.id == id }; draftKeys.removeValue(forKey: id)
        if activeID == id { activeID = profiles[0].id }
        hasUnsavedServiceChanges = true; message = nil; succeeded = false
    }

    private func syncDraft() {
        if let index = profiles.firstIndex(where: { $0.id == selectedID }) { profiles[index].configuration = configuration }
        draftKeys[selectedID] = key
    }
    func rename(_ name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == selectedID }) else { return }
        let bounded = String(name.prefix(60))
        guard profiles[index].name != bounded else { return }
        profiles[index].name = bounded
        hasUnsavedServiceChanges = true
        message = nil; succeeded = false
    }
    func updateShared<Value: Equatable>(_ path: WritableKeyPath<AISharedPreferences, Value>, value: Value) {
        guard shared[keyPath: path] != value else { return }
        let isPrompt = (path as AnyKeyPath) == \AISharedPreferences.wordPrompt
            || (path as AnyKeyPath) == \AISharedPreferences.translationPrompt
        edited(markChanges: !isPrompt)
        shared[keyPath: path] = value
        refreshHasChanges()
        // Prompt edits stay drafts until 保存提示语; language selectors are
        // persisted by the view calling saveProfileChanges() right after.
    }
    func useSelectedProfile() {
        guard loaded, !isSaving, activeID != selectedID else { return }
        activeID = selectedID; hasUnsavedServiceChanges = true
        message = nil; succeeded = false
    }
    func select(_ id: UUID) {
        guard id != selectedID, loaded, !isSaving else { return }
        syncDraft()
        activate(id)
    }
    private func activate(_ id: UUID) {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        cancelModels(); edited(markChanges: false)
        selectedID = id; configuration = profile.configuration; key = ""
        revision = UUID()
        if let secret = draftKeys[id] { key = secret; return }
        loaded = false; isLoading = true
        let token = revision
        loadTask = Task { [weak self] in
            do {
                let secret = try await KeychainStore.loadSecret(account: profile.keyAccount)
                guard !Task.isCancelled, let self, self.revision == token else { return }
                self.key = secret; self.loaded = true; self.isLoading = false; self.loadTask = nil
                if self.needsSave { self.beginPersist() }
            } catch {
                guard !Task.isCancelled, let self, self.revision == token else { return }
                self.isLoading = false; self.loadTask = nil; self.message = error.localizedDescription
                self.failDeferredSave()
            }
        }
    }
    func addProfile() {
        guard loaded, !isSaving, profiles.count < AISettingsStore.maximumProfiles else { return }
        syncDraft()
        var number = profiles.count + 1
        while profiles.contains(where: { $0.name == "配置 \(number)" }) { number += 1 }
        let profile = AIServiceProfile(id: UUID(), name: "配置 \(number)", configuration: AIConfiguration())
        profiles.append(profile); draftKeys[profile.id] = ""; hasUnsavedServiceChanges = true
        activate(profile.id)
    }
    func removeProfile() {
        guard loaded, !isSaving, profiles.count > 1 else { return }
        hasUnsavedServiceChanges = true
        draftKeys.removeValue(forKey: selectedID)
        profiles.removeAll { $0.id == selectedID }
        if activeID == selectedID { activeID = profiles[0].id }
        activate(profiles[0].id)
    }
    func fetchModels() {
        guard loaded, !isSaving, !isFetchingModels else { return }
        cancelModels()
        isFetchingModels = true
        let token = modelsRevision
        let address = configuration.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = client
        modelsTask = Task { [weak self] in
            do {
                let models = try await client.models(address: address, key: secret)
                guard !Task.isCancelled, let self, self.modelsRevision == token else { return }
                self.availableModels = models; self.isFetchingModels = false; self.modelsTask = nil
                self.modelsMessage = "已获取 \(models.count) 个模型，可从列表选择或手动填写。"
            } catch {
                guard !Task.isCancelled, let self, self.modelsRevision == token else { return }
                self.modelsMessage = "获取失败：" + error.localizedDescription
                self.isFetchingModels = false; self.modelsTask = nil
            }
        }
    }
    func cancelModels() {
        modelsTask?.cancel(); modelsTask = nil; modelsRevision = UUID()
        isFetchingModels = false; availableModels = []; modelsMessage = nil
    }

    // Only user edits invalidate feedback; programmatic loading/saving must not erase it.
    func update<Value: Equatable>(_ path: WritableKeyPath<AIConfiguration, Value>, value: Value) {
        guard configuration[keyPath: path] != value else { return }
        if (path as AnyKeyPath) == \AIConfiguration.address { cancelModels() }
        edited()
        configuration[keyPath: path] = value
    }
    func updateKey(_ value: String) {
        guard key != value else { return }
        cancelModels(); edited()
        key = value
    }
    private func edited(markChanges: Bool = true) {
        if markChanges { hasUnsavedServiceChanges = true }
        cancelVerification(clearFeedback: true)
        message = nil; succeeded = false
    }
    /// Removes page-scoped feedback (for example a previous save result) when the
    /// page is left, so returning to it shows the current state instead.
    func clearFeedback() {
        message = nil; succeeded = false
    }
    func cancelVerification(clearFeedback: Bool = false) {
        let wasVerifying = isVerifying
        verification?.cancel(); verification = nil
        verificationRevision = UUID()
        if clearFeedback { verificationState = .idle }
        else if wasVerifying { verificationState = .cancelled }
    }
    func close() {
        cancelVerification(clearFeedback: true)
        loadTask?.cancel(); loadTask = nil
        saveTask?.cancel(); saveTask = nil
        revision = UUID()
        cancelModels(); draftKeys.removeAll(); editorSnapshot = nil; saveCompletions.removeAll()
        needsSave = false; pendingIncludesPrompts = false; pendingSuccessMessage = nil
        let library = AISettingsStore.library
        profiles = library.profiles; selectedID = library.selectedID; activeID = library.selectedID
        shared = library.preferences
        savedPrompts = (library.preferences.wordPrompt, library.preferences.translationPrompt)
        savedActiveID = library.selectedID; savedActiveName = library.selected.name; hasUnsavedServiceChanges = false
        key = ""; loaded = false; isLoading = false; isSaving = false
    }
    deinit {
        loadTask?.cancel(); saveTask?.cancel(); verification?.cancel(); modelsTask?.cancel()
    }
}
