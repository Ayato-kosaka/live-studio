import Foundation
import LiveCore

public enum SignInOutcome: Sendable {
    case done
    /// 利用者がやめた。
    case cancelled
    case failed
}

/// YouTube へのログイン。設定の無い版では持たない。
public protocol SignIn: Sendable {
    var state: StateValue<AuthState> { get }

    /// 同意の画面を出す。`choosingAccount` なら、前と違うアカウントも選べるようにする。
    func signIn(choosingAccount: Bool) async -> SignInOutcome

    func signOut() async
}

/// iOS 用のクライアント ID でのログイン。同意の画面を出すところだけを、外から渡す。
public struct GoogleSignIn: SignIn {
    /// URL を開き、戻ってきた URL を返す。利用者が閉じたら nil。
    public typealias Consent = @Sendable (_ url: URL, _ callbackScheme: String) async -> URL?

    private let clientId: String
    private let session: OAuthSession
    private let endpoint: GoogleTokenEndpoint
    private let consent: Consent
    private let origin: String

    public var state: StateValue<AuthState> { session.state }

    /// クライアント ID の形が違えば nil（ログインを出さない版として動く）。
    public init?(
        clientId: String, session: OAuthSession, endpoint: GoogleTokenEndpoint, origin: String = "https://accounts.google.com",
        consent: @escaping Consent
    ) {
        guard Self.callbackScheme(clientId) != nil else { return nil }
        self.clientId = clientId
        self.session = session
        self.endpoint = endpoint
        self.origin = origin
        self.consent = consent
    }

    /// `<番号>.apps.googleusercontent.com` を逆順にした、戻り先の名前。
    static func callbackScheme(_ clientId: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientId.hasSuffix(suffix), clientId.count > suffix.count else { return nil }
        return "com.googleusercontent.apps.\(clientId.dropLast(suffix.count))"
    }

    public func signIn(choosingAccount: Bool) async -> SignInOutcome {
        guard let scheme = Self.callbackScheme(clientId),
              let login = try? OAuthLogin(clientId: clientId, redirectURI: "\(scheme):/oauth2redirect", origin: origin),
              let url = choosingAccount ? URL(string: login.url.absoluteString + "&prompt=select_account") : login.url
        else { return .failed }
        guard let callback = await consent(url, scheme) else { return .cancelled }
        do {
            try session.onGranted(try await endpoint.exchange(login, callback: callback))
            return .done
        } catch {
            return .failed
        }
    }

    public func signOut() async { await session.signOut() }
}

/// 公開の配信を探す口（F-35）。
public protocol PublicLiveFinder: Sendable {
    func find(_ urlOrId: String) async throws -> PublicLive
}

extension PublicLiveLookup: PublicLiveFinder {}

/// 画面が使うものの全部。アプリの起動時に1回だけ作る。
public struct AppServices: Sendable {
    public var parts: any LiveParts
    public var controller: LiveController
    public var device: any DeviceMonitor
    public var settings: SettingsStore
    public var scenes: SceneRepository
    public var keys: StreamKeyStore
    public var assets: AssetLibrary
    public var history: HistoryStore
    public var remote: RemoteConfigRepository
    public var feedback: FeedbackSender
    public var app: AppInfo
    /// プライバシーポリシーと利用規約。
    public var legal: Legal
    public var storage: LocalStorage
    public var signIn: (any SignIn)?
    public var publicLives: (any PublicLiveFinder)?
    /// リモコン（F-19）。無ければ画面に出さない。
    public var companion: CompanionNetwork?

    public init(
        parts: any LiveParts, controller: LiveController, device: any DeviceMonitor, settings: SettingsStore, scenes: SceneRepository,
        keys: StreamKeyStore, assets: AssetLibrary, history: HistoryStore, remote: RemoteConfigRepository, feedback: FeedbackSender,
        app: AppInfo, legal: Legal, storage: LocalStorage, signIn: (any SignIn)? = nil, publicLives: (any PublicLiveFinder)? = nil,
        companion: CompanionNetwork? = nil
    ) {
        self.parts = parts
        self.controller = controller
        self.device = device
        self.settings = settings
        self.scenes = scenes
        self.keys = keys
        self.assets = assets
        self.history = history
        self.remote = remote
        self.feedback = feedback
        self.app = app
        self.legal = legal
        self.storage = storage
        self.signIn = signIn
        self.publicLives = publicLives
        self.companion = companion
    }
}
