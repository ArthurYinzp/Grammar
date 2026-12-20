import AppKit
import GrammarCore

/// What a check runs on: one value for the hotkey check, Try it and the automatic check, instead of a client built
/// in each.
struct CheckBackend {
    let corrector: any Corrector
    /// Pipeline cache key: a different model starts with an empty sentence cache.
    let key: String
    /// Requests in flight at once; nil keeps the pipeline's one (cloud: rate limits).
    let lanes: Int?
    /// The provider when the text leaves the Mac (the card shows a cloud instead of the lock).
    let cloudProvider: CloudProvider?
    /// Remote provider name when checks leave this Mac (nil for Apple Intelligence or loopback Ollama).
    let remoteName: String?
    /// True when the active backend runs on this Mac (Apple Intelligence or loopback Ollama).
    var isLocal: Bool { cloudProvider == nil && remoteName == nil }
}

/// The models on hand: Apple's built-in one (availability, prewarm) and DeepSeek (API key, balance, test). The only
/// type that reads keys from the Keychain and the only one that decides which backend a check uses.
@MainActor
final class ModelController {
    /// The status lines must be drawn again (availability, key or balance changed).
    var onChange: (() -> Void)?
    /// A backend became usable: the automatic check may start.
    var onReady: (() -> Void)?

    private let settings: AppSettings

    /// Apple's built-in model on this Mac, refreshed by `watchApple` and before each check.
    private(set) var apple = AppleIntelligence.current()
    /// The keys while the app runs: read from the Keychain once at launch, then kept in step by save and remove, so
    /// nothing on the typing path queries the Keychain.
    private var keys: [CloudProvider: String] = [:]
    /// Providers whose key the user saved or removed since launch.
    private var keysChanged: Set<CloudProvider> = []
    /// The last DeepSeek balance (Settings › Models and the popover).
    private(set) var balance: BalanceState = .unknown {
        didSet { onChange?() }
    }
    /// The last remote Ollama status (refreshed only on popover open or manual action).
    private(set) var ollamaStatus = OllamaStatus.unknown {
        didSet { onChange?() }
    }
    private var balanceFetchedAt: Date?
    private var ollamaCheckedAt: Date?
    private var isCheckingOllama = false
    /// Changes with every key, so the answer to a request made with an older key is dropped.
    private var balanceRequest = 0
    /// Changes with every Ollama request or configuration change, so stale responses are dropped.
    private var ollamaRequest = 0
    private var lastOllamaSignature: String?
    private var appleTimer: Timer?
    private var appleObserver: NSObjectProtocol?
    /// The Apple prompt already prewarmed, so focus changes don't create a new warm-up session each time.
    private var prewarmedPrompt: PromptChoice?

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Starts following Apple's model, and reads the keys. Not on the main thread: the Keychain may ask the user for
    /// permission first (after a rebuild of a locally signed app) and answers only then; until it does, Grammar runs
    /// without the key instead of hanging at launch.
    func start() {
        watchApple()
        prewarm()
        Task { @MainActor in
            let stored = await Self.storedKeys()
            // A key saved or removed meanwhile is newer.
            for (provider, key) in stored where !keysChanged.contains(provider) { keys[provider] = key }
            guard !keys.isEmpty else { return }
            refreshBalance()
            onChange?()
            onReady?()
        }
    }

