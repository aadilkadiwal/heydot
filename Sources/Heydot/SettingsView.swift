import HeydotCore
import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", notifications = "Alerts", shortcuts = "Shortcuts", storage = "Storage", health = "Health", about = "About"
    var id: String { rawValue }
    static let key = "settingsPage"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .notifications: "bell"
        case .shortcuts: "keyboard"
        case .storage: "internaldrive"
        case .health: "stethoscope"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @AppStorage("barStyle") private var barStyle = BarStyle.closest.rawValue
    @AppStorage(TerminalApp.key) private var terminalApp = TerminalApp.iterm.rawValue
    @AppStorage(AppModel.keepAwakeKey) private var keepAwake = false
    @AppStorage(AppModel.statusKey) private var checkStatus = true
    @AppStorage(Notifier.Key.waiting) private var notifyWaiting = true
    @AppStorage(Notifier.Key.finished) private var notifyFinished = true
    @AppStorage(Notifier.Key.limits) private var notifyLimits = true
    @AppStorage(PeekPlacement.key) private var peekPlacement = PeekPlacement.automatic.rawValue
    @AppStorage(SettingsPage.key) private var page = SettingsPage.general.rawValue
    @AppStorage(Notifier.Key.warnAt) private var warnLevel = 80.0
    @StateObject private var updater = Updater()
    @State private var cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var confirmCleanup = false
    @AppStorage("autoCleanLeftovers") private var autoCleanLeftovers = false
    @State private var riskyWords = UserDefaults.standard.stringArray(forKey: Risk.customKey) ?? []
    @State private var newWord = ""
    @State private var report: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var old: [HistorySession] { model.closedAll.filter { $0.lastActive < Calendar.current.startOfDay(for: cutoff) } }
    private var hooksBroken: Bool {
        model.health?["error"] != nil || Self.hookKeys.contains { model.health?[$0.0] as? String == "missing" }
    }
    static let hookKeys = [("claude", "Claude Code hooks"), ("statusLine", "Status line (usage numbers)")]

    private func healthRow(_ title: String, _ state: String?) -> some View {
        LabeledContent(title) {
            Group {
                switch state {
                case "ok": Label("Working", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.okText)
                case "missing": Label("Not set up", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tone.warnText)
                default: ProgressView().controlSize(.small)
                }
            }
            .transition(.opacity)
            .animation(Motion.fast(reduceMotion), value: state)
        }
    }

    var body: some View {
        TabView(selection: Binding(get: { SettingsPage(rawValue: page) ?? .general }, set: { page = $0.rawValue })) {
            ForEach(SettingsPage.allCases) { p in
                Form {
                    switch p {
                    case .general: general
                    case .notifications: notifications
                    case .shortcuts: shortcuts
                    case .storage: storage
                    case .health: health
                    case .about: about
                    }
                }
                .formStyle(.grouped)
                // An inset, so the form scrolls below these instead of under them.
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        if hooksBroken && (p == .health || p == .general) { healthSummary.padding([.horizontal, .top], 20) }
                        // Repair, Remove and Clean up report here: the menu's banner isn't visible while Settings is open.
                        // A session's banner (Stopped, Cleared…) belongs to the menu or Details, wherever it came from.
                        if model.bannerFromSettings {
                            BannerView(model: model).padding([.horizontal, .top], 20)
                        }
                    }
                    // A grouped form stops widening its sections at about 700 points; the strips match them.
                    .frame(maxWidth: 744)
                    .frame(maxWidth: .infinity)
                    .animation(Motion.spring(reduced: reduceMotion), value: model.banner?.id)
                }
                .tabItem { Label(p.rawValue, systemImage: p.symbol) }
                .tag(p)
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 420, idealHeight: 520)
        .onAppear { updater.check() }
        .onChange(of: riskyWords) { Risk.saveCustom(riskyWords) }
        // Health re-checks while it's on screen, so removing the hooks by hand shows within seconds.
        .task(id: page) {
            await model.checkHealth()
            while page == SettingsPage.health.rawValue || page == SettingsPage.general.rawValue && hooksBroken {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { return }
                await model.checkHooks()
            }
        }
        .task { await model.refreshStorage() }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            ShortcutRecorder(model: model)
        } header: { Text("From any app") } footer: {
            Note("The only Heydot shortcut that works outside it. It opens the menu on the oldest prompt. ⌘⏎ answers it and Esc closes it. If another app uses the same shortcut, both respond.")
        }
        Section {
            LabeledContent("Move, then open or show in the terminal") { Keys("↑ ↓", "⏎") }
            LabeledContent("Everything you can do with the selected row") { Keys("⌘K") }
            LabeledContent("Allow or deny the selected prompt") { Keys("⌘⏎", "⌘⌫") }
            LabeledContent("Pick an answer to the selected question") { Keys("1–4") }
            LabeledContent("Reply, phone, compact, clear, rename") { Keys("M", "P", "C", "K", "R") }
            LabeledContent("Stop the selected session") { Keys("⌘.") }
            LabeledContent("Running or Recent") { Keys("⌘1", "⌘2") }
            LabeledContent("Search, refresh, new session") { Keys("⌘F", "⌘R", "⌘N") }
        } header: { Text("In the dropdown") }
        Section {
            LabeledContent("Search sessions") { Keys("⌘F") }
            LabeledContent("Open or resume the selected session") { Keys("⏎") }
            LabeledContent("Show or hide the side panel") { Keys("Space") }
            LabeledContent("Delete the selected closed sessions") { Keys("⌫") }
        } header: { Text("In the Details window") }
    }

    @ViewBuilder private var healthSummary: some View {
        let missing = Self.hookKeys.filter { model.health?[$0.0] as? String == "missing" }
        Callout(tint: model.health == nil ? .clear : missing.isEmpty && model.health?["error"] == nil ? Tone.done : Tone.waiting) {
            if model.health == nil {
                ProgressView().controlSize(.small)
                Text("Checking hooks…").foregroundStyle(.secondary)
            } else if model.health?["error"] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.waiting)
                Text("Couldn't check the hooks. Is python3 installed?")
            } else if missing.isEmpty {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.done)
                Text("All hooks working")
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.waiting)
                Text("Needs a repair: \(missing.map(\.1).joined(separator: ", "))").lineLimit(1)
                Spacer()
                Button("Repair setup") { Task { await model.repairHooks() } }.controlSize(.small)
            }
            if missing.isEmpty || model.health?["error"] != nil { Spacer(minLength: 0) }
        }
        .font(.callout)
        .animation(Motion.fast(reduceMotion), value: missing.count)
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle("Answer Claude's prompts from Heydot", isOn: Binding(get: { model.approvalsOn }, set: { model.setApprovals($0) }))
        } header: { Text("Prompts") } footer: {
            Note("Prompts, questions and plans show up in the menu and as alerts. The terminal still asks too, and whichever you answer first counts. Risky commands always need a click.")
        }

        Section {
            ForEach(riskyWords, id: \.self) { w in
                HStack {
                    Text(w).font(.callout.monospaced())
                    Spacer()
                    Button("Remove") { riskyWords.removeAll { $0 == w } }
                }
            }
            HStack {
                TextField("Like prod-db or kubectl delete", text: $newWord).onSubmit(addWord)
                Button("Add", action: addWord).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: { Text("Also treat as risky") } footer: {
            Note("Claude Code always asks before running a command that contains one of these, even one it would otherwise run on its own. It needs a click and can't be always allowed. Heydot already flags deletes, force pushes, secrets, publishing, deploys and uploads.")
        }

        if !model.allowedRules.isEmpty {
            Section {
                ForEach(model.allowedRules) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.rule).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(r.rule)
                            Text("\(r.everywhere ? "Every project" : Fmt.folderTitle(r.cwd)) · \(Fmt.ago(r.at))").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { model.removeRule(r) }
                    }
                }
            } header: { Text("Rules you allowed from Heydot") } footer: {
                Note("Remove takes the rule out of Claude Code's settings and it asks again. Session-only rules end with their session.")
            }
        }

        Section {
            Picker("Open sessions in", selection: $terminalApp) {
                ForEach(TerminalApp.allCases.filter { $0.isInstalled || $0.rawValue == terminalApp }) { Text($0.title).tag($0.rawValue) }
            }
            if terminalApp != TerminalApp.iterm.rawValue {
                Note("Reply, rename, compact, clear and phone type into the session. They work in iTerm, and in tmux in any terminal.")
            }
            Toggle(AppModel.keepAwakeTitle, isOn: Binding(get: { keepAwake }, set: { keepAwake = $0; model.setKeepAwake($0) }))
            Toggle("Show when Claude is having problems", isOn: Binding(get: { checkStatus }, set: { checkStatus = $0; model.checkServiceStatus(every: 0) }))
        } header: { Text("Sessions") } footer: {
            Note("Keeping awake holds off idle sleep only while a session works; the display can still sleep. Claude's status comes from status.claude.com.")
        }

        Section {
            Picker("Menu bar shows", selection: $barStyle) {
                ForEach(BarStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
        } header: { Text("App") }

        Section {
            Picker("Keep session history for", selection: Binding(get: { model.retentionDays }, set: { model.setRetention($0) })) {
                ForEach(Retention.choices(current: model.retentionDays), id: \.self) { d in
                    Text(Retention.label(d)).tag(d)
                }
            }
            .pickerStyle(.segmented)
        } header: { Text("History") } footer: {
            Note("Claude Code deletes older sessions by itself. Up to 30 days.")
        }

        Section {
            HStack {
                Text(updater.status)
                Spacer()
                if updater.updatesAvailable > 0 {
                    Button("Update now") { updater.update() }.buttonStyle(.borderedProminent).disabled(updater.busy)
                } else {
                    Button("Check for updates") { updater.check() }.disabled(updater.busy)
                }
            }
            if !updater.incoming.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(updater.incoming.prefix(8).enumerated()), id: \.offset) { Text("• \($0.element)").lineLimit(1) }
                    if updater.incoming.count > 8 { Text("and \(updater.incoming.count - 8) more") }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        } header: { Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")") }
    }

    @ViewBuilder private var notifications: some View {
        Section {
            Picker("Show alerts", selection: $peekPlacement) {
                ForEach(PeekPlacement.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            LabeledContent("Preview") {
                HStack(spacing: 8) {
                    ForEach(Preview.allCases, id: \.self) { p in
                        Button { p.show() } label: { Label(p.title, systemImage: "play.fill") }
                            .help("Shows a sample \(p.title.lowercased()) alert with its sound")
                    }
                }
                .controlSize(.small)
                .disabled(peekPlacement == PeekPlacement.banners.rawValue)
            }
            .help(peekPlacement == PeekPlacement.banners.rawValue ? "Previews show Heydot's own alerts. macOS notifications look like any other app's." : "")
        } header: { Text("Alerts") } footer: {
            Note(peekPlacement == PeekPlacement.banners.rawValue
                 ? "macOS shows them like any other notification, and Focus and Notification settings apply. Preview needs Heydot's own alerts."
                 : "Without a notch they drop from Dot in the menu bar. They never show in screen sharing. In a Focus only prompts get through, quietly. When you're away, they arrive as macOS notifications.")
        }
        Section {
            Toggle("A session needs your answer", isOn: $notifyWaiting)
            Toggle("A task that took over a minute finishes", isOn: $notifyFinished)
            Toggle("A limit gets close or looks set to run out", isOn: $notifyLimits)
            if notifyLimits {
                LabeledContent("Warn at") {
                    HStack(spacing: 4) {
                        Text("\(Int(warnLevel))%").monospacedDigit()
                        Stepper("Warn at", value: $warnLevel, in: 50...95, step: 5).labelsHidden()
                    }
                }
                .onChange(of: warnLevel) { model.recheckLimits() }
            }
        } header: { Text("Alert me when") } footer: {
            Note("Everyone on your Claude account shares these limits. A warning can come while this Mac is quiet.")
        }
    }

    @ViewBuilder private var storage: some View {
        Section {
            if let st = model.storage {
                StorageBar(parts: [("Conversations", st.conversations, Color.teal), ("Scratchpads", st.scratchpads, Color.indigo), ("Undo backups", st.undoBackups, Color.brown)])
                HStack {
                    Text(st.orphans.isEmpty ? "No leftovers."
                         : "\(Fmt.count(st.orphans.count, "leftover")) from deleted sessions · \(Fmt.bytes(st.orphanBytes))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clean up leftovers") { Task { await model.cleanLeftovers() } }.disabled(st.orphans.isEmpty)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(.secondary) }
            }
            Toggle("Clean up leftovers automatically once a day", isOn: $autoCleanLeftovers)
        } header: { Text("Claude storage") } footer: {
            Note("Leftovers are files Claude Code kept for sessions that are gone, like scratchpads and undo backups. Anything touched in the last day stays. Cleaned files go to the Trash.")
        }

        Section {
            DatePicker("Delete closed sessions last used before", selection: $cutoff, displayedComponents: .date)
            HStack {
                Text(old.isEmpty ? "Nothing that old" : "\(Fmt.count(old.count, "session")) · \(Fmt.bytes(old.reduce(0) { $0 + $1.bytes }))").foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(old.count)))
                    .animation(Motion.fast(reduceMotion), value: old.count)
                Spacer()
                if confirmCleanup {
                    ConfirmRow(message: old.count == 1 ? "Move it to the Trash?" : "Move them to the Trash?", confirmTitle: "Clean up", destructive: true,
                               cancel: { confirmCleanup = false }) { model.delete(old); confirmCleanup = false }
                } else {
                    Button("Clean up…", role: .destructive) { confirmCleanup = true }.disabled(old.isEmpty)
                }
            }
        } header: { Text("Clean up now") } footer: {
            Note("This frees space on your Mac. Sessions on claude.ai and in the phone app live on Anthropic's servers and stay as they are.")
        }
    }

    @ViewBuilder private var health: some View {
        Section {
            ForEach(Self.hookKeys, id: \.0) { key, title in healthRow(title, model.health?[key] as? String) }
            if !hooksBroken || model.health?["error"] != nil {
                HStack {
                    if model.health?["error"] != nil { Text("Couldn't run the check. Is python3 installed?").foregroundStyle(Tone.warnText) }
                    Spacer()
                    Button("Repair setup") { Task { await model.repairHooks() } }
                }
            }
        } header: { Text("Health") } footer: {
            Note("Repair puts Heydot's hooks back and leaves yours alone. If the status line is missing, run install.sh again.")
        }

        Section {
            testRow("A prompt reaches Heydot", model.setupTest?.reached)
            testRow("Your answer reaches Claude Code", model.setupTest?.answered)
            LabeledContent("Control iTerm (Automation)") {
                switch model.itermAllowed {
                case true?: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.okText)
                case false?:
                    Button("Allow in System Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                    }
                case nil: Text(NSRunningApplication.runningApplications(withBundleIdentifier: SessionWindow.itermBundleId).isEmpty ? "iTerm isn't open" : "Not asked yet")
                    .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Notifications") {
                if model.notificationsOff {
                    Button("Turn on…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!)
                    }
                } else { Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.okText) }
            }
            HStack {
                Spacer()
                Button(model.setupTest?.answered == .waiting && model.setupTest != nil ? "Waiting for your answer…" : "Send a test prompt") {
                    model.sendTestPrompt()
                    StatusMenu.open()
                }
                .disabled(model.setupTest != nil && model.setupTest?.answered == .waiting)
            }
        } header: { Text("Test my setup") } footer: {
            Note("Sends a test prompt through Claude Code's hook, the same way a real one comes. Answer the TEST card in the menu. Nothing runs.")
        }

        Section {
            LabeledContent("Claude Code") {
                if let v = model.claudeVersion {
                    Text(Compatibility.isNewer(v) ? "\(v) · newer than this Heydot was checked with" : "\(v) · checked").foregroundStyle(Compatibility.isNewer(v) ? Tone.warnText : .secondary)
                } else { Text(model.cli == nil ? "not found" : "…").foregroundStyle(.secondary) }
            }
            ForEach(model.compat) { c in
                LabeledContent(c.title) {
                    if let problem = c.problem {
                        Text(problem).foregroundStyle(Tone.warnText).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    } else { Label("Working", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.okText) }
                }
            }
            LabeledContent("Usage numbers", value: model.usageSourceText)
        } header: { Text("Claude Code") } footer: {
            Note(model.compat.contains { !$0.ok }
                 ? "A Claude Code update changed a file Heydot reads. That part is paused and the rest keeps working. Updating Heydot usually fixes it."
                 : "Heydot reads files Claude Code writes. If an update changes one, only that part pauses and this page says which.")
        }

        Section {
            if let report {
                Text(report).font(.subheadline.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Never included: transcripts, commands, prompts, session or project names.").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy") { copy(report) }
                    Button("Open GitHub issue") { Feedback.open(title: "Problem: ", body: "What happened?\n\n\nWhat did you expect?\n\n\n---\n" + report, label: "bug") }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Text("Collects versions, setup and recent errors so a bug report has what it needs. You see all of it first.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Report a problem…") { Task { await model.checkHealth(); report = model.diagnostics() } }
                }
            }
        } header: { Text("Report a problem") }
    }

    private func testRow(_ title: String, _ step: SetupTest.Step?) -> some View {
        LabeledContent(title) {
            switch step {
            case .passed?: Label("Working", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.okText)
            case .failed(let why)?: Text(why).foregroundStyle(Tone.warnText).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            case .waiting?: ProgressView().controlSize(.small)
            case nil: Text("Not tested yet").foregroundStyle(.secondary)
            }
        }
    }

    private func addWord() {
        let w = newWord.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !riskyWords.contains(w) else { return }
        riskyWords.append(w)
        newWord = ""
    }

    @ViewBuilder private var about: some View {
        Section {
            LabeledContent("Version", value: Feedback.version)
            LabeledContent("Energy") {
                // An hourly rate only means something after an hour; launch itself costs a few seconds.
                let up = Date().timeIntervalSince(model.launchedAt), cpu = model.cpuSeconds
                Text(up < 3600 ? "\(String(format: "%.1f", cpu)) s of CPU since it opened \(Fmt.duration(up)) ago"
                     : "\(String(format: "%.1f", cpu / (up / 3600))) s of CPU an hour, over \(Fmt.duration(up))")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .help("CPU time Heydot has used since it opened. It checks less often with nothing running, on battery and with the screen off.")
            HStack {
                Button("Send feedback…") { Feedback.open() }
                Button("Source code") { NSWorkspace.shared.open(URL(string: Feedback.repo)!) }
                Spacer()
            }
        } header: { Text("Heydot") } footer: {
            Note("Heydot is an independent, open-source app for Claude Code. It isn't made or endorsed by Anthropic. MIT licence.")
        }

        Section {
            LabeledContent("status.claude.com", value: "every few minutes, only while a session works or the menu is open")
            // Short enough for one line beside its label; the full rule is in the tooltip.
            LabeledContent("Anthropic's usage numbers", value: "at most every 10 minutes, when replies don't bring them")
                .help("Asked only when this Mac hasn't had a reply in 5 minutes, or a limit just reset. Otherwise the numbers come with Claude's replies.")
            LabeledContent("Claude Code's login renewal", value: "only when its login has expired")
                .help("Sent to platform.claude.com with Claude Code's own refresh token, the same request Claude Code makes. The new login is saved back where Claude Code keeps it.")
            LabeledContent("Updates", value: "git fetch, when you check")
        } header: { Text("What leaves your Mac") } footer: {
            Note("Nothing else. No account, no analytics, no server of ours. Everything else Heydot shows is read from files Claude Code already writes on this Mac.")
        }
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StorageBar: View {
    let parts: [(name: String, bytes: Int64, color: Color)]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.bytes }, 1)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { p in
                        Rectangle().fill(p.color.gradient)
                            .frame(width: max(p.bytes > 0 ? 3 : 0, (g.size.width - 4) * CGFloat(p.bytes) / CGFloat(total)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.inner))
            }
            .frame(height: 12)
            HStack(spacing: 16) {
                ForEach(parts, id: \.name) { p in
                    HStack(spacing: 5) {
                        Circle().fill(p.color).frame(width: 8, height: 8)
                        Text(p.name)
                        Text(Fmt.bytes(p.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}

enum Preview: CaseIterable {
    case needs, limit, done

    var title: String {
        switch self {
        case .needs: "Needs you"
        case .limit: "Limit"
        case .done: "Done"
        }
    }

    @MainActor func show() {
        let alert: PeekAlert = switch self {
        case .needs:
            PeekAlert(id: "preview", kind: .needs, title: "my-app wants to run Bash", code: "npm run test",
                      actions: [.init(title: "Deny", done: "Denied") {}, .init(title: "Allow", style: .primary, done: "Allowed") {}], seconds: 6)
        case .limit:
            PeekAlert(id: "preview", kind: .warn, title: "5-hour limit at \(Int(Notifier.warnAt))%",
                      meta: Fmt.resetsTitle(Date().addingTimeInterval(95 * 60)), percent: Notifier.warnAt)
        case .done:
            PeekAlert(id: "preview", kind: .done, title: "my-app", meta: "Done after 12 min")
        }
        Peek.close()
        _ = Peek.show(alert, percent: nil)
    }
}

enum Retention {
    static let presets = [7, 14, 30]
    static func choices(current: Int) -> [Int] { presets.contains(current) ? presets : (presets + [current]).sorted() }
    static func label(_ d: Int) -> String { d == 7 ? "1 week" : d == 14 ? "2 weeks" : "\(d) days" }
}

enum BarStyle: String, CaseIterable, Identifiable {
    case closest, withSessions, ringOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .closest: return "Closest limit"
        case .withSessions: return "Closest limit · running sessions"
        case .ringOnly: return "Ring only"
        }
    }
}

/// Records the next key press as the open-menu shortcut.
private struct ShortcutRecorder: View {
    let model: AppModel
    @AppStorage(MenuHotkey.key) private var stored = ""
    @State private var recording = false
    @State private var previous: MenuHotkey?
    @State private var monitor: Any?
    @State private var problem: String?

    private var current: MenuHotkey? { MenuHotkey(stored: stored) }

    var body: some View {
        LabeledContent("Open the menu") {
            HStack(spacing: 8) {
                if recording {
                    Text("Press a shortcut…").foregroundStyle(.secondary)
                    Button("Cancel") { stop(restore: true) }
                } else {
                    if let current { Keycap(current.title) } else { Text("Off").foregroundStyle(.secondary) }
                    Button(current == nil ? "Record Shortcut" : "Change…") { start() }
                    if current != nil { Button("Turn Off") { problem = nil; model.setMenuHotkey(nil) } }
                }
            }
        }
        .onDisappear { if recording { stop(restore: true) } }
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Tone.warnText)
        } else if current != nil && model.menuHotkeyFailed {
            Label("macOS wouldn't let Heydot use \(current?.title ?? "it"). Pick another one.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(Tone.warnText)
        }
    }

    private func start() {
        problem = nil
        previous = current
        recording = true
        model.pauseMenuHotkey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(restore: true); return nil }   // Esc
            guard let key = MenuHotkey(event: e) else {
                // Say what was pressed and why it can't be used, not only what can.
                problem = Self.whyNot(e)
                NSSound.beep()
                return nil
            }
            if key.takenBySystem {
                problem = "macOS already uses \(key.title) (System Settings → Keyboard → Keyboard Shortcuts). Pick another one, like ⌃⌥H."
                NSSound.beep()
                return nil
            }
            problem = nil
            model.setMenuHotkey(key)
            stop(restore: false)
            return nil
        }
    }

    private static func whyNot(_ e: NSEvent) -> String {
        let f = e.modifierFlags
        var pressed = ""
        for (flag, symbol) in [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")] where f.contains(flag) {
            pressed += symbol
        }
        pressed += e.keyCode == 49 ? "Space" : (e.charactersIgnoringModifiers ?? "").uppercased()
        let why: String = e.keyCode == 49 && f.contains(.command)
            ? "\(pressed) is Spotlight's, and one modifier key would take it from every app."
            : "\(pressed) has one modifier key or none, so it would take that key from every app."
        return why + " Use two of ⌃ ⌥ ⌘ with a key, like ⌃⌥H, or ⌘⇧ with a key."
    }

    private func stop(restore: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if restore { model.setMenuHotkey(previous); problem = nil }
        recording = false
    }
}

private struct Keys: View {
    let keys: [String]
    init(_ keys: String...) { self.keys = keys }
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { Keycap($0) }
        }
    }
}
