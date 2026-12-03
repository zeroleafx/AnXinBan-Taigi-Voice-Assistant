import Flutter
import UIKit
import WidgetKit

/// The app's side of the home-screen widget (QuickTalkWidget/), on the
/// "anxinban/home_widget" channel that Android also answers
/// (lib/home_screen_widget.dart).
///
/// iOS cannot add a widget for the person, so "canPin" is false and the app
/// tells them how. It does not say when a widget is taken off either: the app
/// looks each time it asks, and remembers that it saw one.
final class QuickTalkWidgetBridge: NSObject, FlutterSceneLifeCycleDelegate {
  /// QuickTalkWidget.kind in QuickTalkWidget/QuickTalkWidget.swift.
  private static let kind = "QuickTalkWidget"
  private static let seenKey = "quick_talk_widget.seen"
  private static let removedKey = "quick_talk_widget.removed"

  private let channel: FlutterMethodChannel
  private var tap: String?
  private var tapAt = Date.distantPast

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "anxinban/home_widget", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else { return reply(nil) }
      switch call.method {
      case "setFamilyWidget":
        if #available(iOS 17, *), let defaults = UserDefaults(suiteName: "group.com.example.anXinBan.widgets") {
          let elders = call.arguments as? [[String: String]]
          if defaults.array(forKey: "familyElders") as? [[String: String]] != elders {
            defaults.set(elders, forKey: "familyElders")
            WidgetCenter.shared.reloadAllTimelines()
          }
        }
        reply(nil)
      case "peekFamilyTap", "takeFamilyTap":
        let target = self.widgetTap(take: false)
        guard let target, target.hasPrefix("family:") else { return reply(nil) }
        if call.method == "takeFamilyTap" { _ = self.widgetTap(take: true) }
        reply(String(target.dropFirst("family:".count)))
      case "setReminder":
        if #available(iOS 17, *), let defaults = UserDefaults(suiteName: "group.com.example.anXinBan.widgets") {
          let value = call.arguments as? String
          if defaults.string(forKey: "reminder") != value {
            defaults.set(value, forKey: "reminder")
            WidgetCenter.shared.reloadTimelines(ofKind: "ReminderTalkWidget")
          }
        }
        reply(nil)
      case "status": self.status(reply)
      case "requestPin": reply(false)
      case "forgetRemoval":
        UserDefaults.standard.set(false, forKey: Self.removedKey)
        reply(nil)
      case "hasTap": reply(self.widgetTap(take: false) != nil)
      case "takeTap": reply(self.widgetTap(take: true))
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }

  private func status(_ reply: @escaping FlutterResult) {
    // The widget needs iOS 17 (QuickTalkWidgetExtension's deployment target).
    guard #available(iOS 17, *) else { return reply(["supported": false]) }
    WidgetCenter.shared.getCurrentConfigurations { result in
      DispatchQueue.main.async {
        // Unknown, so not offered rather than offered wrongly.
        guard case .success(let widgets) = result else { return reply(["supported": false]) }
        let placed = widgets.contains { [Self.kind, "ReminderTalkWidget", "IconTalkWidget"].contains($0.kind) }
        let defaults = UserDefaults.standard
        if placed {
          defaults.set(true, forKey: Self.seenKey)
          defaults.set(false, forKey: Self.removedKey)
        } else if defaults.bool(forKey: Self.seenKey) {
          defaults.set(false, forKey: Self.seenKey)
          defaults.set(true, forKey: Self.removedKey)
        }
        reply([
          "supported": true,
          "canPin": false,
          "placed": placed,
          "removed": defaults.bool(forKey: Self.removedKey),
        ])
      }
    }
  }

  /// "listen" or "help" for a tap in the last minute, as on Android.
  private func widgetTap(take: Bool) -> String? {
    let tap = Date().timeIntervalSince(tapAt) < 60 ? self.tap : nil
    if take { self.tap = nil }
    return tap
  }

  /// Notes a tap on the widget among [contexts]; false when none is one.
  private func noteTap(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let taps = contexts.compactMap { context -> String? in
      let url = context.url
      guard url.scheme == "com.anxinban.app", url.host == "widget" else { return nil }
      if url.path.hasPrefix("/family/") {
        return "family:" + String(url.path.dropFirst("/family/".count))
      }
      return ["listen", "help"].first { url.path == "/\($0)" }
    }
    guard let last = taps.last else { return false }
    tap = last
    tapAt = Date()
    return true
  }

  // Opened from the widget.
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    noteTap(connectionOptions?.urlContexts ?? [])
  }

  // Brought back by the widget.
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    guard noteTap(URLContexts) else { return false }
    channel.invokeMethod("tapped", arguments: nil)
    return true
  }
}
