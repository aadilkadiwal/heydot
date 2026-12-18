import HeydotCore
import AppKit
import SwiftUI

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title).frame(maxWidth: .infinity, alignment: .leading)
        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

struct StateDot: View {
    let state: LiveSession.State?
    var animated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        state.map { $0 == .busy ? "Working" : $0 == .idle ? "Idle" : "Waiting for you" } ?? "Closed"
    }

    var body: some View {
        let loops = animated && !reduceMotion && (state == .busy || state == .blocked)
        ZStack {
            switch state {
            case .busy:
                if loops { Pulse(color: Tone.working, ripple: false) } else { Circle().fill(Tone.working) }
            case .idle: Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            case .blocked:
                if loops { Pulse(color: Tone.waiting, ripple: true) }
                Circle().fill(Tone.waiting).padding(1.5)
                Circle().strokeBorder(Tone.waiting, lineWidth: 1.2).padding(-1.5)
            case nil: Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.5)
            }
        }
        .keyframeAnimator(initialValue: 1.0, trigger: state) { [still = reduceMotion] v, scale in
            v.scaleEffect(still ? 1 : scale)
        } keyframes: { _ in
            SpringKeyframe(1.25, duration: 0.12)
            SpringKeyframe(1.0, duration: 0.2)
        }
        .frame(width: 9, height: 9)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The working and waiting pulse as a Core Animation layer animation: the window server plays it without waking the app
/// for every frame, where a SwiftUI timeline redrew the row 20 times a second. Phase comes from the clock, so every dot
/// pulses together: working fades to 55% and back, waiting sends out a fading ring.
private struct Pulse: NSViewRepresentable {
    let color: Color
    let ripple: Bool

    func makeNSView(context: Context) -> PulseView { PulseView() }
    func updateNSView(_ view: PulseView, context: Context) { view.set(color: color, ripple: ripple) }

    final class PulseView: NSView {
        private let dot = CALayer()
        private var color = Color.clear, ripple = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            layer?.addSublayer(dot)
        }
        required init?(coder: NSCoder) { fatalError() }

        func set(color: Color, ripple: Bool) {
            guard color != self.color || ripple != self.ripple else { return }
            (self.color, self.ripple) = (color, ripple)
            paint(); start()
        }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            dot.frame = bounds
            dot.cornerRadius = bounds.width / 2
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); start() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance { dot.backgroundColor = NSColor(color).cgColor }
        }

        private func start() {
            dot.removeAllAnimations()
            guard window != nil else { return }
            let anim: CAAnimation
            if ripple {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                (scale.fromValue, scale.toValue) = (1, 1.9)
                let fade = CABasicAnimation(keyPath: "opacity")
                (fade.fromValue, fade.toValue) = (0.5, 0)
                let group = CAAnimationGroup()
                group.animations = [scale, fade]
                group.duration = Motion.pulse
                dot.opacity = 0
                anim = group
            } else {
                let fade = CABasicAnimation(keyPath: "opacity")
                (fade.fromValue, fade.toValue) = (1, 0.55)
                fade.duration = Motion.pulse / 2
                fade.autoreverses = true
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                dot.opacity = 1
                anim = fade
            }
            anim.repeatCount = .infinity
            anim.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Motion.pulse)
            dot.add(anim, forKey: "pulse")
        }
    }
}

/// A session's permission mode when it isn't the default. Neutral on purpose: it describes, it doesn't warn.
struct ModeChip: View {
    let label: (title: String, help: String)
    var body: some View {
        Text(label.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .help(label.help)
            .accessibilityLabel("Mode: \(label.title)")
    }
}

struct Pill: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.bold)).foregroundStyle(Tone.waiting)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Tone.waiting.opacity(0.18)))
    }
}

