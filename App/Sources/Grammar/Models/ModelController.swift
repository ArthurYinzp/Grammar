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
    /// The provider when a cloud model does the base check; nil for Apple's model.
    let cloudProvider: CloudProvider?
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

    /// Apple's built-in model on this Mac, refreshed by `watchApple`, `appActivated` and before each hotkey check.
    private(set) var apple: AppleModelAvailability
    private let availability: @MainActor () -> AppleModelAvailability
    private var appleAskedAt = Date.distantPast
    /// The keys while the app runs: read from the Keychain once at launch, then kept in step by save and remove, so
    /// nothing on the typing path queries the Keychain.
    private var keys: [CloudProvider: String] = [:]
    /// Providers whose key the user saved or removed since launch.
    private var keysChanged: Set<CloudProvider> = []
    /// The last DeepSeek balance (Settings › Models and the popover).
    private(set) var balance: BalanceState = .unknown {
        didSet { onChange?() }
    }
    private var balanceFetchedAt: Date?
    /// Changes with every key, so the answer to a request made with an older key is dropped.
    private var balanceRequest = 0
    private var appleTimer: Timer?
    private var appleObserver: NSObjectProtocol?
    /// The Apple prompt already prewarmed, so focus changes don't create a new warm-up session each time.
    private var prewarmedPrompt: PromptChoice?

    init(settings: AppSettings, availability: @escaping @MainActor () -> AppleModelAvailability = AppleIntelligence.current) {
        self.settings = settings
        self.availability = availability
        apple = availability()
    }

    deinit {
        appleTimer?.invalidate()
        if let appleObserver { NotificationCenter.default.removeObserver(appleObserver) }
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

    /// DeepSeek client for work the user starts by hand (document panel, paragraph actions), when a key is saved.
    func onDemandClient() -> (any RemoteChatClient)? {
        keys[.deepSeek].map { ChatCompletionsClient(model: settings.dualModel, apiKey: $0, timeout: 90) }
    }

    /// Which DeepSeek model and key `onDemandClient` uses: a cache made for another one is stale.
    var onDemandIdentity: String { "deepseek:" + settings.dualModel.id + "\n" + (keys[.deepSeek] ?? "") }

    /// Canonical display metadata for the active backend and cloud reviewer.
    struct DisplayInfo: Equatable {
        let providerID: String
        let activeName: String
        let remoteProviderName: String
        let onDemandProviderName: String
        let remoteModelName: String
    }

    var displayInfo: DisplayInfo {
        DisplayInfo(
            providerID: "deepseek",
            activeName: activeName,
            remoteProviderName: remoteProviderName,
            onDemandProviderName: onDemandProviderName,
            remoteModelName: remoteModelName
        )
    }

    /// Provider and model shown on remote review cards and document jobs.
    var remoteProviderName: String { CloudProvider.deepSeek.name }
    /// The same provider inside a sentence ("Asking …"), for work the user starts by hand.
    var onDemandProviderName: String { CloudProvider.deepSeek.name }
    var remoteModelName: String { settings.dualModel.name }

    /// What checks run on, from what this Mac has now. Never switches source by itself.
    var choice: ModelBackend {
        ModelBackend.choose(
            apple: apple,
            cloudKey: hasDeepSeek && settings.onlineChecksEnabled,
            prefersCloudBase: settings.prefersCloudBase
        )
    }
    /// DeepSeek checks alone (Apple's model can't answer, or user kept legacy cloud base).
    var usingCloud: Bool { choice == .cloud }
    /// Apple's built-in model checks (DeepSeek reviews next to it when a key is saved and online checks are on).
    var usingApple: Bool { choice == .apple }
    /// Some model can check.
    var isUsable: Bool { usingApple || usingCloud }
    /// The model checks use, for status lines and the island.
    var activeName: String {
        usingCloud ? settings.cloudModel.name : AppleModel.displayName
    }

    /// The backend checks use now, or nil when Apple Intelligence is unavailable and no DeepSeek key is saved
    /// (`MessagePresenter.showModelNotReady` says what is missing).
    func backend() -> CheckBackend? {
        switch choice {
        case .cloud:
            let m = settings.cloudModel
            guard let key = apiKey(for: m.provider) else { return nil }
            return CheckBackend(corrector: CloudClient.make(model: m, apiKey: key), key: "cloud:\(m.provider.rawValue):\(m.id)",
                                lanes: nil, cloudProvider: m.provider)
        case .apple:
            guard let c = AppleIntelligence.corrector() else { return nil }
            let fallback: (any Corrector)? = settings.onlineChecksEnabled
                ? apiKey(for: .deepSeek).map { CloudClient.make(model: settings.cloudModel, apiKey: $0) }
                : nil
            let key = fallback == nil ? AppleModel.cacheKey : "\(AppleModel.cacheKey):fallback:\(settings.cloudModel.id)"
            return CheckBackend(corrector: FallbackCorrector(primary: c, fallback: fallback), key: key,
                                lanes: AppleModel.requestLanes, cloudProvider: nil)
        case .unusable:
            return nil
        }
    }

    // MARK: Apple's model

    /// Asks the system again (Apple Intelligence turned on or off, the model finished preparing).
    func refreshApple() {
        let now = availability()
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

    /// Another app came to the front. Turning Apple Intelligence on or off happens in System Settings, so the automatic
    /// check learns of it as soon as the user is back; at most once a second, for quick app switching.
    func appActivated(now: Date = Date()) {
        guard abs(now.timeIntervalSince(appleAskedAt)) >= 1 else { return }
        appleAskedAt = now
        refreshApple()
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
}
