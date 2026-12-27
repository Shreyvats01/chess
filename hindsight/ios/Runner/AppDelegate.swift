import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Reminders of the plan, set on the phone itself.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HindsightIncomingPgn") {
      IncomingPgnPlugin.register(with: registrar)
    }
  }
}

/// Forwards .pgn files opened with the app ("Open in Hindsight" from Files,
/// Mail or the share sheet) to Dart over `dev.hindsight/incoming`.
///
/// - `initialPgn` (Dart -> native): the PGN the app was launched with, once.
/// - `pgn` (native -> Dart): a file opened while the app is running.
class IncomingPgnPlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel
  private var pendingPgn: String?
  private var dartReady = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "dev.hindsight/incoming", binaryMessenger: registrar.messenger())
    let instance = IncomingPgnPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addApplicationDelegate(instance)
    if #available(iOS 13.0, *) {
      registrar.addSceneDelegate(instance)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "initialPgn":
      dartReady = true
      result(pendingPgn)
      pendingPgn = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Scene life cycle (the app uses UIScene).

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let url = connectionOptions?.urlContexts.first?.url else { return false }
    return deliver(url)
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    guard let url = URLContexts.first?.url else { return false }
    return deliver(url)
  }

  // MARK: Application delegate fallback (pre-scene launch paths).

  func application(
    _ application: UIApplication, open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    return deliver(url)
  }

  private func deliver(_ url: URL) -> Bool {
    guard url.isFileURL, let text = IncomingPgnPlugin.read(url) else { return false }
    if dartReady {
      channel.invokeMethod("pgn", arguments: text)
    } else {
      pendingPgn = text
    }
    return true
  }

  private static func read(_ url: URL) -> String? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let data = try? Data(contentsOf: url), data.count <= 8 * 1024 * 1024 else { return nil }
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
  }
}