struct ContextBar: View {
    let reading: ContextReading
    var body: some View {
        let percent = reading.percent
        let tint = Self.tint(percent)
        HStack(spacing: 4) {
            Capsule().fill(Color.primary.opacity(0.12)).frame(width: 36, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(tint).frame(width: 36 * CGFloat(percent) / 100, height: 4) }
            Text("\(percent)%").monospacedDigit().foregroundStyle(percent >= 90 ? Tone.riskText : percent >= Self.warnAt ? Tone.warnText : .secondary)
        }
        .help("Context: \(percent)% used · updated \(Fmt.ago(reading.updatedAt))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context \(percent) percent used")
    }

    static let warnAt = 70
    static func tint(_ percent: Int) -> Color { percent >= 90 ? Tone.risky : percent >= warnAt ? Tone.waiting : .secondary }
}

struct IconButton: View {
    let symbol: String
    var on = false
    var tint: Color?
    let help: String
    var dimmed = false
    let action: () -> Void
    var body: some View {
        let color = tint ?? (on ? Color.primary : nil)
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .frame(width: 28, height: 24)
                .foregroundStyle(color ?? .secondary)
                .background(RoundedRectangle(cornerRadius: Radius.inner).fill(color?.opacity(0.12) ?? .clear))
        }
        .buttonStyle(.borderless)
        .disabled(dimmed)
        .opacity(dimmed ? 0.35 : 1)
        .accessibilityLabel(help)
        // A disabled button shows no tooltip, so the reason it's unavailable hangs on the frame around it.
        .contentShape(Rectangle())
        .help(help)
    }
}

struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.8 : 1)
            .animation(Motion.fast(reduceMotion), value: configuration.isPressed)
    }
}

/// Rename and Reply. An unchanged name comes back as nil, the same as Cancel.
struct EntryField: View {
    let placeholder: String
    var initial = ""
    let button: String
    let done: (String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit { submit() }
            .onAppear { text = initial }
            // A pass later: set while the field is still being inserted, the focus doesn't take, and
            // letters would fall through to the row keys (P toggles the phone).
            .task { focused = true }
        Button("Cancel") { done(nil) }
        Button(button) { submit() }.keyboardShortcut(.defaultAction)
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        done(t == initial ? nil : t)
    }
}

// `.activate` focus only exists with Keyboard navigation on, so a click never leaves a focus ring.
struct HoverRow<Content: View>: View {
    var selected = false
    var open: (() -> Void)?
    @ViewBuilder let content: Content
    let action: () -> Void
    @State private var hover = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let row = HStack(spacing: 8) { content }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Radius.row).fill(hover || focused || selected ? Color.primary.opacity(0.08) : .clear))
            .overlay {
                if focused || selected { RoundedRectangle(cornerRadius: Radius.row).strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.5) }
            }
            .animation(Motion.fast(reduceMotion), value: hover)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
        Group {
            if let open { row.onTapGesture(count: 2, perform: open).onTapGesture(perform: action) }
            else { row.onTapGesture(perform: action) }
        }
        .focusable(interactions: .activate)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.return) { (open ?? action)(); return .handled }
        .onKeyPress(.space) { action(); return .handled }
        // Its own buttons (phone, compact, stop) stay separate elements, or a VoiceOver press on them goes to the row.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
        .accessibilityAction(named: "Open") { (open ?? action)() }
    }
}



func highlighted(_ text: String, _ query: String) -> AttributedString {
    var out = AttributedString(text)
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return out }
    var from = out.startIndex
    while let r = out[from...].range(of: q, options: .caseInsensitive) {
        out[r].backgroundColor = Color.accentColor.opacity(0.25)
        from = r.upperBound
    }
    return out
}

struct ActivityLine: View {
    let model: AppModel
    let session: LiveSession
    var prefix: String?

    static func isShown(_ s: LiveSession, _ model: AppModel) -> Bool {
        s.isLeftover || s.state != .idle || (model.activity[s.sessionId]?.subagents.isEmpty == false)
    }

