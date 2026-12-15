import Flutter
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif

@main
@objc final class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let appGroupId = "group.it.caccapuzz.deviato"
  private static let widgetPayloadKey = "deviato_favorite_stop_v1"
  private static let channelName = "it.caccapuzz.deviato/widget"

  private var widgetChannel: FlutterMethodChannel?
  private var pendingDeepLink: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let url = launchOptions?[.url] as? URL, url.scheme == "deviato" {
      pendingDeepLink = url.absoluteString
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleIncomingUrl(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  @discardableResult
  func handleIncomingUrl(_ url: URL) -> Bool {
    guard url.scheme == "deviato" else { return false }
    let raw = url.absoluteString
    if let channel = widgetChannel {
      channel.invokeMethod("onDeepLink", arguments: raw)
    } else {
      pendingDeepLink = raw
    }
    return true
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviatoWidgetBridge") {
      let channel = FlutterMethodChannel(
        name: AppDelegate.channelName,
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "syncFavoriteStop":
          guard let args = call.arguments as? [String: Any],
                let json = args["json"] as? String else {
            result(
              FlutterError(
                code: "INVALID_ARGS",
                message: "Missing json payload",
                details: nil
              )
            )
            return
          }
          let defaults = UserDefaults(suiteName: AppDelegate.appGroupId)
          defaults?.set(json, forKey: AppDelegate.widgetPayloadKey)
          #if canImport(WidgetKit)
          if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
          }
          #endif
          result(nil)
        case "clearFavoriteStop":
          let defaults = UserDefaults(suiteName: AppDelegate.appGroupId)
          defaults?.removeObject(forKey: AppDelegate.widgetPayloadKey)
          #if canImport(WidgetKit)
          if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
          }
          #endif
          result(nil)
        case "getInitialLink":
          let link = self?.pendingDeepLink
          self?.pendingDeepLink = nil
          result(link)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
      self.widgetChannel = channel
    }
  }
}
