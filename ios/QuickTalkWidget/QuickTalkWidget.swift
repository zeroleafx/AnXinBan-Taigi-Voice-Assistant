import SwiftUI
import WidgetKit

// The home-screen widget (快速小工具), as on Android
// (android/…/QuickTalkWidget.kt): a large button that opens the app
// listening, and one for help. iOS cannot add it for the person, so the app
// only tells them how (lib/home_screen_widget.dart). The app reads the taps
// in Runner/QuickTalkWidgetBridge.swift.

@main
struct QuickTalkWidgetBundle: WidgetBundle {
  var body: some Widget {
    QuickTalkWidget()
    ReminderTalkWidget()
    IconTalkWidget()
  }
}

struct QuickTalkWidget: Widget {
  /// Also in Runner/QuickTalkWidgetBridge.swift, to see whether it is placed.
  static let kind = "QuickTalkWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: QuickTalkTimeline()) { entry in
      Image(systemName: entry.elders == nil ? "mic.fill" : "person.2.fill")
        .font(.system(size: 34, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 70, height: 70)
        .background(Color(red: 0.16, green: 0.45, blue: 0.27), in: Circle())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(entry.elders == nil ? "按一下說話" : "家人設定")
        .overlay(alignment: .bottom) {
          if entry.elders != nil { Text("家人設定").font(.caption.bold()).padding(.bottom, 12) }
        }
        .widgetURL(entry.elders == nil ? QuickTalkLink.listen : QuickTalkLink.family("dashboard"))
        .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("安心BAN 說話")
    .description("按一下就能用台語說話")
    .supportedFamilies([.systemSmall])
    .contentMarginsDisabled()
  }
}

/// The app requests a new timeline after syncing the shared reminder.
struct QuickTalkTimeline: TimelineProvider {
  var includesReminder = false
  struct Entry: TimelineEntry {
    let date: Date
    var reminder: String? = nil
    var elders: [[String: String]]? = nil
  }

  func placeholder(in context: Context) -> Entry {
    Entry(date: .now)
  }

  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(currentEntry())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [currentEntry()], policy: .never))
  }

  private func currentEntry() -> Entry {
    let reminder = includesReminder
      ? UserDefaults(suiteName: "group.com.example.anXinBan.widgets")?.string(forKey: "reminder")
      : nil
    let elders = UserDefaults(suiteName: "group.com.example.anXinBan.widgets")?
      .array(forKey: "familyElders") as? [[String: String]]
    return Entry(date: .now, reminder: reminder, elders: elders)
  }
}

