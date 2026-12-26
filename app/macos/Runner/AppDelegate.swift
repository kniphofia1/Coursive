import Cocoa
import FlutterMacOS

// Launch Services can deliver a URL before Dart has installed its handler.
enum CanvasLinks {
  private static var channel: FlutterMethodChannel?
  private static var pending: [String] = []
  private static var ready = false

  static func register(_ messenger: FlutterBinaryMessenger) {
    let links = FlutterMethodChannel(name: "coursive/links", binaryMessenger: messenger)
    channel = links
    links.setMethodCallHandler { call, result in
      guard call.method == "initial" else { result(FlutterMethodNotImplemented); return }
      ready = true
      let initial = pending
      pending.removeAll()
      result(initial)
    }
  }

  static func receive(_ urls: [URL]) {
    for url in urls where ["coursive-app", "coursive"].contains(url.scheme?.lowercased() ?? "") {
      let link = url.absoluteString
      guard link.utf8.count <= 16384 else { continue }
      if ready { channel?.invokeMethod("open", arguments: link) }
      else if pending.count < 64 { pending.append(link) }
    }
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  override func application(_ application: NSApplication, open urls: [URL]) {
    CanvasLinks.receive(urls)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