    var body: some View {
        let s = session
        let a = model.activity[s.sessionId]
        let agents = a.map(\.subagents.count).flatMap { $0 > 0 ? "\(Fmt.count($0, "agent"))" : nil }
        let doing = s.state == .busy ? a?.tool.map { t in a?.detail.map { "\(t): \($0)" } ?? t } : nil
        let timed = s.state == .busy && model.busySince[s.sessionId] != nil
        let status = Self.isShown(s, model) ? [doing ?? (timed ? nil : Self.stateText(s)), agents].compactMap { $0 }.joined(separator: " · ") : ""
        let tint: Color = s.state == .blocked && !s.isLeftover ? Tone.warnText : .secondary
        // Stuck gets its own line, so it never squeezes out the folder or the timer.
        if s.state == .busy, let st = model.stuck[s.sessionId] {
            VStack(alignment: .leading, spacing: 1) {
                line(s, status: status, tint: tint, timed: timed)
                Text("Looks stuck · same error \(st.times)×")
                    .font(.subheadline).foregroundStyle(Tone.warnText).lineLimit(1)
                    .help("\(st.command) failed the same way \(st.times) times in \(max(1, Int(st.last.timeIntervalSince(st.first) / 60))) min\n\(st.error)")
            }
        } else {
            line(s, status: status, tint: tint, timed: timed)
        }
    }

    @ViewBuilder private func line(_ s: LiveSession, status: String, tint: Color, timed: Bool) -> some View {
        // A long tool detail (a Bash command) gives way first; the folder, up to a cap, and the timer stay readable.
        HStack(spacing: 0) {
            if let prefix {
                Text(prefix).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 170, alignment: .leading).fixedSize().layoutPriority(2)
            }
            if !status.isEmpty || timed {
                let lead = prefix == nil ? "" : " · "
                Text(lead + status).foregroundStyle(tint).lineLimit(1).truncationMode(.tail)
                if let since = model.busySince[s.sessionId], s.state == .busy {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let t = max(0, Int(ctx.date.timeIntervalSince(since)))
                        Text("\(status.isEmpty ? "" : " ")\(t / 60):\(String(format: "%02d", t % 60))")
                            .accessibilityLabel("working for \(t / 60) minutes \(t % 60) seconds")
                    }
                    .foregroundStyle(tint).fixedSize().layoutPriority(3)
                }
            }
        }
        .font(.subheadline)
    }

    static func stateText(_ s: LiveSession) -> String {
        if s.isLeftover { return "ended" }
        switch s.state {
        case .busy: return "working"
        case .idle: return "idle"
        case .blocked: return "waiting for you"
        }
    }
}

struct Callout<Content: View>: View {
    let tint: Color
    var alignment = VerticalAlignment.center
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: alignment, spacing: 8) { content }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Radius.row).fill(tint.opacity(0.12)))
            .contrastBorder(tint)
    }
}

struct ConfirmRow: View {
    let message: String
    let confirmTitle: String
    var destructive = false
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // The floor keeps the window's minimum-size pass from wrapping it one word per line,
            // which made Details taller than its window.
            Text(message).fixedSize(horizontal: false, vertical: true).frame(minWidth: 160, alignment: .leading)
            Spacer()
            Button("Cancel", action: cancel)
            // Return confirms either way: the row only shows after a deliberate click or ⌘. on that session.
            // Red like Deny… and the other buttons that destroy something; the default action would be blue.
            Button(confirmTitle, role: destructive ? .destructive : nil, action: confirm).keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(destructive ? Tone.risky : .accentColor)
        }
    }
}

extension View {
    func confirmBar() -> some View {
        font(.callout)
            .controlSize(.small)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Radius.row).fill(Color.primary.opacity(0.05)))
    }
}

enum Radius {
    static let inner: CGFloat = 6
    static let row: CGFloat = 8
    static let panel: CGFloat = 10
}

struct LastHourBar: View {
    let model: AppModel
    var collapsible = false
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Part: Identifiable { let id: String, name: String, points: Double, color: Color }