struct QuickTalkView: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetRenderingMode) private var rendering

  private var dark: Bool { scheme == .dark }
  private var fullColor: Bool { rendering == .fullColor }
  private var leaf: Color { Color(red: 0.16, green: 0.45, blue: 0.27) }
  private var helpSurface: Color {
    if !fullColor { return .primary.opacity(0.12) }
    return Color(red: 0.98, green: 0.90, blue: 0.87)
  }

  var body: some View {
    GeometryReader { size in
      HStack(spacing: 12) {
        Link(destination: QuickTalkLink.listen) {
          VStack(spacing: 6) {
            Image(systemName: "mic.fill")
              .font(.system(size: 28, weight: .semibold))
              .foregroundStyle(fullColor ? Color.white : Color.primary)
              .frame(width: 54, height: 54)
              .background {
                Circle().fill(fullColor ? leaf : Color.primary.opacity(0.20))
                  .widgetAccentable()
              }
              .accessibilityHidden(true)
            Text("按一下說話")
              .font(.title3.bold())
              .foregroundStyle(fullColor && !dark ? leaf : Color.primary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Rectangle())
        }
        .accessibilityLabel("按一下說話")
        Link(destination: QuickTalkLink.help) {
          VStack(spacing: 2) {
            Image(systemName: "phone.fill").font(.subheadline.bold()).accessibilityHidden(true)
            Text("求助").font(.title2.bold())
          }
          .foregroundStyle(fullColor ? Color(red: 0.56, green: 0.18, blue: 0.13) : Color.primary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(helpSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .contentShape(Rectangle())
        }
        .accessibilityLabel("求助")
        .frame(width: (size.size.width - 36) / 3)
      }
      .padding(12)
    }
  }
}

/// What a tap opens; the app knows them by the "widget" host.
enum QuickTalkLink {
  static let listen = URL(string: "com.anxinban.app://widget/listen")!
  static func family(_ target: String) -> URL { URL(string: "com.anxinban.app://widget/family/" + target)! }
  static let help = URL(string: "com.anxinban.app://widget/help")!
}

private struct ReminderTalkWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ReminderTalkWidget", provider: QuickTalkTimeline(includesReminder: true)) { entry in
      VStack(alignment: .leading, spacing: 0) {
        if let elders = entry.elders {
          Link("家人設定", destination: QuickTalkLink.family("dashboard"))
            .font(.headline)
          HStack(spacing: 8) {
            if elders.isEmpty {
              familyTile("連結長輩", symbol: "person.badge.plus", target: "pair")
            }
            ForEach(elders, id: \.self) { elder in
              if let id = elder["id"], let name = elder["name"] {
                familyTile(name, symbol: "person.crop.circle", target: id)
                  .privacySensitive()
              }
            }
          }
          .padding(.top, 8)
        } else {
          if let reminder = entry.reminder {
            Label(reminder, systemImage: "bell")
              .font(.headline)
              .lineLimit(1)
              .privacySensitive()
              .padding(.horizontal, 12)
              .padding(.top, 10)
          }
          QuickTalkView()
        }
      }
      .padding(entry.elders == nil ? 0 : 12)
      .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("安心BAN 提醒與說話")
    .description("上方顯示家人設定的第一則提醒，下方可以說話或求助")
    .supportedFamilies([.systemMedium])
    .contentMarginsDisabled()
  }

  private func familyTile(_ title: String, symbol: String, target: String) -> some View {
    Link(destination: QuickTalkLink.family(target)) {
      VStack(spacing: 6) {
        Image(systemName: symbol).font(.title2).accessibilityHidden(true)
        Text(title).font(.subheadline.bold()).lineLimit(1)
      }
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
  }
}

/// The microphone and SOS as large pictures, without words. VoiceOver still
/// reads 按一下說話 and 求助.
private struct IconTalkWidget: Widget {
  /// Also in Runner/QuickTalkWidgetBridge.swift, to see whether it is placed.
  static let kind = "IconTalkWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: QuickTalkTimeline()) { entry in
      Group {
        if entry.elders == nil {
          QuickTalkIconsView()
        } else {
          // Family members have no microphone here, as on the small widget.
          Link(destination: QuickTalkLink.family("dashboard")) {
            Label("家人設定", systemImage: "person.2.fill")
              .font(.title2.bold())
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
      .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("安心BAN 麥克風與求助")
    .description("大按鈕，點一下就能說話或開啟求助選單")
    .supportedFamilies([.systemMedium])
    .contentMarginsDisabled()
  }
}

struct QuickTalkIconsView: View {
  @Environment(\.widgetRenderingMode) private var rendering

  private var fullColor: Bool { rendering == .fullColor }
  private var leaf: Color { Color(red: 0.16, green: 0.45, blue: 0.27) }

  var body: some View {
    GeometryReader { size in
      HStack(spacing: 12) {
        Link(destination: QuickTalkLink.listen) {
          Image(systemName: "mic.fill")
            .font(.system(size: 46, weight: .semibold))
            .foregroundStyle(fullColor ? Color.white : Color.primary)
            .frame(width: 88, height: 88)
            .background {
              Circle().fill(fullColor ? leaf : Color.primary.opacity(0.20))
                .widgetAccentable()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("按一下說話")
        Link(destination: QuickTalkLink.help) {
          Text("求助")
            .font(.system(size: 40, weight: .black))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(fullColor ? Color(red: 0.56, green: 0.18, blue: 0.13) : Color.primary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
              fullColor ? Color(red: 0.98, green: 0.90, blue: 0.87) : Color.primary.opacity(0.12),
              in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("求助")
        .frame(width: (size.size.width - 36) / 3)
      }
      .padding(12)
    }
  }
}
