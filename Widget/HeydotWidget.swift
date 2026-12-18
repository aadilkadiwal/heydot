import HeydotCore
import SwiftUI
import WidgetKit

// The desktop widget: usage bars and what each session is doing. It reads widget.json, which the app
// rewrites whenever something changes and then asks WidgetKit to reload. Tapping it opens the menu.

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct Provider: TimelineProvider {
    /// The real home folder: inside the sandbox, NSHomeDirectory() is the widget's own container.
    static var file: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".claude/heydot/\(WidgetSnapshot.fileName)")
    }

    static let sample = WidgetSnapshot(fiveHour: 62, weekly: 18, resetsAt: Date().addingTimeInterval(5400), sessions: [
        .init(name: "shop-api", state: .waiting, detail: "Wants to run npm run migrate"),
        .init(name: "handbook", state: .working, detail: "Edit: docs/setup.md"),
        .init(name: "storefront", state: .idle, detail: "Idle"),
    ])

    func placeholder(in context: Context) -> Entry { Entry(date: Date(), snapshot: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snapshot: context.isPreview ? Self.sample : WidgetSnapshot.load(Self.file)))
    }

    // The app reloads the widget on every change; the 15-minute refresh only catches a stale file.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: Date(), snapshot: WidgetSnapshot.load(Self.file))], policy: .after(Date().addingTimeInterval(900))))
    }
}

enum Ink {
    static let waiting = Color(red: 0.80, green: 0.384, blue: 0.0)
    static let working = Color(red: 0.0, green: 0.478, blue: 1.0)
    static let risky = Color(red: 0.878, green: 0.161, blue: 0.122)
    static func bar(_ pct: Double) -> Color { pct >= 99.5 ? risky : pct >= 80 ? waiting : .gray }
}

struct UsageBar: View {
    let label: String
    let percent: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(percent.map { "\(Int($0.rounded()))%" } ?? "–").fontWeight(.semibold).monospacedDigit()
            }
            .font(.caption)
            GeometryReader { g in
                Capsule().fill(Color.primary.opacity(0.12))
                    .overlay(alignment: .leading) { Capsule().fill(Ink.bar(percent ?? 0)).frame(width: max(4, g.size.width * min(percent ?? 0, 100) / 100)) }
            }
            .frame(height: 5)
        }
    }
}

struct StateDot: View {
    let state: WidgetSnapshot.Session.State
    var body: some View {
        switch state {
        case .working: Circle().fill(Ink.working).frame(width: 8, height: 8)
        case .waiting: Circle().fill(Ink.waiting).frame(width: 8, height: 8).overlay(Circle().stroke(Ink.waiting, lineWidth: 1).padding(-2))
        case .idle: Circle().strokeBorder(Color.secondary, lineWidth: 1.5).frame(width: 8, height: 8)
        }
    }
}

struct SessionsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        Group {
            if let s = entry.snapshot {
                if family == .systemSmall { small(s) } else { medium(s) }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Heydot").font(.headline)
                    Text("Open Heydot to fill this in.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "heydot://menu"))
    }

    private func small(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude Code").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            UsageBar(label: "5-hour", percent: s.fiveHour)
            UsageBar(label: "Weekly", percent: s.weekly)
            Spacer(minLength: 0)
            Text(s.waiting > 0 ? "\(s.waiting) need\(s.waiting == 1 ? "s" : "") you" : s.working > 0 ? "\(s.working) working" : "Nothing needs you")
                .font(.caption.weight(.semibold)).foregroundStyle(s.waiting > 0 ? Ink.waiting : .secondary)
        }
    }

    private func medium(_ s: WidgetSnapshot) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                UsageBar(label: "5-hour", percent: s.fiveHour)
                UsageBar(label: "Weekly", percent: s.weekly)
                if let r = s.resetsAt, r > entry.date {
                    Text("resets \(r, style: .time)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 110)
            VStack(alignment: .leading, spacing: 6) {
                if s.sessions.isEmpty {
                    Text("No sessions running").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(s.sessions.prefix(4).enumerated()), id: \.offset) { _, x in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        StateDot(state: x.state)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(x.name).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(x.detail).font(.caption2).foregroundStyle(x.state == .waiting ? Ink.waiting : .secondary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct SessionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Heydot", provider: Provider()) { SessionsWidgetView(entry: $0) }
            .configurationDisplayName("Heydot")
            .description("Your Claude usage limits and what each session is doing.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct SessionsWidgets: WidgetBundle {
    var body: some Widget { SessionsWidget() }
}
