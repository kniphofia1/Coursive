import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    FlutterMethodChannel(name: "coursive/clipboard", binaryMessenger: flutterViewController.engine.binaryMessenger)
      .setMethodCallHandler { call, result in
        guard call.method == "hasClipboardContent" else { result(FlutterMethodNotImplemented); return }
        result(!(NSPasteboard.general.types ?? []).isEmpty)
      }
    registerCovers(flutterViewController.engine.binaryMessenger)
    CanvasLinks.register(flutterViewController.engine.binaryMessenger)
    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}

// Offscreen, ephemeral previews never install the live WidgetBridge.
import WebKit

private final class WidgetCapture: NSObject, WKNavigationDelegate {
  private let view: WKWebView
  private var reply: FlutterResult?

  init(page: String, width: Int, result: @escaping FlutterResult) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    view = WKWebView(frame: NSRect(x: 0, y: 0, width: CGFloat(width), height: 960), configuration: config)
    reply = result
    super.init()
    view.navigationDelegate = self
    view.loadHTMLString(page, baseURL: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.finish(nil) }
  }

  private func finish(_ data: Data?) {
    guard let complete = reply else { return }
    reply = nil
    view.stopLoading()
    view.navigationDelegate = nil
    complete(data.map { FlutterStandardTypedData(bytes: $0) })
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    let url = action.request.url?.absoluteString
    decisionHandler(url == "about:blank" || url == "about:srcdoc" ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
      guard let self, self.reply != nil else { return }
      webView.evaluateJavaScript("document.querySelector('iframe').offsetHeight") { height, _ in
        let h = min(1800, max(96, (height as? NSNumber)?.intValue ?? 960))
        webView.setFrameSize(NSSize(width: webView.bounds.width, height: CGFloat(h)))
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(webView.bounds.width) * 1.5)
        webView.takeSnapshot(with: config) { image, _ in
          guard let tiff = image?.tiffRepresentation, let pixels = NSBitmapImageRep(data: tiff) else {
            self.finish(nil)
            return
          }
          self.finish(pixels.representation(using: .png, properties: [:]))
        }
      }
    }
  }
}

private func registerCovers(_ messenger: FlutterBinaryMessenger) {
  FlutterMethodChannel(name: "coursive/widget-cover", binaryMessenger: messenger).setMethodCallHandler { call, result in
    guard call.method == "capture", let args = call.arguments as? [String: Any],
          let page = args["page"] as? String, let width = args["width"] as? Int,
          (280...1280).contains(width) else { result(nil); return }
    _ = WidgetCapture(page: page, width: width, result: result)
  }
}
