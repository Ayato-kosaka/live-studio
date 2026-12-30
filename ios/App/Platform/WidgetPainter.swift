import LiveApp
import LiveCore
import LiveMediaCore
import UIKit
import WebKit

/// ブラウザウィジェット（F-07）を動かし、その絵を映像に渡す。置いていないあいだは、ページも時計も持たない。
///
/// 知らないページを開くので、アプリの機能につながる橋渡しも、端末のファイル・位置・カメラも渡さない。
/// アプリが裏に回ると OS がページを止めるので、そのあいだは最後の絵のままになる。
@MainActor
final class WidgetPainter {
    private let engine: any LiveEngine
    private var running: [WidgetPage: RunningPage] = [:]

    init(engine: any LiveEngine) { self.engine = engine }

    /// 取り消すまで続ける。`fps` は、熱に合わせて自動で下がる上限。
    func run(_ controller: LiveController) async {
        let (changes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let watching = [
            Task { for await _ in controller.pictured.values() { wake.yield() } },
            Task { for await _ in controller.status.values() { wake.yield() } },
        ]
        defer {
            for task in watching { task.cancel() }
            for page in running.values { page.close() }
            running = [:]
        }
        var last: WidgetPlan?
        for await _ in changes {
            let fps = controller.status.value.quality?.widgetFps ?? QualityConfig.maxWidgetFps
            let plan = WidgetPlan(scene: controller.pictured.value.scene, qualityFps: fps)
            guard plan != last else { continue }
            last = plan
            show(plan)
        }
    }

    private func show(_ plan: WidgetPlan) {
        for (page, web) in running where plan.pages[page] == nil {
            web.close()
            running[page] = nil
        }
        for (page, target) in plan.pages {
            if let web = running[page] {
                web.target = target
            } else {
                running[page] = RunningPage(page, target, engine)
            }
        }
    }
}

/// 開いているページ1つ。
@MainActor
private final class RunningPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    var target: WidgetPlan.Target {
        didSet {
            // 貼り付けを足した・大きくしたときは、ページが動いていなくても渡し直す。
            if target.layerIds != oldValue.layerIds || target.pictureWidth != oldValue.pictureWidth { shown = nil }
        }
    }

    private let page: WidgetPage
    private let engine: any LiveEngine
    private let web: WKWebView
    private var retryMs = 5_000
    private var loaded = false
    private var shown: Data?
    private var reload: Task<Void, Never>?
    private var painting: Task<Void, Never>?

    init(_ page: WidgetPage, _ target: WidgetPlan.Target, _ engine: any LiveEngine) {
        self.page = page
        self.target = target
        self.engine = engine
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: page.width, height: page.height), configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        attach()
        load()
        painting = Task { [weak self] in
            var pace = WidgetPace()
            while !Task.isCancelled {
                guard let self else { return }
                let fps = self.target.fps
                let wait = fps > 0 ? pace.next(changed: await self.paint(), fps: fps) : 500
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
            }
        }
    }

    func close() {
        painting?.cancel()
        reload?.cancel()
        web.stopLoading()
        web.removeFromSuperview()
        for id in target.layerIds { engine.setPicture(nil, forLayer: id) }
    }

    /// 画面に付いていないページは、OS が動きを止める。いちばん後ろに置き、上の画面で隠す。
    private func attach() {
        guard web.window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: { $0.rootViewController != nil }) else { return }
        window.insertSubview(web, at: 0)
    }

    private func load() {
        guard let url = URL(string: page.url), url.scheme == "https" else { return }
        web.load(URLRequest(url: url))
    }

    /// 前と違う絵を渡したら true。
    private func paint() async -> Bool {
        attach()
        guard loaded, web.window != nil else { return false }
        let setting = WKSnapshotConfiguration()
        setting.afterScreenUpdates = false
        setting.snapshotWidth = NSNumber(value: Double(target.pictureWidth) / web.traitCollection.displayScale)
        guard let image = try? await web.takeSnapshot(configuration: setting).cgImage, !Task.isCancelled,
              let picture = Self.picture(image), picture.bgra != shown
        else { return false }
        shown = picture.bgra
        for id in target.layerIds { engine.setPicture(picture, forLayer: id) }
        return true
    }

    private static func picture(_ image: CGImage) -> LayerPicture? {
        let (width, height) = (image.width, image.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = context.data else { return nil }
        return try? LayerPicture(width: width, height: height, bgra: Data(bytes: bytes, count: width * height * 4))
    }

    // MARK: 読み込み

    /// https の外へは行かせない。アプリを起動するリンクも開かない。
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["https", "about", "blob", "data"].contains(action.request.url?.scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, let status = (response.response as? HTTPURLResponse)?.statusCode, status >= 400 else { return .allow }
        retryLater()
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        retryMs = 5_000
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { retryLater() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { retryLater() }

    /// 長い配信の途中で、ページの側が落ちることがある。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        retryLater()
    }

    private func retryLater() {
        guard reload == nil else { return }
        let wait = retryMs
        retryMs = min(retryMs * 2, 60_000)
        reload = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            self?.reload = nil
            self?.load()
        }
    }

    // MARK: 頼まれても応えない

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {}
}
