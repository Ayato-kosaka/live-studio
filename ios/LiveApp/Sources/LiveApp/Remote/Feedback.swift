import Foundation
import LiveCore

public enum FeedbackKind: String, Codable, Sendable, CaseIterable {
    case request = "REQUEST"
    case problem = "PROBLEM"
    case other = "OTHER"

    public var label: String {
        switch self {
        case .request: "要望"
        case .problem: "不具合"
        case .other: "そのほか"
        }
    }
}

/// 送る中身の全部。画面に出したもの以外は付けない（ウィジェットの URL・配信キー・コメントを入れない）。
public struct Feedback: Codable, Equatable, Sendable {
    public static let maxLength = 2_000

    public let kind: FeedbackKind
    public let text: String
    public let appVersion: String
    /// 付けないと選んだら nil。
    public let device: String?

    public init(kind: FeedbackKind, text: String, appVersion: String, device: String?) {
        self.kind = kind
        self.text = text
        self.appVersion = appVersion
        self.device = device
    }

    public var asText: String {
        "【\(kind.label)】\n\(text)\n\n版 \(appVersion)" + (device.map { " / \($0)" } ?? "")
    }
}

/// 要望の送り先（F-15）。`url` が空の版では、共有シートで利用者の選んだアプリに渡す。
public struct FeedbackSender: Sendable {
    private let url: String
    private let transport: any HTTPTransport

    public init(url: String, transport: any HTTPTransport) {
        self.url = url
        self.transport = transport
    }

    public var sendsDirectly: Bool { !url.isEmpty }

    /// 送れたら true。
    public func send(_ feedback: Feedback) async -> Bool {
        guard url.hasPrefix("https://"), let body = try? LiveCasterJSON.encode(feedback),
              let response = try? await transport.open(HTTPRequest(method: .post, url: url, body: body))
        else { return false }
        _ = try? await response.data(maxBytes: 64 * 1024)
        return (200...299).contains(response.status)
    }
}