    private var parts: [Part] {
        let h = model.lastHour
        let tokens = model.recentUse.tokens.filter { t in model.live.contains { $0.sessionId == t.key } }
        let sum = Double(max(tokens.values.reduce(0, +), 1))
        let colors = SessionColor.of(Array(tokens.keys))
        var parts = tokens.sorted { $0.value > $1.value }.compactMap { id, n in
            model.live.first { $0.sessionId == id }.map { Part(id: id, name: model.displayName($0), points: h.mine * Double(n) / sum, color: colors[id] ?? .teal) }
        }
        if parts.isEmpty && h.mine > 0 { parts = [Part(id: "mac", name: "This Mac", points: h.mine, color: .teal)] }
        if h.others > 0 { parts.append(Part(id: "others", name: "Other devices: phone, web, other computers", points: h.others, color: Color.secondary.opacity(0.6))) }
        return parts.filter { $0.points > 0 }
    }

    var body: some View {
        let total = model.lastHour.total
        if total >= 1 {
            let parts = parts
            let sessions = parts.filter { $0.id != "others" && $0.id != "mac" }.count
            let others = parts.contains { $0.id == "others" }
            let open = expanded || !collapsible
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(Motion.snappy(reduceMotion)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("Last hour").fontWeight(.semibold)
                        Text(open ? "+\(Int(total.rounded()))% of the 5-hour limit"
                             : "+\(Int(total.rounded()))% · \([sessions > 0 ? Fmt.count(sessions, "session") : nil, others ? "other devices" : nil].compactMap { $0 }.joined(separator: " + "))")
                            .foregroundStyle(.secondary).lineLimit(1)
                        if collapsible {
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(open ? 90 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!collapsible)
                .help(collapsible ? (open ? "Hide the split by session" : "Show the split by session") : "")
                if open {
                GeometryReader { g in
                    HStack(spacing: 1) {
                        ForEach(parts) { p in
                            Rectangle().fill(p.color).frame(width: max(3, g.size.width * p.points / 100))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                .background(Capsule().fill(Color.primary.opacity(0.12)))
                ForEach(parts.prefix(4)) { p in
                    HStack(spacing: 4) {
                        Circle().fill(p.color).frame(width: 6, height: 6)
                        Text(p.name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text(p.points < 1 ? "<1%" : "\(Int(p.points.rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        }
    }
}

struct LimitStopLine: View {
    let model: AppModel
    let session: LiveSession

    var body: some View {
        let queued = model.continueQueue.contains(session.sessionId)
        let at = model.limitHit?.resetsAt.map(Fmt.clock)
        let blocker = model.typingBlockers[session.sessionId]
        VStack(alignment: .leading, spacing: 3) {
            Text(queued ? "Stopped at the limit · continues \(at ?? "at the reset")" : "Stopped at the limit").foregroundStyle(Tone.warnText).lineLimit(1)
            // While the limit holds, the banner above carries the one Continue button.
            if model.limitHit == nil {
                Button { model.toggleContinue(session) } label: {
                    Label("Continue now", systemImage: "play.circle")
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(blocker != nil)
                .help(blocker ?? "Types \"continue\" into it")
            }
        }
        .font(.subheadline)
    }
}

struct Keycap: View {
    let key: String
    var onHighlight = false
    init(_ key: String, onHighlight: Bool = false) { self.key = key; self.onHighlight = onHighlight }

    var body: some View {
        let ink = onHighlight ? Color.white : Color.primary
        Text(key).font(.subheadline.monospaced())
            .foregroundStyle(onHighlight ? Color.white : .secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(ink.opacity(onHighlight ? 0.18 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ink.opacity(onHighlight ? 0.35 : 0.12)))
    }
}

extension LiveSession {
    /// Asks before ending work in progress: a working or waiting session, or one that's also on the phone.
    /// An idle session or a leftover stops at once, since Recent brings it back.
    var stopAsksFirst: Bool { !isLeftover && (state != .idle || isOnPhone) }
}

struct RecapCard: View {
    let model: AppModel
    let recap: Recap
    @State private var all = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let shown = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("While you were away · \(Fmt.duration(recap.away))").font(.callout.weight(.semibold))
                Spacer()
                Button("Got it") { withAnimation(Motion.spring(reduced: reduceMotion)) { model.dismissRecap() } }
                    .controlSize(.small).help("Esc does the same")
            }
            ForEach(all ? recap.lines : Array(recap.lines.prefix(Self.shown))) { line in
                Button { model.openSession(id: line.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(line.kind)).font(.system(size: 11, weight: .semibold)).foregroundStyle(color(line.kind))
                            .frame(width: 14).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(line.text).font(.subheadline).foregroundStyle(line.kind == .waiting ? Tone.warnText : .secondary)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(line.kind == .working ? "Show its window" : "Show it")
                .accessibilityLabel("\(line.name), \(line.text)")
            }
            if recap.lines.count > Self.shown {
                Button(all ? "Show fewer" : "And \(recap.lines.count - Self.shown) more") { withAnimation(Motion.snappy(reduceMotion)) { all.toggle() } }
                    .buttonStyle(.link).font(.subheadline)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Radius.row).fill(Tone.brand.opacity(0.12)))
        .contrastBorder(Tone.brand)
        .accessibilityElement(children: .contain)
    }

    private func symbol(_ k: Recap.Line.Kind) -> String {
        switch k { case .finished: "checkmark.circle.fill"; case .waiting: "hand.raised.fill"; case .working: "ellipsis.circle.fill" }
    }
    private func color(_ k: Recap.Line.Kind) -> Color {
        switch k { case .finished: Tone.done; case .waiting: Tone.waiting; case .working: Tone.working }
    }
}

/// A session waiting for the limit to reset. The dashed dot means "not started", so it never reads as a status.
struct QueuedRow: View {
    let model: AppModel
    let item: QueuedStart

    var body: some View {
        HStack(spacing: 8) {
            Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])).frame(width: 9, height: 9)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.name.isEmpty ? Fmt.folderTitle(item.folder) : item.name).font(.body.weight(.medium)).lineLimit(1)
                    if item.phone { Image(systemName: "iphone").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    let left = item.at.timeIntervalSince(ctx.date)
                    Text(left > 0 ? "Starts at \(Fmt.clock(item.at)) · in \(Fmt.duration(left))" : "Starting as soon as the limit is back")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if !item.prompt.isEmpty {
                    Text("“\(item.prompt)”").font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            .help(item.folder)
            Spacer(minLength: 4)
            Button("Cancel") { model.cancelQueued(item.id) }.controlSize(.small)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

enum Feedback {
    static let repo = "https://github.com/aadilkadiwal/heydot"

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    /// A new GitHub issue with the version filled in. Nothing is sent until you submit it there.
    static func open(title: String = "Feedback: ", body: String? = nil, label: String = "feedback") {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let text = body ?? "What happened, or what would you like?\n\n\n---\nHeydot \(version) · macOS \(os.majorVersion).\(os.minorVersion)"
        var c = URLComponents(string: repo + "/issues/new")!
        c.queryItems = [.init(name: "title", value: title), .init(name: "labels", value: label), .init(name: "body", value: String(text.prefix(6000)))]
        if let url = c.url { NSWorkspace.shared.open(url) }
    }
}

extension View {
    /// With Increase Contrast on, tinted surfaces also get a solid edge, since a faint tint alone can disappear.
    func contrastBorder(_ tint: Color, radius: CGFloat = Radius.row) -> some View { modifier(ContrastBorder(tint: tint, radius: radius)) }
}

private struct ContrastBorder: ViewModifier {
    let tint: Color
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.overlay { if contrast == .increased { RoundedRectangle(cornerRadius: radius).strokeBorder(tint, lineWidth: 1.5) } }
    }
}
