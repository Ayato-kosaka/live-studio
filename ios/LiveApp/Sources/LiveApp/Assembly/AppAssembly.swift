import Foundation
import LiveCore
import LiveMediaCore
import LiveStore
import LiveStream

/// 版ごとに決まる接続先。どれも空なら、その機能を画面に出さない（鍵を持たない版でも、配信キーで配信できる）。
public struct AppConfiguration: Sendable {
    public var googleClientId = ""
    public var youtubeApiKey = ""
    public var remoteConfigUrl = ""
    public var feedbackUrl = ""
    /// API キーを、このアプリからの要求に限って使えるようにするための名乗り。
    public var bundleId = ""
    /// 通しの試験だけが使う。
    public var stand: Stand?

    /// 通しの試験の相手（`tools/stand`）。
    public struct Stand: Sendable {
        public var youtube: String
        public var accessToken: Secret

        public init(youtube: String, accessToken: Secret) {
            self.youtube = youtube
            self.accessToken = accessToken
        }
    }

    public init() {}

    /// Info.plist に書いた値を読む。ビルドの設定が無いときに残る `$(…)` は、空と同じに扱う。
    public init(info: [String: Any], bundleId: String) {
        func value(_ key: String) -> String {
            let text = (info[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.hasPrefix("$(") ? "" : text
        }
        googleClientId = value("LCGoogleClientID")
        youtubeApiKey = value("LCYouTubeAPIKey")
        remoteConfigUrl = value("LCRemoteConfigURL")
        feedbackUrl = value("LCFeedbackURL")
        self.bundleId = bundleId
    }
}

/// 端末に触る部品。アプリでは Apple の枠組み、試験では仮のもの。
public struct AppPlatform: Sendable {
    public var clock: any LiveClock
    public var transport: any HTTPTransport
    public var device: any DeviceMonitor
    public var host: any LiveHost
    public var vault: any SecretVault
    public var makeEngine: @Sendable (any AssetResolver, any LiveClock) -> any LiveEngine
    public var makePublisher: @Sendable (any LiveClock) -> any StreamPublisher & AnyObject
    public var consent: GoogleSignIn.Consent
    public var companion: CompanionNetwork?

    public init(
        clock: any LiveClock = SystemLiveClock(), transport: any HTTPTransport, device: any DeviceMonitor, host: any LiveHost,
        vault: any SecretVault, makeEngine: @escaping @Sendable (any AssetResolver, any LiveClock) -> any LiveEngine,
        makePublisher: @escaping @Sendable (any LiveClock) -> any StreamPublisher & AnyObject, consent: @escaping GoogleSignIn.Consent,
        companion: CompanionNetwork? = nil
    ) {
        self.clock = clock
        self.transport = transport
        self.device = device
        self.host = host
        self.vault = vault
        self.makeEngine = makeEngine
        self.makePublisher = makePublisher
        self.consent = consent
        self.companion = companion
    }
}

extension AppServices {
    /// アプリの部品を組む。起動のときに1回だけ呼ぶ。`directory` は控えに含めない置き場。
    public static func assemble(
        _ configuration: AppConfiguration, app: AppInfo, legal: Legal, osMajor: Int, directory: URL, platform: AppPlatform
    ) async -> AppServices {
        let (clock, transport, vault) = (platform.clock, platform.transport, platform.vault)
        let settings = SettingsStore(directory: directory)
        let files = LiveFiles(directory)
        let history = HistoryStore(directory: directory, recordings: files.recordings, app: app, clock: clock)
        let studio = Studio(directory: directory, assets: files.assets, vault: vault, nowMs: clock.epochMs())
        let assets = AssetLibrary(directory: files.assets, studio: studio, clock: clock)
        let scenes = SceneRepository(store: StudioSceneStore(studio: studio, clock: clock))
        let keys = StreamKeyStore(vault: vault)
        let remote = RemoteConfigRepository(
            url: configuration.remoteConfigUrl, directory: directory,
            context: RemoteContext(appVersion: app.version, deviceModel: app.deviceModel, osMajor: osMajor),
            downloader: HTTPSDownloader(transport: transport)
        )
        let quota = DailyQuotaLedger(clock: clock, store: FileQuotaStore(file: directory.appendingPathComponent("quota.json")))
        let origin = configuration.stand?.youtube ?? YouTubeOrigin.api
        let (session, signIn) = login(configuration, platform)
        let apiKey = configuration.youtubeApiKey.isEmpty ? nil : ApiCredential.key(
            Secret(configuration.youtubeApiKey), headers: ["X-Ios-Bundle-Identifier": configuration.bundleId]
        )
        let parts = DefaultLiveParts(
            clock: clock, engine: platform.makeEngine(assets, clock),
            profileStore: FileProfileStore(file: directory.appendingPathComponent("profile.json")),
            sessionLogs: StoredSessionLogs(directory: files.sessions),
            liveApi: session.map { YouTubeLiveApi(transport: transport, session: $0, quota: quota, clock: clock, origin: origin) },
            studio: session.map { YouTubeStudioApi(transport: transport, session: $0, quota: quota, clock: clock, origin: origin) },
            hub: chatHub(clock, transport, quota, session, signIn, apiKey, origin), quota: quota, makePublisher: platform.makePublisher
        )
        let controller = LiveController(
            parts: parts, device: platform.device, settings: settings, scenes: scenes, keys: keys, assets: assets,
            history: history, broadcasts: MadeBroadcasts(directory: directory, parts: parts), remote: remote.config, host: platform.host, app: app,
            recordingDirectory: files.recordings
        )
        // 画面に出す前に、持っていてはいけないものを消す。
        if signIn?.state.value == .signedOut { await controller.forgetAccount() }
        await controller.forgetExpired()
        await scenes.load()
        await assets.use(settings.value)
        await controller.start()
        return AppServices(
            parts: parts, controller: controller, device: platform.device, settings: settings, scenes: scenes, keys: keys, assets: assets,
            history: history, remote: remote, feedback: FeedbackSender(url: configuration.feedbackUrl, transport: transport), app: app,
            legal: legal, storage: LocalStorage(files: files, history: history, studio: studio, vault: vault), signIn: signIn,
            publicLives: apiKey.map { PublicLiveLookup(transport: transport, key: $0, quota: quota, clock: clock, origin: origin) },
            companion: platform.companion
        )
    }

    private static func login(_ configuration: AppConfiguration, _ platform: AppPlatform) -> (session: (any AuthSession)?, signIn: (any SignIn)?) {
        if let stand = configuration.stand {
            let session = StandSession(token: stand.accessToken)
            return (session, session)
        }
        let endpoint = GoogleTokenEndpoint(transport: platform.transport, clientId: configuration.googleClientId, clock: platform.clock)
        let session = OAuthSession(provider: endpoint, store: VaultGrantStore(vault: platform.vault), clock: platform.clock)
        guard let signIn = GoogleSignIn(clientId: configuration.googleClientId, session: session, endpoint: endpoint, consent: platform.consent)
        else { return (nil, nil) }
        return (session, signIn)
    }

    private static func chatHub(
        _ clock: any LiveClock, _ transport: any HTTPTransport, _ quota: any QuotaLedger, _ session: (any AuthSession)?,
        _ signIn: (any SignIn)?, _ apiKey: ApiCredential?, _ origin: String
    ) -> DefaultChatHub? {
        guard session != nil || apiKey != nil else { return nil }
        func source(_ kind: ChatSourceKind) -> any ChatSource {
            func make(_ credential: ApiCredential) -> any ChatSource {
                YouTubeChatSource(kind: kind, transport: transport, credential: credential, clock: clock, origin: origin)
            }
            return RoutedChatSource(kind: kind, signedIn: signIn?.state, user: session.map { make(.user($0)) }, key: apiKey.map(make))
        }
        return DefaultChatHub(clock: clock, quota: quota, stream: source(.stream), poll: source(.poll))
    }
}

/// ログインしていればその許可で、していなければ API キーで読む。窓口（`ChatHub`）を1つに保つため、口の側で選ぶ。
struct RoutedChatSource: ChatSource {
    let kind: ChatSourceKind
    let signedIn: StateValue<AuthState>?
    let user: (any ChatSource)?
    let key: (any ChatSource)?

    func open(liveChatId: String, pageToken: String?) -> AsyncThrowingStream<ChatPage, any Error> {
        let source = signedIn?.value == .signedIn || key == nil ? user : key
        return source?.open(liveChatId: liveChatId, pageToken: pageToken)
            ?? AsyncThrowingStream { $0.finish(throwing: ChatSourceError(.unauthorized)) }
    }
}

struct DefaultLiveParts: LiveParts {
    let clock: any LiveClock
    let engine: any LiveEngine
    let profileStore: any ProfileStore
    let sessionLogs: any SessionLogs
    let liveApi: (any LiveApi)?
    let studio: (any StudioApi)?
    let hub: DefaultChatHub?
    let quota: DailyQuotaLedger
    let makePublisher: @Sendable (any LiveClock) -> any StreamPublisher & AnyObject

    var chat: (any ChatHub)? { hub }

    func limitQuota(_ units: Int) { quota.setDailyLimit(units) }

    func takeChatLagMs() -> Int64? { hub?.takeMaxDeliveryLagMs() }

    func personalizer(_ decision: RemoteDecision) -> any Personalizer {
        DefaultPersonalizer(thresholds: decision.thermal, widgetFps: decision.widgetFps)
    }

    func newPublisher() -> any StreamPublisher & AnyObject { makePublisher(clock) }

    func newQualityController(_ config: QualityConfig) -> sending any QualityController { DefaultQualityController(config: config) }
}

/// 通しの試験だけが使う、決まった合言葉のログイン。
final class StandSession: AuthSession, SignIn {
    private let token: Secret
    private let source = StateSource(AuthState.signedIn)
    var state: StateValue<AuthState> { source.state }

    init(token: Secret) { self.token = token }

    func accessToken() async throws -> Secret { token }
    func invalidate(_ token: Secret) {}
    func signIn(choosingAccount: Bool) async -> SignInOutcome {
        source.send(.signedIn)
        return .done
    }
    func signOut() async { source.send(.signedOut) }
}
