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
  }
}

struct QuickTalkWidget: Widget {
  /// Also in Runner/QuickTalkWidgetBridge.swift, to see whether it is placed.
  static let kind = "QuickTalkWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: QuickTalkTimeline()) { _ in
      QuickTalkView()
    }
    .configurationDisplayName("安心BAN 說話")
    .description("按一下就能用台語說話，也能馬上求救")
    .supportedFamilies([.systemMedium])
    .contentMarginsDisabled()
  }
}

/// Nothing on the widget changes, so it has one entry for ever.
struct QuickTalkTimeline: TimelineProvider {
  struct Entry: TimelineEntry {
    let date: Date
  }

  func placeholder(in context: Context) -> Entry {
    Entry(date: .now)
  }

  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [Entry(date: .now)], policy: .never))
  }
}

struct QuickTalkView: View {
  // The app's colours (lib/app_theme.dart): bone, leaf and coral.
  private static let bone = Color(red: 0xFB / 255, green: 0xFA / 255, blue: 0xF7 / 255)
  private static let leaf = Color(red: 0x29 / 255, green: 0x73 / 255, blue: 0x45 / 255)
  private static let coral = Color(red: 0xE0 / 255, green: 0x58 / 255, blue: 0x3C / 255)

  var body: some View {
    GeometryReader { size in
      let gap = 8.0
      // Speaking is two thirds of the width, help the rest.
      let help = (size.size.width - gap * 3) / 3
      HStack(spacing: gap) {
        Link(destination: QuickTalkLink.listen) {
          VStack(spacing: 6) {
            Image(systemName: "mic.fill")
              .font(.system(size: 36, weight: .semibold))
              .accessibilityHidden(true)
            Text("按一下說話")
              .font(.system(size: 22, weight: .bold))
              .lineLimit(1)
              .minimumScaleFactor(0.6)
          }
          .tile(Self.leaf)
        }
        Link(destination: QuickTalkLink.help) {
          VStack(spacing: 2) {
            Text("SOS")
              .font(.system(size: 24, weight: .heavy))
              .accessibilityHidden(true)
            Text("求救")
              .font(.system(size: 20, weight: .bold))
          }
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .tile(Self.coral)
        }
        .frame(width: help)
      }
      .padding(gap)
    }
    .containerBackground(Self.bone, for: .widget)
  }
}

/// What a tap opens; the app knows them by the "widget" host.
enum QuickTalkLink {
  static let listen = URL(string: "com.anxinban.app://widget/listen")!
  static let help = URL(string: "com.anxinban.app://widget/help")!
}

extension View {
  fileprivate func tile(_ color: Color) -> some View {
    foregroundStyle(.white)
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(color, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }
}
