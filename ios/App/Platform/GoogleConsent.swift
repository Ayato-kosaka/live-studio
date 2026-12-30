import AuthenticationServices
import Synchronization
import UIKit

/// Google の同意の画面を、OS のブラウザで開く。アプリの中の WebView は、Google が断る。
@MainActor
final class GoogleConsent: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleConsent()

    private var session: ASWebAuthenticationSession?

    func ask(_ url: URL, callbackScheme: String) async -> URL? {
        // 二重に押されたら、前の画面を閉じる。
        session?.cancel()
        return await withCheckedContinuation { done in
            let answer = Once(done)
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) { @Sendable url, _ in answer.give(url) }
            session.presentationContextProvider = self
            self.session = session
            // 始められないと、終わりの知らせが来ないことがある。待ち続けない。
            if !session.start() { answer.give(nil) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }
}

/// 答えを1回だけ返す。
private final class Once: Sendable {
    private let waiting: Mutex<CheckedContinuation<URL?, Never>?>

    init(_ waiting: CheckedContinuation<URL?, Never>) { self.waiting = Mutex(waiting) }

    func give(_ url: URL?) {
        waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }?.resume(returning: url)
    }
}