    private static func storedKeys() async -> [CloudProvider: String] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var keys: [CloudProvider: String] = [:]
                for provider in CloudProvider.allCases { keys[provider] = APIKeyStore.key(for: provider) }
                done.resume(returning: keys)
            }
        }
    }

    // MARK: Which model

    var savedKeys: Set<CloudProvider> { Set(keys.keys) }
    var hasDeepSeek: Bool { keys[.deepSeek] != nil }
    func apiKey(for provider: CloudProvider) -> String? { keys[provider] }

    var effectiveOllamaModel: String {
        let model = settings.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? OllamaClient.defaultModel : model
    }

    /// Canonical identity of the active Ollama endpoint, model and keep-alive window.
    var ollamaIdentity: String? {
        guard let client = ollamaClient() else { return nil }
        return ollamaSignature(for: client)
    }

    /// Remote model for work the user starts by hand (document panel, paragraph actions): Ollama when enabled,
    /// otherwise DeepSeek when a key is saved. Ollama never falls through to DeepSeek.
    func onDemandClient() -> (any RemoteChatClient)? {
        if settings.ollamaEnabled {
            return ollamaClient(timeout: 90)
        }
        return keys[.deepSeek].map { ChatCompletionsClient(model: settings.dualModel, apiKey: $0, timeout: 90) }
    }

    /// True when the configured Ollama URL targets this Mac's loopback address.
    var ollamaIsLoopback: Bool {
        settings.validatedOllamaURL.map(OllamaClient.isLoopback) ?? false
    }

    /// Provider and model shown on remote review cards and document jobs.
    var remoteProviderName: String {
        if usingOllama { return ollamaIsLoopback ? String(localized: "On this Mac") : "Ollama" }
        return CloudProvider.deepSeek.name
    }
    /// The same provider inside a sentence ("Sent to …", "Asking …"), for work the user starts by hand.
    var onDemandProviderName: String {
        usingOllama && ollamaIsLoopback ? String(localized: "Ollama on this Mac") : remoteProviderName
    }
    var remoteModelName: String { usingOllama ? effectiveOllamaModel : settings.dualModel.name }

    /// Remote Ollama client configured with a valid endpoint. Wake and status use it even when Ollama is not
    /// selected as the proofreading model.
    func ollamaClient(timeout: TimeInterval = 45) -> OllamaClient? {
        guard let url = settings.validatedOllamaURL else { return nil }
        return OllamaClient(baseURL: url, model: effectiveOllamaModel, keepAlive: settings.ollamaKeepAlive, timeout: timeout)
    }

    /// What checks run on, from what this Mac has now. Never switches source by itself.
    var choice: ModelBackend {
        ModelBackend.choose(
            apple: apple,
            cloudKey: !settings.ollamaEnabled && hasDeepSeek && settings.onlineChecksEnabled,
            prefersCloudBase: settings.prefersCloudBase,
            ollamaEnabled: settings.ollamaEnabled && ollamaClient() != nil
        )
    }
    /// Remote Ollama checks first (Apple local model may serve as fallback only).
    var usingOllama: Bool { choice == .ollama }
    /// DeepSeek checks alone (Apple's model can't answer).
    var usingCloud: Bool { choice == .cloud }
    /// Apple's built-in model checks (DeepSeek reviews next to it when a key is saved).
    var usingApple: Bool { choice == .apple }
    /// Some model can check.
    var isUsable: Bool { usingOllama || usingApple || usingCloud }
    /// The model checks use, for status lines and the island.
    var activeName: String {
        if usingOllama { return "Ollama (\(effectiveOllamaModel))" }
        return usingCloud ? settings.cloudModel.name : AppleModel.displayName
    }

    /// The backend checks use now, or nil when Apple Intelligence is unavailable and no DeepSeek key is saved
    /// (`MessagePresenter.showModelNotReady` says what is missing).
    func backend() -> CheckBackend? {
        switch choice {
        case .ollama:
            guard let ollama = ollamaClient() else { return nil }
            // Never fall back silently from Ollama to DeepSeek; only Apple's local model is allowed as fallback.
            let localFallback: (any Corrector)? = apple.isAvailable ? AppleIntelligence.corrector() : nil
            let key = "ollama:\(ollama.baseURL.absoluteString):\(ollama.model)"
                + (localFallback == nil ? "" : ":apple-fallback")
            return CheckBackend(
                corrector: FallbackCorrector(primary: ollama, fallback: localFallback),
                key: key,
                lanes: 1,
                cloudProvider: nil,
                remoteName: OllamaClient.isLoopback(ollama.baseURL) ? nil : "Ollama"
            )
        case .cloud:
            let m = settings.cloudModel
            guard let key = apiKey(for: m.provider) else { return nil }
            return CheckBackend(corrector: CloudClient.make(model: m, apiKey: key), key: "cloud:\(m.provider.rawValue):\(m.id)",
                                lanes: nil, cloudProvider: m.provider, remoteName: m.provider.name)
        case .apple:
            guard let c = AppleIntelligence.corrector() else { return nil }
            let fallback: (any Corrector)? = !settings.ollamaEnabled && settings.onlineChecksEnabled
                ? apiKey(for: .deepSeek).map { CloudClient.make(model: settings.cloudModel, apiKey: $0) }
                : nil
            let key = fallback == nil ? AppleModel.cacheKey : "\(AppleModel.cacheKey):fallback:\(settings.cloudModel.id)"
            return CheckBackend(corrector: FallbackCorrector(primary: c, fallback: fallback), key: key,
                                lanes: AppleModel.requestLanes, cloudProvider: nil, remoteName: nil)
        case .unusable:
            return nil
        }
    }

    // MARK: Apple's model

    /// Asks the system again (Apple Intelligence turned on or off, the model finished preparing).
    func refreshApple() {
        let now = AppleIntelligence.current()
        if now != apple {
            Log.write("apple model: \(apple.rawValue) → \(now.rawValue)")
            apple = now
            if !now.isAvailable { prewarmedPrompt = nil }
            onChange?()
            if now.isAvailable {
                prewarm()
                onReady?()
            }
        }
        updateAppleTimer(for: now)
    }

    /// Warms Apple's on-device model once for the current system prompt, so the first pause after focus doesn't
    /// pay model start-up. The session text stays local, like every other Apple request.
    func prewarm() {
        guard apple.isAvailable else { return }
        let prompt = settings.promptChoice
        guard prewarmedPrompt != prompt else { return }
        prewarmedPrompt = prompt
        AppleIntelligence.prewarm(system: Prompt.system(for: prompt))
    }

    /// macOS 26+: refresh when the app becomes active (returning from System Settings); only keep a slow timer
    /// while the system reports that the model is still being prepared.
    private func watchApple() {
        guard AppleIntelligence.canRun else { return }
        if appleObserver == nil {
            appleObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshApple() }
            }
        }
        refreshApple()
    }

    private func updateAppleTimer(for state: AppleModelAvailability) {
        guard state == .modelNotReady else {
            appleTimer?.invalidate()
            appleTimer = nil
            return
        }
        guard appleTimer == nil else { return }
        appleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.apple == .modelNotReady { self.refreshApple() }
            }
        }
    }

    // MARK: DeepSeek (BYOK)

    /// Saves a key in the Keychain. Returns an error message, or nil.
    func saveKey(_ key: String, for provider: CloudProvider) -> String? {
        if let error = APIKeyStore.save(key, for: provider) { return error }
        keys[provider] = key
        keysChanged.insert(provider)
        Log.write("cloud: \(provider.rawValue) key saved")
        forgetBalance()
        refreshBalance()
        onChange?()
        onReady?()
        return nil
    }

    /// Removes the key. Where Apple Intelligence is unavailable, checks stop until another key or Apple's model
    /// is available.
    func removeKey(_ provider: CloudProvider) {
        APIKeyStore.remove(provider)
        keys[provider] = nil
        keysChanged.insert(provider)
        Log.write("cloud: \(provider.rawValue) key removed")
        forgetBalance()
        onChange?()
    }

    private func forgetBalance() {
        balanceRequest += 1
        balanceFetchedAt = nil
        balance = .unknown
    }

    /// Asks DeepSeek for the balance. `ifStale`: only when the last answer is older than 10 minutes (the popover).
    func refreshBalance(ifStale: Bool = false) {
        guard let key = apiKey(for: .deepSeek) else {
            if balance != .unknown { balance = .unknown }
            return
        }
        if ifStale, let at = balanceFetchedAt, Date().timeIntervalSince(at) < 600 { return }
        if balance == .loading { return }
        balanceFetchedAt = Date()
        balance = .loading
        let request = balanceRequest
        Task { @MainActor in
            do {
                let b = try await DeepSeekBalance.fetch(apiKey: key)
                guard request == self.balanceRequest else { return }
                self.balance = .loaded(b, at: Date())
                Log.write("deepseek: balance \(b.display), available \(b.isAvailable)")
            } catch {
                guard request == self.balanceRequest else { return }
                self.balanceFetchedAt = nil
                self.balance = .failed(error.localizedDescription)
                Log.write("deepseek: balance failed: \(error.localizedDescription)")
            }
        }
    }

    /// Settings › Models › Test: one sample sentence through the selected model, with the session prompt.
    func test(_ provider: CloudProvider) async -> CloudTestState {
        guard let key = apiKey(for: provider) else { return .failed(String(localized: "No key saved")) }
        let m = settings.cloudModel(for: provider)
        let sample = "She have two cat."
        let started = Date()
        do {
            let reply = try await CloudClient.make(model: m, apiKey: key)
                .correct(sample, system: Prompt.system(for: settings.promptChoice))
            let seconds = String(format: "%.1f s", Date().timeIntervalSince(started))
            let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            Log.write("cloud: test \(provider.rawValue) \(m.id) ok in \(seconds)")
            if reply.truncated {
                return .failed(String(localized: "The reply was cut off (\(seconds)). The model may be thinking first; pick another model"))
            }
            return .passed(String(localized: "Works · \(seconds) · “\(sample)” → “\(text.prefix(60))”"))
        } catch {
            Log.write("cloud: test \(provider.rawValue) \(m.id) failed: \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Ollama (Remote / Tailscale)

    private func ollamaSignature(for client: OllamaClient) -> String {
        "\(client.baseURL.absoluteString)|\(client.model)|\(settings.ollamaKeepAlive)"
    }

    private func syncOllamaConfig(for client: OllamaClient?) {
        let sig = client.map(ollamaSignature(for:))
        guard sig != lastOllamaSignature else { return }
        lastOllamaSignature = sig
        ollamaRequest += 1
        isCheckingOllama = false
        ollamaCheckedAt = nil
        if ollamaStatus != .unknown {
            ollamaStatus = .unknown
        }
    }

    /// Drops in-flight Ollama wake/status responses without starting another network request.
    func invalidateOllamaRequests() {
        syncOllamaConfig(for: ollamaClient())
    }

    /// Checks Ollama reachability and model load state.
    /// `ifStale`: skips if checked within the last 30 seconds (used when opening the popover).
    func refreshOllamaStatus(ifStale: Bool = false) {
        if ifStale, !settings.ollamaEnabled { return }
        let client = ollamaClient()
        syncOllamaConfig(for: client)
        guard let client else {
            ollamaStatus = .unknown
            ollamaCheckedAt = nil
            return
        }
        if ifStale, let at = ollamaCheckedAt, Date().timeIntervalSince(at) < 30 { return }
        if isCheckingOllama || ollamaStatus.isWaking { return }
        isCheckingOllama = true
        ollamaCheckedAt = Date()
        ollamaRequest += 1
        let request = ollamaRequest
        Task { @MainActor in
            let status = await client.checkStatus()
            guard request == self.ollamaRequest else { return }
            self.isCheckingOllama = false
            // Preserve waking state if a wake started concurrently.
            if !self.ollamaStatus.isWaking {
                self.ollamaStatus = status
            }
        }
    }

    /// Wakes the configured Ollama model by loading it into memory.
    func wakeOllama() {
        let client = ollamaClient()
        syncOllamaConfig(for: client)
        guard let client else { return }
        if ollamaStatus.isWaking { return }
        var current = ollamaStatus
        current.isWaking = true
        current.errorMessage = nil
        ollamaStatus = current
        ollamaRequest += 1
        let request = ollamaRequest
        Task { @MainActor in
            do {
                let latency = try await client.wake()
                guard request == self.ollamaRequest else { return }
                let updated = OllamaStatus(
                    isOnline: true,
                    isModelLoaded: true,
                    latencyMs: latency,
                    checkedAt: Date(),
                    isWaking: false,
                    errorMessage: nil
                )
                self.ollamaStatus = updated
                self.ollamaCheckedAt = updated.checkedAt
                self.onReady?()
            } catch {
                guard request == self.ollamaRequest else { return }
                self.ollamaStatus = OllamaStatus(
                    isOnline: false,
                    isModelLoaded: false,
                    latencyMs: nil,
                    checkedAt: Date(),
                    isWaking: false,
                    errorMessage: error.localizedDescription
                )
                self.ollamaCheckedAt = Date()
            }
        }
    }
}
