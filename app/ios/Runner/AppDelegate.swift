import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var daemon: EmbeddedDaemon?
  private var speech: OfflineSpeech?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    daemon = EmbeddedDaemon(messenger: engineBridge.applicationRegistrar.messenger())
    speech = OfflineSpeech(messenger: engineBridge.applicationRegistrar.messenger())
  }
}

private final class OfflineSpeech: NSObject, AVSpeechSynthesizerDelegate {
  private let voice = AVSpeechSynthesizer()
  private var pending: FlutterResult?
  private var current: AVSpeechUtterance?

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    voice.delegate = self
    FlutterMethodChannel(name: "coursive/speech", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, reply in
        guard let self, call.method == "speak", let args = call.arguments as? [String: Any],
              let text = args["text"] as? String, !text.isEmpty, text.count <= 500 else {
          reply(false)
          return
        }
        let tag = args["language"] as? String ?? ""
        let lang = tag.isEmpty ? AVSpeechSynthesisVoice.currentLanguageCode() : tag
        let installed = AVSpeechSynthesisVoice.speechVoices()
        guard let local = installed.first(where: { $0.language == lang })
          ?? installed.first(where: { $0.language.split(separator: "-").first == lang.split(separator: "-").first }) else {
          reply(false)
          return
        }
        self.current = nil
        self.voice.stopSpeaking(at: .immediate)
        self.pending?(false)
        let phrase = AVSpeechUtterance(string: text)
        phrase.voice = local
        self.current = phrase
        self.pending = reply
        self.voice.speak(phrase)
      }
  }

  private func settle(_ phrase: AVSpeechUtterance, _ ok: Bool) {
    guard phrase === current else { return }
    current = nil
    pending?(ok)
    pending = nil
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    settle(utterance, true)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    settle(utterance, false)
  }
}
