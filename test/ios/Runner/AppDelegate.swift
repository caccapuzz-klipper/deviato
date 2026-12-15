import Flutter
import UIKit
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

@main
@objc final class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UNUserNotificationCenterDelegate {
  private static let appGroupId = "group.it.caccapuzz.deviato"
  private static let widgetPayloadKey = "deviato_favorite_stop_v1"
  private static let channelName = "it.caccapuzz.deviato/widget"
  private static let guidanceChannelName = "it.caccapuzz.deviato/guidance_notification"
  private static let guidanceNotificationId = "deviato_active_guidance"
  private static let guidanceCategoryId = "DEVIATO_GUIDANCE"
  private static let actionNextId = "GUIDANCE_NEXT"
  private static let actionStopId = "GUIDANCE_STOP"

  private var widgetChannel: FlutterMethodChannel?
  private var guidanceChannel: FlutterMethodChannel?
  private var pendingDeepLink: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    configureGuidanceNotifications()
    if let url = launchOptions?[.url] as? URL, url.scheme == "deviato" {
      pendingDeepLink = url.absoluteString
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func configureGuidanceNotifications() {
    let center = UNUserNotificationCenter.current()
    center.delegate = self

    let nextAction = UNNotificationAction(
      identifier: AppDelegate.actionNextId,
      title: "Tappa successiva ›",
      options: []
    )
    let stopAction = UNNotificationAction(
      identifier: AppDelegate.actionStopId,
      title: "Termina guida",
      options: [.destructive]
    )
    let category = UNNotificationCategory(
      identifier: AppDelegate.guidanceCategoryId,
      actions: [nextAction, stopAction],
      intentIdentifiers: [],
      options: []
    )
    center.setNotificationCategories([category])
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

    if let guidanceRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviatoGuidanceNotificationBridge") {
      let gChannel = FlutterMethodChannel(
        name: AppDelegate.guidanceChannelName,
        binaryMessenger: guidanceRegistrar.messenger()
      )
      gChannel.setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "updateGuidanceNotification":
          guard let args = call.arguments as? [String: Any],
                let title = args["title"] as? String,
                let body = args["body"] as? String else {
            result(
              FlutterError(
                code: "INVALID_ARGS",
                message: "Missing title or body",
                details: nil
              )
            )
            return
          }
          self?.postGuidanceNotification(title: title, body: body)
          result(nil)
        case "cancelGuidanceNotification":
          let center = UNUserNotificationCenter.current()
          center.removePendingNotificationRequests(withIdentifiers: [AppDelegate.guidanceNotificationId])
          center.removeDeliveredNotifications(withIdentifiers: [AppDelegate.guidanceNotificationId])
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
      self.guidanceChannel = gChannel
    }
  }

  private func postGuidanceNotification(title: String, body: String) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      guard granted else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.categoryIdentifier = AppDelegate.guidanceCategoryId
      content.interruptionLevel = .timeSensitive

      let request = UNNotificationRequest(
        identifier: AppDelegate.guidanceNotificationId,
        content: content,
        trigger: nil
      )
      center.add(request)
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    switch response.actionIdentifier {
    case AppDelegate.actionNextId:
      guidanceChannel?.invokeMethod("onNotificationAction", arguments: "next")
    case AppDelegate.actionStopId:
      guidanceChannel?.invokeMethod("onNotificationAction", arguments: "stop")
    case UNNotificationDefaultActionIdentifier:
      guidanceChannel?.invokeMethod("onNotificationAction", arguments: "open")
    default:
      break
    }
    completionHandler()
  }
}
