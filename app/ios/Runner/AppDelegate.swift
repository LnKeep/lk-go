import Flutter
import UIKit

/// Hands machine-profile links (universal links and the linekeeper://
/// scheme) from the scene delegate to Dart. The last link is kept for
/// the cold-start case, where Dart asks for it once it is up.
enum ImportLinkBridge {
  static var pending: String?
  static var channel: FlutterMethodChannel?

  static func deliver(_ url: URL) {
    pending = url.absoluteString
    channel?.invokeMethod("link", arguments: url.absoluteString)
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ImportLinkBridge")
    else { return }
    let channel = FlutterMethodChannel(
      name: "linekeeper/import_link", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getInitialLink":
        result(ImportLinkBridge.pending)
        ImportLinkBridge.pending = nil
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    ImportLinkBridge.channel = channel
  }
}
