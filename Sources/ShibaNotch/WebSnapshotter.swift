import AppKit
import NotchCore
import os
import WebKit

/// Loads a local page in a web view the user never sees and returns a PNG of it.
///
/// The web view sits in a borderless, fully transparent window at screen-saver level that
/// ignores the mouse. With no window, or one WebKit thinks is covered, the page turns hidden:
/// `requestAnimationFrame` stops and CSS transitions stall, so React pages come out half drawn.
/// The window is ordered in only while a capture runs, and captures run one at a time.
@MainActor
final class WebSnapshotter {
    static let viewportSize = CGSize(width: 1280, height: 800)
    private static let requestTimeout: TimeInterval = 4
    private static let pageCap: Duration = .seconds(5)
    private static let quietPeriod = 500
    /// After the page cap, for a snapshot of a page whose script never yields.
    private static let snapshotGrace: Duration = .seconds(2)
    nonisolated private static let log = Logger(subsystem: "dev.shiba.notch", category: "capture")

    private var window: NSWindow?
    private var lastCapture: Task<Void, Never>?

    func capture(_ url: URL) async throws(WebCaptureError) -> WebCapture {
        let previous = lastCapture
        let task = Task { () -> Result<WebCapture, WebCaptureError> in
            await previous?.value
            do throws(WebCaptureError) {
                return .success(try await self.run(url))
            } catch {
                return .failure(error)
            }
        }
        lastCapture = Task { _ = await task.value }
        return try await task.value.get()
    }

