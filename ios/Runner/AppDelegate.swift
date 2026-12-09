import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate,
                        FlutterImplicitEngineDelegate {
  private var channel: FlutterMethodChannel?
  private var dartReady = false
  private var apnsToken = ""
  private var pendingMessage: [String: String]?
  private var pendingTap: [String: String]?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let launched = super.application(
      application,
      didFinishLaunchingWithOptions: launchOptions
    )
    UNUserNotificationCenter.current().delegate = self
    return launched
  }

  func didInitializeImplicitFlutterEngine(
    _ engineBridge: FlutterImplicitEngineBridge
  ) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "clearcut/apns",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(
          code: "unavailable",
          message: "The iOS notification bridge is unavailable.",
          details: nil
        ))
        return
      }
      switch call.method {
      case "ready":
        self.dartReady = true
        if !self.apnsToken.isEmpty {
          channel.invokeMethod("token", arguments: self.apnsToken)
        }
        if let message = self.pendingMessage {
          channel.invokeMethod("message", arguments: message)
          self.pendingMessage = nil
        }
        if let tap = self.pendingTap {
          channel.invokeMethod("tap", arguments: tap)
          self.pendingTap = nil
        }
        result(nil)
      case "requestPermission":
        self.requestPermission(result)
      case "register":
        UIApplication.shared.registerForRemoteNotifications()
        result(nil)
      case "getToken":
        result(self.apnsToken)
      case "environment":
        result(self.apnsEnvironment)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    UNUserNotificationCenter.current().delegate = self
  }

  private var apnsEnvironment: String {
    #if DEBUG
    return "sandbox"
    #else
    return "production"
    #endif
  }

  private func requestPermission(_ result: @escaping FlutterResult) {
    UNUserNotificationCenter.current().requestAuthorization(
      options: [.alert, .sound, .badge]
    ) { [weak self] granted, error in
      DispatchQueue.main.async {
        if granted {
          UIApplication.shared.registerForRemoteNotifications()
        }
        if let error {
          print("APNs permission error: \(error.localizedDescription)")
        }
        result(granted)
      }
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    apnsToken = token
    if dartReady, let channel {
      channel.invokeMethod("token", arguments: token)
    }
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    if dartReady, let channel {
      channel.invokeMethod(
        "tokenError",
        arguments: error.localizedDescription
      )
    }
    print("APNs registration failed: \(error.localizedDescription)")
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    forward(notification.request.content.userInfo, as: "message")
    completionHandler([.banner, .list, .sound])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      forward(response.notification.request.content.userInfo, as: "tap")
    }
    completionHandler()
  }

  private func forward(_ userInfo: [AnyHashable: Any], as method: String) {
    var data: [String: String] = [:]
    for (key, value) in userInfo {
      guard let key = key as? String, key != "aps" else { continue }
      if let text = value as? String {
        data[key] = text
      } else if let number = value as? NSNumber {
        data[key] = number.stringValue
      }
    }
    guard !data.isEmpty else { return }
    if dartReady, let channel {
      channel.invokeMethod(method, arguments: data)
    } else if method == "message" {
      pendingMessage = data
    } else {
      pendingTap = data
    }
  }
}
