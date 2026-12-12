import SwiftUI
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// Answers the page's `window.sysmon.static()` and `window.sysmon.live()` calls with real device data.
final class SysmonBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        switch message.body as? String {
        case "static": replyHandler(SystemInfo.shared.staticInfo(), nil)
        case "live": replyHandler(SystemInfo.shared.live(), nil)
        default: replyHandler(nil, "unknown request")
        }
    }
}

func makeWebView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.userContentController.addScriptMessageHandler(SysmonBridge(), contentWorld: .page, name: "sysmon")
    let js = """
    window.sysmon = {
      static: () => window.webkit.messageHandlers.sysmon.postMessage('static'),
      live: () => window.webkit.messageHandlers.sysmon.postMessage('live')
    };
    """
    config.userContentController.addUserScript(
        WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))

    let web = WKWebView(frame: .zero, configuration: config)
    #if os(iOS)
    web.scrollView.isScrollEnabled = false
    web.scrollView.contentInsetAdjustmentBehavior = .never
    web.isOpaque = false
    web.backgroundColor = UIColor(red: 0.075, green: 0.067, blue: 0.082, alpha: 1)
    #endif
    if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    return web
}

#if os(macOS)
struct WebContainer: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
struct WebContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