    private func run(_ url: URL) async throws(WebCaptureError) -> WebCapture {
        let started = ContinuousClock.now
        let window = captureWindow()
        let webView = Self.makeWebView()
        window.contentView = webView
        window.orderFrontRegardless()
        let loader = PageLoader(webView: webView)
        // The loader stays the delegate until the snapshot, so a script redirect after load
        // is still kept on loopback. The delegate property is weak; this defer holds it.
        defer {
            webView.stopLoading()
            loader.detach()
            window.contentView = nil
            window.orderOut(nil)
        }
        let load = try await loader.load(
            URLRequest(url: url, timeoutInterval: Self.requestTimeout), cap: Self.pageCap)
        let settled = await waitForQuiet(webView, deadline: started + Self.pageCap)
        let snapshot = await Self.answer(by: started + Self.pageCap + Self.snapshotGrace) { done in
            webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, error in
                done(Self.png(from: image, error: error))
            }
        }
        guard let snapshot else { throw .failed("The page stopped responding") }
        let png = try snapshot.get()
        Self.log.info(
            "Captured port \(url.port ?? 0) in \(started.duration(to: .now))")
        return WebCapture(
            png: png, finalURL: load.finalURL ?? url, statusCode: load.statusCode,
            mimeType: load.mimeType,
            isComplete: load.didFinish && settled && !loader.blockedRedirect)
    }

    private func captureWindow() -> NSWindow {
        if let window { return window }
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.viewportSize),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        self.window = window
        return window
    }

    private static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(
            source: activityScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        return WKWebView(
            frame: CGRect(origin: .zero, size: viewportSize), configuration: configuration)
    }

    /// Network idle alone misses timers and rAF work, so DOM mutations count as activity too.
    private func waitForQuiet(_ webView: WKWebView, deadline: ContinuousClock.Instant) async
        -> Bool
    {
        while ContinuousClock.now < deadline {
            let answer = await Self.answer(by: deadline) { done in
                webView.evaluateJavaScript("window.__shibaQuietFor()") { value, _ in
                    done(value as? Int)
                }
            }
            if let quiet = answer ?? nil, quiet >= Self.quietPeriod { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private static func png(from image: NSImage?, error: (any Error)?)
        -> Result<Data, WebCaptureError>
    {
        guard let image else {
            return .failure(.failed(error?.localizedDescription ?? "The page snapshot failed"))
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cgImage)
                  .representation(using: .png, properties: [:])
        else { return .failure(.failed("The page snapshot could not be encoded as PNG")) }
        return .success(png)
    }

    /// The callback's value, or nil at `deadline`. A script stuck in a loop never answers.
    /// WebKit's completion-handler calls are used, not the async ones: an abandoned async call
    /// would keep the web view, and its WebContent process spinning at 100% CPU, alive.
    private static func answer<T: Sendable>(
        by deadline: ContinuousClock.Instant,
        _ start: (@escaping @MainActor (T) -> Void) -> Void
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let gate = ResumeOnce(continuation)
            start { gate.resume($0) }
            Task {
                try? await Task.sleep(until: deadline)
                gate.resume(nil)
            }
        }
    }

    private static let activityScript = """
    (() => {
      let inFlight = 0;
      let last = performance.now();
      const touch = () => { last = performance.now(); };
      const origTimeout = window.setTimeout;
      window.setTimeout = function (fn, delay, ...rest) {
        if (typeof fn !== 'function' || !(delay <= 2000)) return origTimeout(fn, delay, ...rest);
        inFlight++;
        let done = false;
        const settle = () => { if (!done) { done = true; inFlight--; touch(); } };
        const id = origTimeout(() => { settle(); fn(...rest); }, delay);
        origTimeout(settle, delay + 50);
        return id;
      };
      const origFetch = window.fetch;
      window.fetch = function (...args) {
        inFlight++; touch();
        return origFetch.apply(this, args).finally(() => { inFlight--; touch(); });
      };
      const origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function (...args) {
        inFlight++; touch();
        this.addEventListener('loadend', () => { inFlight--; touch(); }, { once: true });
        return origSend.apply(this, args);
      };
      new MutationObserver(touch).observe(document, {
        subtree: true, childList: true, attributes: true, characterData: true
      });
      window.__shibaQuietFor = () => {
        const images = Array.from(document.images).every((img) => img.complete);
        const fonts = !document.fonts || document.fonts.status === 'loaded';
        if (inFlight > 0 || document.readyState !== 'complete' || !images || !fonts) return 0;
        return Math.round(performance.now() - last);
      };
    })();
    """
}

@MainActor
private final class ResumeOnce<T: Sendable> {
    private var continuation: CheckedContinuation<T?, Never>?

    init(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// A capture: the PNG plus what the header names, the URL after redirects and the status.
struct WebCapture: Sendable {
    let png: Data
    let finalURL: URL
    let statusCode: Int?
    let mimeType: String?
    /// False when the page was still loading or changing at the cap.
    let isComplete: Bool
}

enum WebCaptureError: Error, Equatable {
    case serverNotRunning
    case noResponse
    case failed(String)

    var message: String {
        switch self {
        case .serverNotRunning: "Server not running"
        case .noResponse: "The server did not answer"
        case let .failed(reason): reason
        }
    }
}

/// Bridges one navigation's delegate callbacks to async: the status, the final URL, and
/// whether `didFinish` came before the cap.
@MainActor
private final class PageLoader: NSObject, WKNavigationDelegate {
    struct Result {
        var finalURL: URL?
        var statusCode: Int?
        var mimeType: String?
        var didFinish = false
    }

    private let webView: WKWebView
    private var result = Result()
    private var didCommit = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var failure: WebCaptureError?

    /// The page tried to leave loopback after it had drawn; the shot shows it before that.
    private(set) var blockedRedirect = false

    init(webView: WKWebView) {
        self.webView = webView
    }

    func detach() {
        webView.navigationDelegate = nil
    }

    func load(_ request: URLRequest, cap: Duration) async throws(WebCaptureError) -> Result {
        webView.navigationDelegate = self
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.load(request)
            Task { [weak self] in
                try? await Task.sleep(for: cap)
                self?.resume()
            }
        }
        if let failure { throw failure }
        guard didCommit else { throw .noResponse }
        result.finalURL = webView.url
        return result
    }

    private func resume() {
        continuation?.resume()
        continuation = nil
    }

    /// The page stays on loopback: a redirect to another host (a hosted login, say) fails the
    /// capture with that reason instead of loading a remote site. Subresources still load.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame ?? true,
              let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              !DevServerURL.isLoopback(url)
        else { return .allow }
        if didCommit {
            blockedRedirect = true
        } else {
            failure = .failed("Redirected to a page that is not on localhost")
            resume()
        }
        return .cancel
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame {
            result.statusCode = (navigationResponse.response as? HTTPURLResponse)?.statusCode
            result.mimeType = navigationResponse.response.mimeType
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        didCommit = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        result.didFinish = true
        resume()
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        fail(error)
    }

    func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
        fail(error)
    }

    /// After a commit the page has drawn something, which is still worth capturing.
    private func fail(_ error: any Error) {
        guard !didCommit, failure == nil else { return resume() }
        let code = (error as NSError).code
        switch code {
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
            failure = .serverNotRunning
        case NSURLErrorTimedOut:
            failure = .noResponse
        case NSURLErrorCancelled:
            return
        default:
            failure = .failed(error.localizedDescription)
        }
        resume()
    }
}
