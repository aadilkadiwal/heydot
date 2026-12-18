import AppKit
import IOKit.pwr_mgt
import ServiceManagement
import HeydotCore
import SwiftUI
import UserNotifications
import WidgetKit

struct Activity: Equatable {
    var tool: String?
    var detail: String?
    var subagents = Set<String>()
}

/// What a session did since you last looked, counted from hook events (no transcript reading).
struct Away: Equatable {
    var since = Date()
    var files = Set<String>()
    var commands = 0
    var agents = 0

    var counts: String? {
        let parts = [files.isEmpty ? nil : Fmt.count(files.count, "file"), commands == 0 ? nil : Fmt.count(commands, "command"),
                     agents == 0 ? nil : Fmt.count(agents, "agent")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var short: String? {
        guard let counts else { return nil }
        let mins = Int(Date().timeIntervalSince(since) / 60)
        return (mins >= 1 ? "In the last \(Fmt.span(Double(mins) * 60)): " : "Just now: ") + counts
    }

    var line: String? {
        let parts = [files.isEmpty ? nil : "edited \(Fmt.count(files.count, "file"))",
                     commands == 0 ? nil : "ran \(Fmt.count(commands, "command"))",
                     agents == 0 ? nil : "\(Fmt.count(agents, "agent")) finished"].compactMap { $0 }
        return parts.isEmpty ? nil : "Since you last opened the menu: " + parts.joined(separator: ", ")
    }
}

struct Finish: Equatable {
    let at: Date
    let took: TimeInterval
    let counts: String?
    let busySince: Date
}

struct Recap: Equatable {
    struct Line: Identifiable, Equatable {
        enum Kind { case finished, waiting, working }
        let id: String
        let kind: Kind
        let name: String
        let text: String
    }
    let away: TimeInterval
    var lines: [Line]
}

/// Settings → Health → Send a test prompt: a harmless prompt through the real hook, socket and card.
struct SetupTest: Equatable {
    enum Step: Equatable { case waiting, passed, failed(String) }
    var reached = Step.waiting
    var answered = Step.waiting
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var isError = false
    /// Guidance shown as a warning ("allowing it takes a click"), not a failure: left out of Report a problem.
    var hint = false
    var blocking = false
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    /// Something to undo stays half a minute; the countdown pauses while the pointer is on it or the menu is closed.
    var lifetime: Double { action != nil ? 30 : isError && !hint ? 15 : hint ? 8 : 4 }
    static func == (a: Banner, b: Banner) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class AppModel {
    private(set) var live: [LiveSession] = []
    private(set) var history: [HistorySession] = []
    private(set) var usage: UsageSnapshot?
    private(set) var samples: [UsageSample] = []
    private(set) var forecasts: [String: Forecast] = [:]
    private(set) var recentFolders: [String] = []
    private(set) var working: Set<String> = []
    private(set) var typingBlockers: [String: String] = [:]
    var banner: Banner? {
        didSet {
            // Kept for Report a problem: what went wrong in this run, newest last.
            if let b = banner, b.isError, !b.hint, b != oldValue { recentErrors = Array((recentErrors + ["\(Fmt.clock(Date())) \(b.text)"]).suffix(20)) }
            if banner != oldValue { bannerFromSettings = Self.settingsInFront }
        }
    }
    /// Settings shows only the banners its own buttons raised.
    private(set) var bannerFromSettings = false

    /// Settings is key, or is open while Heydot isn't the active app (a repair that finished after you looked away).
    private static var settingsInFront: Bool {
        let isSettings = { (w: NSWindow?) in w?.identifier?.rawValue.contains("Settings") == true }
        return isSettings(NSApp.keyWindow) || NSApp.keyWindow == nil && NSApp.windows.contains { isSettings($0) && $0.isVisible }
    }
    private(set) var retentionDays: Int
    private(set) var storage: StorageSummary?
    private(set) var approvals: [ApprovalRequest] = []
    /// Answered cards stay a moment to show what was sent, then leave.
    private(set) var outcomes: [Int: ApprovalAnswer] = [:]
    private(set) var activity: [String: Activity] = [:]
    private(set) var away: [String: Away] = [:]
    /// The same counts for the current task, from when the session started working: opening the menu doesn't reset these.
    @ObservationIgnored private var taskCounts: [String: Away] = [:]
    /// Replies typed while a session was working; each goes out when that session is idle again.
    private(set) var queuedReplies: [String: String] = [:]
    /// Set by Reply on a Done alert; the dropdown opens with the reply field on that row.
    @ObservationIgnored var replyTarget: String?
    private(set) var serviceStatus: ServiceStatus?
    private(set) var allowedRules: [AllowedRule] = []
    private(set) var busySince: [String: Date] = [:]
    private(set) var recentUse = RecentUse()
    private(set) var continueQueue = Set<String>()
    private(set) var branches: [String: String] = [:]
    private(set) var context: [String: ContextReading] = [:]
    private(set) var accountStatus: AccountUsage.Result?
    /// `hook.py check`: "ok" or "missing" for the Claude Code hooks and the status line.
    private(set) var health: [String: Any]?
    private(set) var notificationsOff = false
    private(set) var log: [LogEntry] = []
    /// Each session's permission mode as its hooks last reported it. Kept across restarts: a transcript records a
    /// mode change only at the next prompt.
    private(set) var modes: [String: String] = UserDefaults.standard.dictionary(forKey: AppModel.modesKey) as? [String: String] ?? [:] {
        didSet { if modes != oldValue { UserDefaults.standard.set(modes, forKey: Self.modesKey) } }
    }
    /// Conversations that ended in /clear: the session carried on under a new id with the same name.
    private(set) var beforeClear = Set<String>()
    private(set) var deletedItems: [DeletedItem] = []
    private(set) var stuck: [String: Stuck] = [:]
    private(set) var queued: [QueuedStart] = QueuedStart.load()
    private(set) var recap: Recap?
    private(set) var setupTest: SetupTest?
    private(set) var claudeVersion: String?
    private(set) var compat: [Compatibility.Check] = []
    /// iTerm's Automation permission: nil until checked or when iTerm isn't running.
    private(set) var itermAllowed: Bool?
    var menuOpen = false {
        didSet {
            // Closing the menu is "having looked", so the counts start over.
            guard menuOpen else {
                if oldValue { away = [:]; lastLooked = Date(); recap = nil; finishes = finishes.filter { $0.value.at > lastLooked } }
                return
            }
            buildRecap()
            checkServiceStatus(every: 120)
            Task { await refresh(history: true, agents: true); await checkNotifications() }
            // A broken hook silently turns approvals off, so the dropdown checks too (not on every open).
            if Date().timeIntervalSince(lastHealthCheck) > 600 { Task { await checkHealth() } }
        }
    }
    var detailsOpen = false
    @ObservationIgnored var showDetails: ((DetailsTab) -> Void)?
    @ObservationIgnored var showSettings: (() -> Void)?
    private(set) var menuHotkeyFailed = false

    let paths = ClaudePaths()
    let cli: ClaudeCLI?
    let notifier = Notifier()
    private let scanner: HistoryScanner
    private let usageLog: UsageLog
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var timer: Timer?
    private var lastHistoryScan = Date.distantPast
    private var lastAgents: Data?
    private var lastAgentsFetch = Date.distantPast
    private var lastAutoClean = Date.distantPast
    private var approvalServer: ApprovalServer?
    /// Sessions whose plan was approved with "auto-accept edits": applied at their next edit prompt.
    private var autoAcceptEdits = Set<String>()
    private var plansApproved: [String: Date] = [:]
    private var lastAccountFetch = Date.distantPast
    private var lastLoginLook = Date.distantPast
    private var lastBusyHere: Date?
    private var lastReplyHere: Date?
    private var accountBackoff: TimeInterval = 0
    private var lastAccount = ClaudeAccount.current()
    private var historyLoaded = false
    private var alertsChecked = false
    private let launched = Date()
    private var lastLoginCheck = Date.distantPast
    private var lastRecentUse = Date.distantPast
    private var lastHealthCheck = Date.distantPast
    private var lastForecast = Date.distantPast
    private var refreshRunning = false
    private var usageRunning = false
    private var rerun: (history: Bool, agents: Bool)?
    private var watchTask: Task<Void, Never>?
    private var watchSessions = false
    private let hotkeys = Hotkeys()
    private var awake: IOPMAssertionID?
    private var lastStatusCheck = Date.distantPast
    private var reminded = Set<String>()
    private var blockedSince: [String: Date] = [:]
    /// What a waiting session asks about, read when the wait starts: from its last tool event, else its transcript.
    private var blockedWhat: [String: (tool: String, detail: String)] = [:]
    /// The last moment each session had a card: a wait that had one is logged with the card's answer, not again as a wait.
    private var cardSeen: [String: Date] = [:]
    /// Cards that went back to the terminal, logged once the session shows what was answered there.
    private var terminalPending: [(request: ApprovalRequest, at: Date)] = []
    private let activityLog: ActivityLog
    private let recentlyDeleted: RecentlyDeleted
    private var lastLooked = Date()
    private var finishes: [String: Finish] = [:]
    private var lastStuckCheck = Date.distantPast
    private var alertedStuck: [String: String] = [:]
    private var ignoredStuck: [String: String] = [:]
    private var stuckSizes: [String: Int] = [:]
    private var ticks = 0
    private var testProcess: Task<Void, Never>?
    @ObservationIgnored private(set) var recentErrors: [String] = []
    static let testSessionId = "heydot-setup-test"
    static let modesKey = "sessionModes"
    static let answeredHereKey = "answeredFromHeydot"
    static let keepAwakeKey = "keepAwake", statusKey = "checkServiceStatus"
    static let keepAwakeTitle = "Keep the Mac awake while Claude works"
    static let remindAfter: TimeInterval = 300

    init() {
        let paths = self.paths
        scanner = HistoryScanner(paths: paths)
        usageLog = UsageLog(paths: paths)
        activityLog = ActivityLog(paths: paths)
        recentlyDeleted = RecentlyDeleted(paths: paths)
        cli = ClaudeCLI.locate().map { ClaudeCLI(executable: $0, paths: paths) }
        retentionDays = ClaudeSettings.retentionDays(paths)
        samples = usageLog.load()
        Task { await checkNotifications() }
        if cli == nil {
            banner = Banner(text: "Can't find Claude Code. Install it, then open Heydot again.", isError: true, blocking: true)
        }
        // Open at login is on by default; after the first launch it's the user's choice in Settings.
        if !UserDefaults.standard.bool(forKey: "didSetLoginDefault") {
            UserDefaults.standard.set(true, forKey: "didSetLoginDefault")
            try? SMAppService.mainApp.register()
        }
        notifier.model = self
        hotkeys.onMenu = { StatusMenu.toggle() }
        menuHotkeyFailed = !hotkeys.setMenuKey(MenuHotkey.current)
        UserDefaults.standard.register(defaults: [Self.approvalsKey: true, Self.statusKey: true])
        allowedRules = AllowedRule.load(paths)
        Risk.saveCustom(UserDefaults.standard.stringArray(forKey: Risk.customKey) ?? [], paths: paths)
        setApprovals(UserDefaults.standard.bool(forKey: Self.approvalsKey))
        watch(paths.sessionsDir)
        watch(paths.appDir)
        // Cheap tick: re-reads the small session files and the usage snapshot (no processes started),
        // so "waiting for you" shows within seconds. `claude agents` runs only when due, see refresh().
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.ticks += 1
                guard self.ticks % self.tickStride == 0 else { return }
                Task { await self.refresh() }
                Task { await self.refreshUsage() }
                self.notifier.flushHeld(); self.remindWaiting(); self.checkServiceStatus(every: 300)
                self.startDueQueued()
            }
        }
        // A second of slack lets macOS wake the Mac once for this and other timers together.
        timer?.tolerance = 1
        notifier.askForFocusStatus()
        let activityLog = self.activityLog, recentlyDeleted = self.recentlyDeleted
        Task {
            log = await Task.detached { activityLog.load() }.value
            deletedItems = await Task.detached { recentlyDeleted.load() }.value
        }
        updateAwake()
        syncHookScript()
        Task { await refresh(history: true, agents: true) }
    }

    private var isQuiet: Bool { live.isEmpty && !menuOpen && !detailsOpen && queued.isEmpty && approvals.isEmpty }

    /// Ticks are 3 s apart. With nothing running, or the screen off, every fifth is enough: the folder watchers and the
    /// hook bring news in between. On battery or in Low Power Mode, every third unless a window is open.
    private var tickStride: Int {
        // With the screen off, a session that's working or waiting still gets every tick, so short waits are seen.
        if isQuiet || Power.shared.screenOff && !live.contains(where: { $0.state != .idle && !$0.isLeftover }) { return 5 }
        return Power.shared.saving && !menuOpen && !detailsOpen ? 3 : 1
    }

    var liveIds: Set<String> { Set(live.map(\.sessionId)) }
    /// Closed sessions worth listing: one holding only a /clear is left out (Clean up still finds it).
    var closed: [HistorySession] { closedAll.filter { !$0.isClearOnly } }
    var closedAll: [HistorySession] { history.filter { !liveIds.contains($0.sessionId) } }
    var shownPercent: Double? { [usage?.fiveHour?.percent(), usage?.weekly?.percent()].compactMap { $0 }.max() }

    var needsYou: Bool { live.contains { $0.state == .blocked && !$0.isLeftover } }

    var closestWindow: LimitWindow? { [usage?.fiveHour, usage?.weekly].compactMap { $0 }.max { $0.percent() < $1.percent() } }

    func mood(for shown: LimitWindow?) -> DotMood {
        let pct = shown?.percent() ?? 0
        let out = shown.map { if case .reachesLimit(let at) = forecast($0), at > Date() { true } else { false } } ?? false
        if pendingApprovals.contains(where: { $0.risk != nil }) { return .risky }
        if needsYou || !pendingApprovals.isEmpty { return .needs }
        if pct >= LimitWindow.full { return .reached }
        if pct >= Notifier.warnAt { return out ? .runsOut : .warn }
        return count(.busy) > 0 ? .working : .idle
    }
    func count(_ state: LiveSession.State) -> Int { live.filter { $0.state == state && !$0.isLeftover }.count }

    private(set) var usageIsAccount = false

    /// The latest reset the shown numbers haven't caught up with. Until a new reading comes, the 0% is a guess:
    /// Claude may have run on another device since.
    var passedReset: Date? { usage?.windows.compactMap(\.resetsAt).filter { $0 <= Date() }.max() }

    /// A check can still bring new numbers (signed in, login not expired).
    var canCheckUsage: Bool { accountStatus != .signedOut && accountStatus != .expired }

    var usageSourceText: String {
        let when = usage.map { " · checked \(Fmt.ago($0.updatedAt))" } ?? ""
        switch accountStatus {
        case .signedOut?: return "Not signed in to Claude Code"
        case .expired?: return "Your login expired. Open Claude Code once to fix it."
        case .rateLimited?: return "Anthropic is limiting checks. Next one in \(max(1, Int(lastAccountFetch.addingTimeInterval(accountBackoff).timeIntervalSinceNow / 60))) min."
        case .failed?: return "Couldn't reach Anthropic. Showing this Mac's last numbers" + when
        case .ok?, nil:
            guard usage != nil else { return "None yet. They arrive with your next Claude Code message." }
            return (usageIsAccount ? "From Anthropic, for the whole account" : "From Claude Code on this Mac") + when
        }
    }

    var barSummary: String {
        var parts: [String] = []
        if let w = usage?.fiveHour { parts.append("5-hour limit \(Int(w.percent().rounded()))%") }
        if let w = usage?.weekly { parts.append("weekly \(Int(w.percent().rounded()))%") }
        if let at = runsOut { parts.append("runs out at \(Fmt.clock(at)) at this pace") }
        parts.append("\(Fmt.count(live.count, "session")) running")
        let waiting = count(.blocked)
        if waiting > 0 { parts.append("\(waiting) waiting for you") }
        return parts.joined(separator: " · ")
    }
    var emptySessions: [HistorySession] { closedAll.filter(\.isEmpty) }
    var duplicateNames: Set<String> {
        var seen = Set<String>(), dupes = Set<String>()
        for h in history where !seen.insert(h.name).inserted { dupes.insert(h.name) }
        return dupes
    }

    func forecast(_ w: LimitWindow) -> Forecast { forecasts[w.key] ?? .unknown }

    var lastHour: SharedUse.Split {
        SharedUse.split(samples, key: "five_hour", since: Date().addingTimeInterval(-3600), activeMinutes: recentUse.activeMinutes)
    }

    var usageNote: String? {
        let h = lastHour
        guard h.others >= 1 else { return nil }
        if h.mine == 0 { return "All of the last hour's use came from another device: your phone, the web or another computer" }
        return "\(h.others >= h.mine ? "Most" : "Some") of the last hour's use came from another device: your phone, the web or another computer"
    }

    // The one that resets last is when work can go on. It counts as used up for a minute past its
    // reset, so "continue" doesn't race the server's clock.
    var limitHit: LimitWindow? {
        usage?.windows.filter { $0.percent(at: Date().addingTimeInterval(-60)) >= LimitWindow.full }.max { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
    }

    func isStoppedAtLimit(_ s: LiveSession) -> Bool {
        s.state == .idle && recentUse.stoppedAtLimit.contains(s.sessionId)
    }

    func toggleContinue(_ s: LiveSession) {
        if continueQueue.remove(s.sessionId) == nil {
            continueQueue.insert(s.sessionId)
            if limitHit == nil { Task { await continueQueued() } }
        }
    }

    func recheckLimits() {
        guard let u = usage else { return }
        notifier.usageChanged(u, forecast: forecast, note: usageNote, canSwitch: switchCandidates.count)
    }

    var switchCandidates: [LiveSession] {
        live.filter { s in
            s.state == .idle && typingBlockers[s.sessionId] == nil && s.kind == .interactive
                && (history.first { $0.sessionId == s.sessionId }?.model.map { $0.contains("opus") || $0.contains("fable") } ?? false)
        }
    }

    func switchToSonnet() {
        let targets = switchCandidates
        guard let cli, !targets.isEmpty else { return }
        Task {
            let withFiles = targets.compactMap { s in history.first { $0.sessionId == s.sessionId }.map { (s, transcript: $0.fileURL) } }
            let errors = await cli.switchModel(withFiles, to: "sonnet")
            await refreshHistory()   // so the switched sessions stop counting as Opus before their next reply
            let done = targets.count - errors.count
            if let (s, e) = errors.first {
                let why = e.localizedDescription.replacingOccurrences(of: s.name, with: displayName(s))
                let which = errors.count > 1 ? " Couldn't type into \(errors.map { displayName($0.0) }.joined(separator: ", "))." : ""
                banner = Banner(text: "Switched \(done) of \(targets.count).\(which) \(why)", isError: true)
            } else {
                banner = Banner(text: "Switched \(Fmt.count(done, "session")) to Sonnet.")
            }
        }
    }

    private func refreshRecentUse() async {
        lastRecentUse = Date()
        let files = Dictionary(live.compactMap { s in history.first { $0.sessionId == s.sessionId }.map { (s.sessionId, $0.fileURL) } },
                               uniquingKeysWith: { a, _ in a })
        let since = Date().addingTimeInterval(-3600)
        let r = await Task.detached { RecentUse.load(files, since: since) }.value
        if r != recentUse { recentUse = r }
        let queue = continueQueue.filter { id in live.contains { $0.sessionId == id } && r.stoppedAtLimit.contains(id) }
        if queue != continueQueue { continueQueue = queue }
    }

    private func continueQueued() async {
        guard let cli, limitHit == nil, !continueQueue.isEmpty else { return }
        let targets = live.filter { continueQueue.contains($0.sessionId) }
        continueQueue = []
        var done: [String] = [], failed: [String] = []
        for s in targets {
            do { try await cli.send("continue", to: s); done.append(displayName(s)) } catch { failed.append(displayName(s)) }
        }
        notifier.continued(done: done, failed: failed)
        lastRecentUse = .distantPast
    }

    var runsOut: Date? {
        ["five_hour", "seven_day"].compactMap { if case .reachesLimit(let at) = forecasts[$0], at > Date() { at } else { nil } }.min()
    }

    func lastPrompt(_ sessionId: String) -> String {
        history.first { $0.sessionId == sessionId }?.lastPrompt ?? ""
    }

    // Off the main thread: a check under Desktop or Documents waits for macOS's access prompt.
    private func updateRecentFolders() {
        let paths = live.map(\.cwd) + history.map(\.cwd)
        Task {
            let folders = await Task.detached {
                var seen = Set<String>(), folders: [String] = []
                // A Claude Code worktree (<project>/.claude/worktrees/<name>) counts as its project, so it never shows up as a look-alike chip.
                for path in paths where folders.count < 8 {
                    let cwd = path.range(of: "/.claude/worktrees/").map { String(path[..<$0.lowerBound]) } ?? path
                    if seen.insert(cwd).inserted && FileManager.default.fileExists(atPath: cwd) { folders.append(cwd) }
                }
                return folders
            }.value
            if folders != recentFolders { recentFolders = folders }
        }
    }

    /// Session files and usage every call. `claude agents` (which starts a process) every 5 s while
    /// a window is open, otherwise once a minute or when a session starts/stops. History once a minute.
    /// Timer, watchers and hook events all call this; a call during a run folds into one rerun after it.
    func refresh(history forceHistory: Bool = false, agents forceAgents: Bool = false) async {
        if refreshRunning {
            rerun = ((rerun?.history ?? false) || forceHistory, (rerun?.agents ?? false) || forceAgents)
            return
        }
        refreshRunning = true
        defer { refreshRunning = false }
        var next: (history: Bool, agents: Bool)? = (forceHistory, forceAgents)
        while let (h, a) = next {
            await refreshOnce(history: h, agents: a)
            next = rerun
            rerun = nil
        }
    }

    private func refreshOnce(history forceHistory: Bool, agents forceAgents: Bool) async {
        // `claude agents` starts a process each time. The sessions folder watcher asks for it when a session starts or
        // ends; between those it's needed only while a window shows sessions, or for background sessions, which can run
        // without a file in that folder.
        let agentsEvery: TimeInterval? = menuOpen || detailsOpen ? 5 : live.contains { $0.kind == .background && !$0.isLeftover } ? 60 : nil
        let agentsDue = lastAgentsFetch == .distantPast || agentsEvery.map { Date().timeIntervalSince(lastAgentsFetch) >= $0 } ?? false
        if let cli, forceAgents || agentsDue {
            lastAgentsFetch = Date()
            lastAgents = await cli.listAgentsJSON()
        }
        // A question, plan or risky-word card holds Claude Code's own dialog back, so the session reports itself working
        // while it waits for you. Once it moves to the terminal, it's waiting there until a tool event says otherwise.
        let held = Set(approvals.filter { $0.movesToTerminalAt != nil && outcomes[$0.id] == nil }.map(\.sessionId))
        let inTerminal = Set(terminalPending.map(\.request).filter { $0.kind != .permission }.map(\.sessionId))
        let next = LiveSessions.load(paths, agentsJSON: lastAgents).map { s -> LiveSession in
            guard s.state == .busy, held.contains(s.sessionId) || inTerminal.contains(s.sessionId) else { return s }
            var s = s
            s.state = .blocked
            s.waitingFor = held.contains(s.sessionId) ? "your answer" : "your answer in the terminal"
            return s
        }.sorted { $0.startedAt > $1.startedAt }
        for sid in held { cardSeen[sid] = Date() }
        // A session working in a terminal here gets the account's numbers with each reply, on its status line.
        if next.contains(where: { $0.state == .busy && $0.kind == .interactive }) { lastBusyHere = Date() }
        if next != live {
            let now = Date()
            let before = Dictionary(live.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
            for s in next where s.state == .idle && before[s.sessionId].map({ $0.state != .idle }) == true {
                stuck[s.sessionId] = nil
                guard let start = busySince[s.sessionId] else { continue }
                finishes[s.sessionId] = Finish(at: now, took: now.timeIntervalSince(start), counts: away[s.sessionId]?.counts, busySince: start)
            }
            notifier.sessionsChanged(from: live, to: next, name: displayName)
            // A prompt mid-task is still the same task, as in the Done alert, so its start survives until idle.
            busySince = Dictionary(next.filter { $0.state != .idle }.map { ($0.sessionId, busySince[$0.sessionId] ?? now) }, uniquingKeysWith: { a, _ in a })
            let blocked = Dictionary(next.filter { $0.state == .blocked && !$0.isLeftover }
                .map { ($0.sessionId, blockedSince[$0.sessionId] ?? now) }, uniquingKeysWith: { a, _ in a })
            // A wait with no card (answering here is off, or a prompt Heydot can't answer) still kept Claude waiting.
            for sid in Set(approvals.map(\.sessionId)) { cardSeen[sid] = now }
            for (sid, since) in blockedSince where blocked[sid] == nil {
                defer { blockedWhat[sid] = nil }
                guard cardSeen[sid].map({ $0 < since.addingTimeInterval(-3) }) ?? true, now.timeIntervalSince(since) >= 3 else { continue }
                let s = before[sid], what = blockedWhat[sid]
                record(LogEntry(kind: .wait, since: since, sessionId: sid, name: s.map(displayName) ?? "", cwd: s?.cwd ?? "",
                                tool: what?.tool, asked: what.map { String($0.detail.prefix(300)) } ?? s?.waitingFor,
                                answer: "Answered in the terminal", via: .terminal,
                                risk: what.flatMap { $0.tool == "Bash" ? Risk.of(command: $0.detail) : nil }))
            }
            for sid in blocked.keys where blockedSince[sid] == nil { snapshotWait(sid) }
            blockedSince = blocked
            live = next
            activity = activity.filter { id, _ in next.contains { $0.sessionId == id } }
            away = away.filter { id, _ in next.contains { $0.sessionId == id } }
            modes = modes.filter { id, _ in before[id] == nil || next.contains { $0.sessionId == id } }
            // The Done alert has taken this task's counts by now; the next task starts from zero.
            for s in next where s.state == .idle && before[s.sessionId].map({ $0.state != .idle }) == true { taskCounts[s.sessionId] = nil }
            // Idle again with a card still owed to the terminal: it was turned down there.
            for s in next where s.state == .idle { settleFromTranscript(s.sessionId) }
            for (r, _) in terminalPending where !next.contains(where: { $0.sessionId == r.sessionId }) { settleFromTranscript(r.sessionId, ended: true) }
            taskCounts = taskCounts.filter { id, _ in next.contains { $0.sessionId == id } }
            sendQueuedReplies()
            updateAwake()
            updateRecentFolders()
            lookUp(next)
        }
        let ctx = Dictionary(live.compactMap { s in
            ContextUsage.load(paths, sessionId: s.sessionId).map { (s.sessionId, $0) } }, uniquingKeysWith: { a, _ in a })
        if ctx != context { context = ctx }
        dropAnsweredElsewhere()
        await refreshUsage()
        if !Power.shared.screenOff { writeWidget() }
        let historyEvery: TimeInterval = Power.shared.saving || Power.shared.screenOff ? 300 : 60
        if forceHistory || Date().timeIntervalSince(lastHistoryScan) > historyEvery { await refreshHistory() }
        if Date().timeIntervalSince(lastRecentUse) > (live.contains { $0.state == .busy } ? 20 : 60) { await refreshRecentUse() }
        if live.contains(where: { $0.state == .busy }), Date().timeIntervalSince(lastStuckCheck) >= 20 { await checkStuck() }
    }

    // MARK: Permission mode

    /// nil in the default mode, where Claude asks before anything risky.
    func modeLabel(_ sid: String) -> (title: String, help: String)? {
        switch modes[sid] ?? history.first(where: { $0.sessionId == sid })?.permissionMode {
        case "acceptEdits": ("Accept edits", "Claude edits files and runs file commands in this folder without asking. Other commands still ask.")
        case "plan": ("Plan", "Claude plans first and asks before changing anything.")
        case "auto": ("Auto", "Claude Code decides which commands are safe to run without asking.")
        case "bypassPermissions": ("Bypass", "Claude runs everything without asking. No prompts come here.")
        case "dontAsk": ("Don't ask", "Anything not already allowed is refused without asking.")
        default: nil
        }
    }

    /// The hook Claude Code runs is a copy; keep it the same as the one inside this app, so new fields arrive without a reinstall.
    private func syncHookScript() {
        let installed = paths.appDir.appendingPathComponent("hook.py")
        guard let bundled = Bundle.main.url(forResource: "hook", withExtension: "py"),
              FileManager.default.fileExists(atPath: installed.path),
              let new = try? Data(contentsOf: bundled), (try? Data(contentsOf: installed)) != new else { return }
        try? new.write(to: installed, options: .atomic)
    }

    // MARK: Widget

    @ObservationIgnored private var lastWidget: WidgetSnapshot?
    @ObservationIgnored private var lastWidgetReload = Date.distantPast

    /// Rewrites widget.json only when what it shows changed, then asks WidgetKit to redraw.
    private func writeWidget() {
        // Sessions that need you first, so the widget's few rows never hide one.
        let sessions = live.filter { !$0.isLeftover }.sorted { Self.widgetRank($0.state) < Self.widgetRank($1.state) }.prefix(6).map { s -> WidgetSnapshot.Session in
            let a = activity[s.sessionId]
            let doing = a.flatMap { a in a.tool.map { t in a.detail.map { "\(t): \($0.split(separator: "\n").first ?? "")" } ?? t } }
            switch s.state {
            case .blocked:
                let card = approvals.first { $0.sessionId == s.sessionId }
                return .init(name: displayName(s), state: .waiting, detail: card.map { $0.kind == .permission ? "Wants to run \($0.detail.split(separator: "\n").first ?? "")" : "Asks you something" } ?? "Waiting for you")
            case .busy: return .init(name: displayName(s), state: .working, detail: doing ?? "Working")
            case .idle: return .init(name: displayName(s), state: .idle, detail: "Idle")
            }
        }
        let snap = WidgetSnapshot(fiveHour: usage?.fiveHour?.percent(), weekly: usage?.weekly?.percent(), resetsAt: usage?.fiveHour?.resetsAt,
                                  sessions: Array(sessions))
        guard snap.sessions != lastWidget?.sessions || snap.fiveHour != lastWidget?.fiveHour || snap.weekly != lastWidget?.weekly else { return }
        // WidgetKit rations redraws per day: a new tool line alone ("Bash: npm test") waits a minute; states and limits go at once.
        let changed = snap.sessions.map(\.state) != lastWidget?.sessions.map(\.state) || snap.fiveHour.map { Int($0) } != lastWidget?.fiveHour.map { Int($0) }
            || snap.weekly.map { Int($0) } != lastWidget?.weekly.map { Int($0) }
        guard changed || Date().timeIntervalSince(lastWidgetReload) >= 60 else { return }
        lastWidget = snap
        lastWidgetReload = Date()
        snap.save(paths.appDir.appendingPathComponent(WidgetSnapshot.fileName))
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Looks stuck

    /// Needs you, then working, then idle: a small widget shows only the first few.
    private static func widgetRank(_ s: LiveSession.State) -> Int { s == .blocked ? 0 : s == .idle ? 2 : 1 }

    private func checkStuck() async {
        lastStuckCheck = Date()
        let busy = live.filter { $0.state == .busy && !$0.isLeftover }
        let files = busy.compactMap { s in history.first { $0.sessionId == s.sessionId }.map { (s.sessionId, $0.fileURL) } }
        let (known, previous) = (stuckSizes, stuck)
        // A transcript that hasn't grown can't have a new failure, so only the ones that changed are read again.
        let (found, sizes) = await Task.detached {
            var found: [String: Stuck] = [:], sizes: [String: Int] = [:]
            for (id, url) in files {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                sizes[id] = size
                if known[id] == size { found[id] = previous[id] } else { found[id] = Stuck.check(url) }
            }
            return (found, sizes)
        }.value
        stuckSizes = sizes
        let now = found.filter { ignoredStuck[$0.key] != $0.value.key }
        if now != stuck { stuck = now }
        for (sid, st) in now where alertedStuck[sid] != st.key {
            alertedStuck[sid] = st.key
            if let s = live.first(where: { $0.sessionId == sid }) { notifier.stuck(s, name: displayName(s), st) }
        }
    }

    func ignoreStuck(_ sid: String) {
        ignoredStuck[sid] = stuck[sid]?.key
        stuck[sid] = nil
    }

    // MARK: While you were away

    private func buildRecap() {
        let gone = Date().timeIntervalSince(lastLooked)
        guard gone >= 600 else { recap = nil; return }
        var lines: [Recap.Line] = []
        for s in live where !s.isLeftover {
            let name = displayName(s)
            if let f = finishes[s.sessionId], f.at > lastLooked, s.state != .busy {
                let text = ["Finished after \(Fmt.duration(f.took))", f.counts].compactMap { $0 }.joined(separator: " · ")
                lines.append(.init(id: s.sessionId, kind: .finished, name: name, text: text))
            } else if s.state == .blocked {
                let card = approvals.first { $0.sessionId == s.sessionId && outcomes[$0.id] == nil }
                let since = card?.receivedAt ?? blockedSince[s.sessionId] ?? Date()
                let what = card.map { $0.kind == .permission ? "wants to run \($0.detail.split(separator: "\n").first.map(String.init) ?? $0.toolName)" : $0.kind == .plan ? "has a plan for you" : "asks you something" }
                lines.append(.init(id: s.sessionId, kind: .waiting, name: name,
                                   text: "Waited \(Fmt.duration(Date().timeIntervalSince(since))) on you" + (what.map { " · \($0)" } ?? "")))
            } else if s.state == .busy, let start = busySince[s.sessionId] {
                let doing = activity[s.sessionId].flatMap { a in a.tool.map { t in a.detail.map { "\(t): \($0)" } ?? t } }
                lines.append(.init(id: s.sessionId, kind: .working, name: name,
                                   text: ["Still working · \(Fmt.duration(Date().timeIntervalSince(start)))", doing].compactMap { $0 }.joined(separator: " · ")))
            }
        }
        guard lines.contains(where: { $0.kind != .working }) else { recap = nil; return }
        let order: [Recap.Line.Kind: Int] = [.waiting: 0, .finished: 1, .working: 2]
        recap = Recap(away: gone, lines: lines.sorted { order[$0.kind]! < order[$1.kind]! })
        // Commits made while away, counted from each finished session's folder.
        let finished = lines.filter { $0.kind == .finished }.compactMap { l in live.first { $0.sessionId == l.id }.map { (l.id, $0.cwd, finishes[l.id]?.busySince ?? lastLooked) } }
        Task {
            let commits = await Task.detached { Dictionary(finished.compactMap { id, cwd, since in Git.commits(cwd, since: since).map { (id, $0) } }, uniquingKeysWith: { a, _ in a }) }.value
            guard var r = recap else { return }
            r.lines = r.lines.map { l in commits[l.id].map { n in n > 0 ? .init(id: l.id, kind: l.kind, name: l.name, text: l.text + " · \(Fmt.count(n, "commit"))") : l } ?? l }
            recap = r
        }
    }

    func dismissRecap() { recap = nil; lastLooked = Date() }

    /// /clear starts a new transcript whose first command is /clear. The one it replaced is in the same folder, under the
    /// same name, and was last written within a couple of minutes of it.
    static func clearedConversations(_ history: [HistorySession]) -> Set<String> {
        var out = Set<String>()
        for after in history where after.startsWithClear {
            guard let start = after.firstAt else { continue }
            let earlier = history.filter { $0.sessionId != after.sessionId && $0.cwd == after.cwd && $0.name == after.name
                && abs($0.lastActive.timeIntervalSince(start)) < 120 }
            if let match = earlier.min(by: { abs($0.lastActive.timeIntervalSince(start)) < abs($1.lastActive.timeIntervalSince(start)) }) {
                out.insert(match.sessionId)
            }
        }
        return out
    }

    @ObservationIgnored private var lookupNext: [LiveSession]?
    @ObservationIgnored private var lookupRunning = false

    // Reading a folder under Desktop or Documents blocks until macOS's access prompt is answered, so branches and
    // window checks run beside the refresh instead of holding up sessions, usage and history. Only the newest list waits.
    private func lookUp(_ sessions: [LiveSession]) {
        lookupNext = sessions
        guard !lookupRunning else { return }
        lookupRunning = true
        Task {
            while let next = lookupNext {
                lookupNext = nil
                let (blockers, br) = await Task.detached {
                    (Dictionary(next.compactMap { s in ClaudeCLI.typingBlocker(s).map { (s.sessionId, $0) } },
                                uniquingKeysWith: { a, _ in a }),
                     Dictionary(next.compactMap { s in Git.branch(s.cwd).map { (s.cwd, $0) } }, uniquingKeysWith: { a, _ in a }))
                }.value
                if blockers != typingBlockers { typingBlockers = blockers }
                if br != branches { branches = br }
            }
            lookupRunning = false
        }
    }

    /// Limit warnings must not wait behind session work (a slow `claude agents`, a folder-access prompt),
    /// so the timer also runs this on its own.
    private func refreshUsage() async {
        guard !usageRunning else { return }
        usageRunning = true
        defer { usageRunning = false }
        // Someone else signed in here: their limits are new numbers, not stale ones.
        let account = ClaudeAccount.current()
        if account != lastAccount {
            lastAccount = account
            usage = nil
            accountStatus = nil
            lastAccountFetch = .distantPast
        }
        // The status line carries the whole account's numbers as of a session's last reply. Idle sessions keep rewriting
        // it with those, so the file's date says nothing: a reading is as new as the last reply on this Mac.
        let asOf = [lastBusyHere, lastReplyHere].compactMap { $0 }.max()
        let local = UsageSnapshot.load(paths).map { s in asOf.map { s.dated(min(s.updatedAt, $0)) } ?? s }
        // Expired: look each minute whether Claude Code has renewed it, and check straight away once it has.
        if accountStatus == .expired, Date().timeIntervalSince(lastLoginLook) >= 60 {
            lastLoginLook = Date()
            if await Task.detached(operation: { AccountUsage.loginValid }).value { lastAccountFetch = .distantPast }
        }
        if UsageCheck.due(now: Date(), lastCheck: lastAccountFetch, backoff: accountBackoff, localAsOf: asOf,
                          reset: passedReset, screenOff: Power.shared.screenOff) {
            lastAccountFetch = Date()
            var r = await AccountUsage.fetch()
            // ponytail: the endpoint allows about one request per 10 minutes per login (measured); Claude Code's
            // own /usage shares it, so ask at most that often and back off further after a 429.
            accountBackoff = r == .rateLimited ? min(max(accountBackoff * 2, 1200), 1800) : 0
            if r == .expired, Date().timeIntervalSince(lastLoginCheck) > 600 {
                lastLoginCheck = Date()
                if await AccountUsage.renewLogin() { r = await AccountUsage.fetch() }
            }
            // A first failure is usually Wi-Fi not back after waking: try again in a minute, not ten. Repeated ones wait.
            if r == .failed, accountStatus != .failed { lastAccountFetch = Date().addingTimeInterval(60 - UsageCheck.gap) }
            if r != accountStatus { accountStatus = r }
        }
        // Both cover every Mac on the login; the newer reading wins.
        var u = local
        var fromAccount = false
        if case .ok(let a) = accountStatus, a.updatedAt > (local?.updatedAt ?? .distantPast) { u = a; fromAccount = true }
        if fromAccount != usageIsAccount { usageIsAccount = fromAccount }
        u = u?.keepingNewest(usage)
        let usageChanged = u != usage
        if usageChanged {
            usage = u
            if let u { samples = usageLog.record(u, existing: samples) }
        }
        if usageChanged || Date().timeIntervalSince(lastForecast) >= 60 {
            lastForecast = Date()
            let f = Dictionary(uniqueKeysWithValues: (u?.windows ?? []).map { ($0.key, Forecast.compute($0, samples: samples)) })
            if f != forecasts { forecasts = f }
        }
        // Alerts wait for the first history scan (offering the switch needs each session's model), but
        // never long: a folder-access prompt can hold the session scan up indefinitely.
        if let u, historyLoaded || Date().timeIntervalSince(launched) > 15, usageChanged || !alertsChecked {
            alertsChecked = true
            notifier.usageChanged(u, forecast: forecast, note: usageNote, canSwitch: switchCandidates.count)
        }
        if !continueQueue.isEmpty, limitHit == nil { await continueQueued() }
    }

    func refreshHistory() async {
        lastHistoryScan = Date()
        let scanner = self.scanner
        let h = await Task.detached { scanner.scan() }.value
        if h != history {
            history = h
            lastReplyHere = h.compactMap(\.lastAt).max()
            updateRecentFolders()
            let found = Self.clearedConversations(h)
            if found != beforeClear { beforeClear = found }
            // Modes of sessions that ended while Heydot was closed.
            let recent = Set(h.filter { $0.lastActive > Date().addingTimeInterval(-86400) }.map(\.sessionId))
            modes = modes.filter { liveIds.contains($0.key) || recent.contains($0.key) }
        }
        if !historyLoaded {
            historyLoaded = true
            // Which sessions here were active decides whether alerts blame another device, so read that first.
            await refreshRecentUse()
            recheckLimits()
        }
        if UserDefaults.standard.bool(forKey: "autoCleanLeftovers"), Date().timeIntervalSince(lastAutoClean) > 86400 {
            lastAutoClean = Date()
            await cleanLeftovers(quiet: true)
        }
    }

    private func watch(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.watchFired(sessions: dir == self?.paths.sessionsDir) }
        }
        src.setCancelHandler { Darwin.close(fd) }
        src.resume()
        watchers.append(src)
    }

    /// A burst of file events (one write per session file) becomes one refresh 0.5 s after the first.
    private func watchFired(sessions: Bool) {
        watchSessions = watchSessions || sessions
        guard watchTask == nil else { return }
        watchTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let sessions = watchSessions
            (watchSessions, watchTask) = (false, nil)
            await refresh(history: sessions, agents: sessions)
        }
    }

    func openSession(id: String) {
        if let s = live.first(where: { $0.sessionId == id }) { open(s) }
        else if let h = history.first(where: { $0.sessionId == id }) { resumeInTerminal(h) }
    }

    private func perform(_ id: String, success: String? = nil, undo: (@MainActor () -> Void)? = nil,
                         _ body: @escaping (ClaudeCLI) async throws -> Void) {
        Task { await run(id, success: success, undo: undo, body) }
    }

    /// perform, awaited: true when it worked.
    @discardableResult
    private func run(_ id: String, success: String? = nil, undo: (@MainActor () -> Void)? = nil,
                     _ body: @escaping (ClaudeCLI) async throws -> Void) async -> Bool {
        guard let cli else { return false }
        working.insert(id)
        defer { working.remove(id) }
        var ok = false
        do {
            try await body(cli)
            ok = true
            if let success { banner = Banner(text: success, actionTitle: undo == nil ? nil : "Undo", action: undo) }
        } catch let ClaudeCLI.Failure.untrusted(folder) {
            banner = Banner(text: ClaudeCLI.Failure.untrusted(folder: folder).errorDescription ?? "", isError: true,
                            actionTitle: "Open in \(TerminalApp.current.title)") { [weak self] in
                self?.openTerminal(ClaudeCLI.ShellLine.new(cwd: folder, name: ""), folder: folder)
            }
        } catch {
            banner = Banner(text: error.localizedDescription, isError: true)
        }
        await refresh(history: true)
        return ok
    }

    func stop(_ s: LiveSession) {
        if s.isLeftover {
            perform(s.sessionId, success: "Removed \(displayName(s)). Its history is still in Recent.") { try await $0.stop(s) }
            return
        }
        guard let wt = ClaudeCLI.worktree(s.cwd) else {
            perform(s.sessionId, success: "Stopped \(displayName(s)).", undo: { [weak self] in
                self?.openTerminal(ClaudeCLI.ShellLine.resume(s.sessionId, cwd: s.cwd), folder: s.cwd)
            }) { try await $0.stop(s) }
            return
        }
        let name = displayName(s)
        Task {
            guard await run(s.sessionId, { try await $0.stop(s) }) else { return }
            let removed = await Task.detached { ClaudeCLI.removeWorktreeIfClean(s.cwd) }.value
            banner = Banner(text: removed ? "Stopped \(name) and removed its worktree. It had no changes."
                                          : "Stopped \(name). Its worktree has changes, so it's kept in \(Fmt.shortPath(s.cwd)).",
                            actionTitle: "Undo") { [weak self] in
                self?.openTerminal(removed ? "cd \(ClaudeCLI.quote(wt.project)) && claude --worktree \(ClaudeCLI.quote(wt.name)) --resume \(ClaudeCLI.quote(s.sessionId))"
                                             : ClaudeCLI.ShellLine.resume(s.sessionId, cwd: s.cwd), folder: s.cwd)
            }
            await refresh(history: true)
        }
    }

    /// Phone on: a terminal session gets /remote-control typed into it and keeps running on the Mac.
    /// A background session has no window, so it reopens in iTerm/Terminal with remote control on.
    func phoneOn(_ s: LiveSession) {
        let name = displayName(s)
        if s.kind == .interactive {
            perform(s.sessionId, success: "\(name) is on your phone and still open on your Mac.") { try await $0.setPhone(s, on: true) }
        } else {
            perform(s.sessionId, success: "\(name) is open in \(TerminalApp.current.title) and on your phone.") { try await $0.openWithPhone(s) }
        }
    }

    func phoneOff(_ s: LiveSession) {
        perform(s.sessionId, success: "\(displayName(s)) is off your phone and still running on your Mac.") { try await $0.setPhone(s, on: false) }
    }

    func clearContext(_ s: LiveSession) {
        let name = displayName(s)
        perform(s.sessionId, success: "\(name) is starting fresh.", undo: { [weak self] in
            guard let self, let now = self.live.first(where: { $0.pid == s.pid && $0.pid != nil }) else { return }
            self.perform(now.sessionId, success: "Brought back \(name)'s conversation.") { try await $0.resumeHere(now, id: s.sessionId) }
        }) { try await $0.clear(s) }
    }

    func compact(_ s: LiveSession) {
        perform(s.sessionId, success: "Compacting \(displayName(s)). Its context bar updates when it's done.") { try await $0.compact(s) }
    }

    func setMenuHotkey(_ key: MenuHotkey?) {
        UserDefaults.standard.set(key?.stored, forKey: MenuHotkey.key)
        menuHotkeyFailed = !hotkeys.setMenuKey(key)
    }

    /// While Settings records a new one, so pressing the current key is captured instead of opening the menu.
    func pauseMenuHotkey() { _ = hotkeys.setMenuKey(nil) }

    func rename(_ s: LiveSession, to name: String) {
        perform(s.sessionId, success: "Renamed to \(name).") { try await $0.rename(s, to: name) }
    }

    func rename(_ h: HistorySession, to name: String) {
        do {
            try HistoryScanner.rename(h, to: name)
            banner = Banner(text: "Renamed to \(name).")
        } catch { banner = Banner(text: "Couldn't rename it. \(error.localizedDescription)", isError: true) }
        Task { await refreshHistory() }
    }

    /// Running sessions named by Claude Code ("personal-a8") show the session's title instead,
    /// the same one the closed list uses. Names you set yourself are kept.
    func displayName(_ s: LiveSession) -> String {
        guard s.nameIsDerived, let h = history.first(where: { $0.sessionId == s.sessionId }), h.name != h.shortId else { return s.name }
        return h.name
    }

    /// False when it didn't start, so the form keeps what you typed.
    @discardableResult
    func newOnPhone(folder: String, name: String, worktree: Bool = false, prompt: String = "") async -> Bool {
        await run("new", success: "Started a session in \(Fmt.folderTitle(folder))\(worktree ? ", in its own worktree" : ""). It's on your phone now.") {
            try await $0.newOnPhone(cwd: folder, name: name, worktree: worktree, prompt: prompt)
        }
    }

    func newInTerminal(folder: String, name: String, worktree: Bool = false, prompt: String = "") {
        openTerminal(ClaudeCLI.ShellLine.new(cwd: folder, name: name, worktree: worktree, prompt: prompt), folder: folder)
    }
    func resumeInTerminal(_ h: HistorySession) { openTerminal(ClaudeCLI.ShellLine.resume(h.sessionId, cwd: h.cwd), folder: h.cwd) }

    func open(_ s: LiveSession) {
        Task {
            if s.kind == .interactive, let pid = s.pid, await ClaudeCLI.focusTerminal(pid: pid, cwd: s.cwd) { return }
            openTerminal(ClaudeCLI.ShellLine.attach(s.shortId), folder: s.cwd)
        }
    }

    /// Beside the project's other sessions, when `folder` has any open in a terminal.
    func openTerminal(_ line: String, folder: String? = nil) {
        let near = folder.map { f in live.filter { $0.kind == .interactive && ClaudeCLI.project($0.cwd) == ClaudeCLI.project(f) }.compactMap(\.pid) } ?? []
        do { try cli?.openInTerminal(line, near: near) } catch { banner = Banner(text: error.localizedDescription, isError: true) }
    }

    // MARK: Reply

    func lastReplyLine(_ sid: String) async -> String? {
        guard let url = history.first(where: { $0.sessionId == sid })?.fileURL else { return nil }
        return await Task.detached { SessionDetail.lastReplyLine(url) }.value
    }

    /// Typed into the session's iTerm tab like /rename, with the same checks: never mixed into a
    /// draft, never into a question. A working session gets it once it's idle again.
    func reply(_ s: LiveSession, _ text: String) {
        let t = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let name = displayName(s), sid = s.sessionId
        if s.state == .busy {
            queuedReplies[sid] = t
            banner = Banner(text: "Queued. It goes to \(name) when it finishes.", actionTitle: "Cancel") { [weak self] in
                self?.queuedReplies[sid] = nil
            }
            return
        }
        away[sid] = nil
        perform(sid, success: "Sent to \(name).") { try await $0.send(t, to: s) }
    }

    private func sendQueuedReplies() {
        for (sid, text) in queuedReplies {
            guard let s = live.first(where: { $0.sessionId == sid }) else {
                queuedReplies[sid] = nil
                banner = Banner(text: "That session ended before your reply went out.", isError: true)
                continue
            }
            guard s.state == .idle else { continue }
            queuedReplies[sid] = nil
            reply(s, text)
        }
    }

    // MARK: Keep awake

    /// Holds off idle sleep (the display may still sleep) while any session is working.
    func updateAwake() {
        let want = UserDefaults.standard.bool(forKey: Self.keepAwakeKey) && count(.busy) > 0 || queued.contains(where: \.keepAwake)
        if want, awake == nil {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Claude Code is working" as CFString, &id) == kIOReturnSuccess { awake = id }
        } else if !want, let id = awake {
            IOPMAssertionRelease(id)
            awake = nil
        }
    }

    func setKeepAwake(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.keepAwakeKey)
        updateAwake()
    }

    var keepsAwake: Bool { awake != nil }

    // MARK: Start when the limit resets

    func queueStart(folder: String, name: String, prompt: String, worktree: Bool, phone: Bool, keepAwake: Bool) {
        guard let at = limitHit?.resetsAt else { return }
        queued.append(QueuedStart(folder: folder, name: name, prompt: prompt, worktree: worktree, phone: phone, at: at, keepAwake: keepAwake))
        QueuedStart.save(queued)
        updateAwake()
        banner = Banner(text: "Queued. \(Fmt.folderTitle(folder)) starts at \(Fmt.clock(at)), when the limit resets.")
    }

    func cancelQueued(_ id: UUID) {
        queued.removeAll { $0.id == id }
        QueuedStart.save(queued)
        updateAwake()
    }

    /// Starts each queued session once its reset has passed and the limit really is back (a minute's grace, see limitHit).
    private func startDueQueued() {
        guard !queued.isEmpty, limitHit == nil else { return }
        let due = queued.filter { $0.at <= Date() }
        guard !due.isEmpty else { return }
        queued.removeAll { q in due.contains { $0.id == q.id } }
        QueuedStart.save(queued)
        updateAwake()
        for q in due {
            if q.phone { Task { await newOnPhone(folder: q.folder, name: q.name, worktree: q.worktree, prompt: q.prompt) } }
            else { newInTerminal(folder: q.folder, name: q.name, worktree: q.worktree, prompt: q.prompt) }
        }
        notifier.queuedStarted(due.map { Fmt.folderTitle($0.folder) })
    }

    // MARK: Test my setup

    /// Runs the installed hook with a harmless permission prompt, exactly as Claude Code would.
    /// Its card arriving proves hook → socket → app; the hook printing the answer proves app → hook → Claude Code.
    func sendTestPrompt() {
        guard approvalsOn else { banner = Banner(text: "Turn on answering prompts in Settings → General first.", isError: true, hint: true); return }
        testProcess?.cancel()
        setupTest = SetupTest()
        let hook = paths.appDir.appendingPathComponent("hook.py").path
        let payload: [String: Any] = ["session_id": Self.testSessionId, "cwd": Fmt.home, "tool_name": "Bash",
                                      "tool_input": ["command": "echo \"hello from the hook\"", "description": "A test prompt from Heydot. Nothing runs."]]
        let input = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        testProcess = Task {
            // The hook is run directly below, so it would pass even with Claude Code no longer set to call it.
            await checkHooks()
            if missingHooks.contains("claude") || health?["error"] != nil {
                setupTest?.reached = .failed("Claude Code isn't set up to ask Heydot. Click Repair setup.")
                setupTest?.answered = .failed("Nothing was sent.")
                return
            }
            let r = try? await Subprocess.run(URL(fileURLWithPath: "/usr/bin/python3"), [hook, "permission"], input: input, timeout: 120)
            guard !Task.isCancelled else { return }
            let out = r.map { String(decoding: $0.output, as: UTF8.self) } ?? ""
            if setupTest?.reached != .passed {
                setupTest?.reached = .failed(FileManager.default.fileExists(atPath: hook) ? "The hook ran but nothing reached Heydot." : "The hook isn't installed. Click Repair setup.")
            }
            setupTest?.answered = out.contains("\"behavior\"") ? .passed : .failed("No answer came back. Answer the test card within two minutes.")
            for a in approvals where a.sessionId == Self.testSessionId { removeApproval(a.id) }
        }
    }

    // MARK: Report a problem

    /// Versions, setup and recent errors, with home paths shown as ~ and no session names, commands or transcripts.
    func diagnostics() -> String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let d = UserDefaults.standard
        let pairs: [(String, Bool)] = [("answer prompts", approvalsOn), ("keep awake", d.bool(forKey: Self.keepAwakeKey)),
                                       ("Claude status", d.bool(forKey: Self.statusKey)), ("alert: waiting", d.bool(forKey: Notifier.Key.waiting)),
                                       ("alert: finished", d.bool(forKey: Notifier.Key.finished)), ("alert: limits", d.bool(forKey: Notifier.Key.limits))]
        let flags = pairs.map { name, on in "\(name) \(on ? "on" : "off")" }.joined(separator: " · ")
        let names = live.map(displayName) + history.prefix(50).map(\.name)
        func scrub(_ s: String) -> String {
            names.filter { $0.count > 2 }.reduce(s.replacingOccurrences(of: Fmt.home, with: "~")) { $0.replacingOccurrences(of: $1, with: "<session>") }
        }
        let iterm: String = itermAllowed.map { $0 ? "allowed" : "not allowed" } ?? "not checked"
        let hooks: String = health?["claude"] as? String ?? "?", line: String = health?["statusLine"] as? String ?? "?"
        let checks: String = compat.map { "\($0.title) \($0.ok ? "ok" : "problem")" }.joined(separator: " · ")
        let source: String = usage == nil ? "none" : usageIsAccount ? "from Anthropic" : "from this Mac"
        let errors: String = recentErrors.isEmpty ? " none" : "\n" + recentErrors.map { "  " + scrub($0) }.joined(separator: "\n")
        var lines: [String] = []
        lines.append("Heydot \(v) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · Claude Code \(claudeVersion ?? "unknown")")
        lines.append("Terminal: \(TerminalApp.current.title)\(Tmux.installed ? " · tmux installed" : "") · iTerm automation \(iterm)")
        lines.append("Hooks: \(hooks) · status line \(line) · notifications \(notificationsOff ? "off" : "on")")
        lines.append("Checks: \(checks)")
        lines.append("Settings: \(flags) · alerts \(PeekPlacement.current.rawValue)")
        lines.append("Now: \(Fmt.count(live.count, "session")) running · \(pendingApprovals.count) waiting · usage \(source)")
        lines.append("Recent errors:\(errors)")
        return lines.joined(separator: "\n")
    }

    var cpuSeconds: Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    var launchedAt: Date { launched }

    // MARK: Claude status

    func checkServiceStatus(every interval: TimeInterval) {
        guard UserDefaults.standard.bool(forKey: Self.statusKey) else { serviceStatus = nil; return }
        guard menuOpen || count(.busy) > 0, Date().timeIntervalSince(lastStatusCheck) >= interval else { return }
        lastStatusCheck = Date()
        Task {
            let s = await ServiceStatus.fetch()
            if s != serviceStatus { serviceStatus = s }
        }
    }

    // MARK: Waiting prompts

    private func remindWaiting() {
        let now = Date()
        for r in pendingApprovals where now.timeIntervalSince(r.receivedAt) >= Self.remindAfter && reminded.insert("a\(r.id)").inserted {
            notifier.approvalArrived(r, name: sessionName(r.sessionId, cwd: r.cwd), waited: now.timeIntervalSince(r.receivedAt))
        }
        let carded = Set(approvals.map(\.sessionId))
        for (sid, since) in blockedSince where !carded.contains(sid) && now.timeIntervalSince(since) >= Self.remindAfter
            && reminded.insert("w\(sid)-\(Int(since.timeIntervalSince1970))").inserted {
            if let s = live.first(where: { $0.sessionId == sid }) { notifier.stillWaiting(s, name: displayName(s), waited: now.timeIntervalSince(since)) }
        }
    }

    // MARK: Allowed rules

    private func logRules(_ r: ApprovalRequest, _ scope: RuleScope) {
        guard scope != .session, !r.alwaysRules.isEmpty else { return }
        let added = r.alwaysRules.map { AllowedRule(rule: $0, everywhere: scope == .everywhere, cwd: r.cwd) }
        allowedRules = added + allowedRules.filter { old in !added.contains { $0.id == old.id } }
        AllowedRule.save(allowedRules, paths)
    }

    func removeRule(_ rule: AllowedRule) {
        do {
            try rule.remove(paths)
            allowedRules.removeAll { $0.id == rule.id }
            AllowedRule.save(allowedRules, paths)
            banner = Banner(text: "Removed \(rule.rule). Claude Code asks again next time.")
        } catch { banner = Banner(text: "Couldn't remove it. \(error.localizedDescription)", isError: true) }
    }

    /// Only closed sessions; running ones are skipped so a live transcript is never pulled away.
    func delete(_ sessions: [HistorySession], files: [URL] = []) {
        let ids = liveIds, paths = self.paths
        Task {
            let title = sessions.count == 1 ? sessions[0].name : Fmt.count(sessions.count, "session")
            let (done, failed, fileFailed, moved) = await Task.detached {
                var failed = 0, done = 0, moved: [Leftovers.Moved] = []
                for s in sessions where !ids.contains(s.sessionId) {
                    do { moved += try HistoryScanner.trash(s, paths: paths); done += 1 } catch { failed += 1 }
                }
                let (fileFailed, filesMoved) = Leftovers.moveToTrash(files)
                return (done, failed, fileFailed, moved + filesMoved)
            }.value
            if !moved.isEmpty { remember(DeletedItem(title: title, cwd: sessions.first?.cwd ?? "", moved: moved)) }
            deleted(done: done, failed: failed, files: files, fileFailed: fileFailed, moved: moved)
        }
    }

    private func remember(_ item: DeletedItem) {
        deletedItems = [item] + deletedItems.filter { Date().timeIntervalSince($0.at) < 86400 }
        let store = recentlyDeleted, all = deletedItems
        Task.detached { store.save(all) }
    }

    /// Details → Recently deleted: puts a delete back from the Trash after the Undo banner is gone.
    func restore(_ item: DeletedItem) { undoDelete(item.pairs, title: item.title, cwd: item.cwd) }

    private func deleted(done: Int, failed: Int, files: [URL], fileFailed: Int, moved: [Leftovers.Moved]) {
        let filesNote = files.isEmpty ? "" : " and \(Fmt.count(files.count - fileFailed, "file"))"
        banner = failed + fileFailed == 0
            ? Banner(text: "Moved \(Fmt.count(done, "session"))\(filesNote) to the Trash.", actionTitle: moved.isEmpty ? nil : "Undo") { [weak self] in
                self?.undoDelete(moved)
            }
            : Banner(text: "Moved \(Fmt.count(done, "session"))\(filesNote) to the Trash; \(failed + fileFailed) couldn't be moved.", isError: true)
        Task { await refreshHistory(); if storage != nil { await refreshStorage() } }
    }

    /// What couldn't be put back stays in Recently deleted, so it can be tried again.
    private func undoDelete(_ moved: [Leftovers.Moved], title: String = "", cwd: String = "") {
        Task {
            let failed = await Task.detached { Leftovers.restore(moved) }.value
            let froms = Set(moved.map(\.from))
            let item = deletedItems.first { $0.pairs.contains { froms.contains($0.from) } }
            deletedItems.removeAll { $0.pairs.contains { froms.contains($0.from) } }
            if !failed.isEmpty { deletedItems.insert(DeletedItem(title: item?.title ?? title, cwd: item?.cwd ?? cwd, at: item?.at ?? Date(), moved: failed), at: 0) }
            let store = recentlyDeleted, all = deletedItems
            Task.detached { store.save(all) }
            undone(failed.count)
        }
    }

    private func undone(_ failed: Int) {
        banner = failed == 0 ? Banner(text: "Restored from the Trash.")
                             : Banner(text: "\(Fmt.count(failed, "item")) couldn't be restored. They're still in the Trash.", isError: true)
        Task { await refreshHistory(); if storage != nil { await refreshStorage() } }
    }

    func deletePreview(_ sessions: [HistorySession]) async -> (bytes: Int64, files: [CreatedFile]) {
        let paths = self.paths
        return await Task.detached {
            let bytes = sessions.reduce(0) { $0 + Leftovers.size(Leftovers.allPaths($1, paths)) }
            let files = sessions.count == 1 ? Leftovers.createdFiles(sessions[0], paths) : []
            return (bytes, files)
        }.value
    }

    func refreshStorage() async {
        let paths = self.paths, keep = liveIds
        storage = await Task.detached { Leftovers.summary(paths, keep: keep) }.value
    }

    func cleanLeftovers(quiet: Bool = false) async {
        let paths = self.paths, keep = liveIds
        let (orphans, bytes, failed) = await Task.detached {
            let o = Leftovers.orphans(paths, keep: keep)
            let bytes = Leftovers.size(o)
            return (o, bytes, Leftovers.moveToTrash(o).failed)
        }.value
        if !quiet || failed > 0 {
            banner = failed == 0 ? Banner(text: "Moved \(Fmt.count(orphans.count, "leftover")) (\(Fmt.bytes(bytes))) to the Trash.")
                : Banner(text: "\(Fmt.count(failed, "leftover")) couldn't be moved to the Trash.", isError: true)
        }
        if storage != nil { await refreshStorage() }
    }

    func setRetention(_ days: Int) {
        do {
            try ClaudeSettings.setRetentionDays(days, paths)
            retentionDays = days
            banner = Banner(text: "Claude Code now keeps sessions for \(days) days.")
        } catch {
            banner = Banner(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Approvals

    static let approvalsKey = "answerPrompts"
    var approvalsOn: Bool { approvalServer != nil }

    /// Off removes the socket, so the installed hooks find nothing and print nothing.
    func setApprovals(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.approvalsKey)
        approvalServer?.stop()
        approvalServer = nil
        approvals = []
        guard on else { return }
        let server = ApprovalServer(
            path: paths.approvalSocket.path,
            onRequest: { req in Task { @MainActor [weak self] in self?.received(req) } },
            onGone: { id in Task { @MainActor [weak self] in self?.removeApproval(id) } },
            onEvent: { e in Task { @MainActor [weak self] in self?.handle(e) } })
        do {
            try server.start()
            approvalServer = server
        } catch {
            banner = Banner(text: error.localizedDescription, isError: true)
        }
    }

    private func received(_ r: ApprovalRequest) {
        if r.kind == .plan, r.movesToTerminalAt == nil, let at = plansApproved.removeValue(forKey: r.sessionId), Date().timeIntervalSince(at) < 15 {
            approvalServer?.answer(r.id, .planAskingEdits)
            return
        }
        // A plan or question asked again through the permission hook after its card already went to the terminal.
        if r.kind != .permission, r.movesToTerminalAt == nil,
           terminalPending.contains(where: { $0.request.sessionId == r.sessionId && $0.request.kind == r.kind && Date().timeIntervalSince($0.at) < 15 })
            || approvals.contains(where: { $0.sessionId == r.sessionId && $0.kind == r.kind && $0.movesToTerminalAt != nil }) {
            approvalServer?.answer(r.id, .terminal)
            return
        }
        if r.kind == .permission, Self.editTools.contains(r.toolName), autoAcceptEdits.remove(r.sessionId) != nil {
            approvalServer?.answer(r.id, .acceptEdits)
            logAnswer(r, .acceptEdits, via: .rule)
            return
        }
        approvals.append(r)
        cardSeen[r.sessionId] = Date()
        // A held card that went back to the terminal comes again as Claude Code's own prompt: this card answers for both.
        terminalPending.removeAll { $0.request.sessionId == r.sessionId && $0.request.kind == r.kind && $0.request.detail == r.detail }
        if r.movesToTerminalAt != nil { Task { await refresh() } }
        if r.sessionId == Self.testSessionId { setupTest?.reached = .passed; return }
        if let m = r.permissionMode, modes[r.sessionId] != m { modes[r.sessionId] = m }
        let name = sessionName(r.sessionId, cwd: r.cwd)
        notifier.approvalArrived(r, name: name)
        // Says what it wants and how to answer, so it can be answered without looking.
        let what = r.kind == .permission
            ? "\(name) wants to \(r.toolName == "Bash" ? "run" : "use") \(r.toolName == "Bash" ? r.detail.split(separator: "\n").first.map { String($0.prefix(80)) } ?? "a command" : r.toolTitle)"
            : r.kind == .plan ? "\(name) has a plan for you" : "\(name) asks: \(r.questions.first?.question ?? "a question")"
        let how = r.kind != .permission ? "" : r.risk.map { ". Risky: it \($0). Allowing it takes a click." } ?? ". Command-Return allows, Command-Delete denies."
        AccessibilityNotification.Announcement(what + how).post()
    }

    private func logAnswer(_ r: ApprovalRequest, _ a: ApprovalAnswer, via: LogEntry.Via) {
        let answer: String = switch a {
        case .allow(let always, let scope): r.kind == .plan ? "Approved the plan" : !always ? "Allowed" : scope == .session ? "Allowed for the session"
            : scope == .project ? "Always allowed in \(Fmt.folderTitle(r.cwd))" : "Always allowed everywhere"
        case .acceptEdits: r.kind == .plan ? "Approved, auto-accept edits" : "Auto-accepted edit"
        case .planAskingEdits: "Approved the plan"
        case .allowDirectories: "Allowed \(r.directoryLabel ?? "the folder") for the session"
        case .deny: "Denied"
        case .denyWith(let why): "Denied: \(why)"
        case .answers(let a): r.questions.compactMap { a[$0.question] }.joined(separator: "; ")
        case .terminal: "Answered in the terminal"
        }
        logText(r, answer, via: via)
    }

    private func logText(_ r: ApprovalRequest, _ answer: String, via: LogEntry.Via, at: Date = Date()) {
        let asked = r.kind == .question ? r.questions.map(\.question).joined(separator: " / ") : r.kind == .plan ? "Plan" : r.detail
        record(LogEntry(kind: .answer, at: at, since: r.receivedAt, sessionId: r.sessionId, name: sessionName(r.sessionId, cwd: r.cwd), cwd: r.cwd,
                        tool: r.kind == .permission ? r.toolTitle : r.kind.rawValue.capitalized, asked: String(asked.prefix(300)),
                        answer: answer, via: via, risk: r.risk))
    }

    /// Read off the main thread; the wait is logged seconds later, when it ends.
    private func snapshotWait(_ sid: String) {
        if let a = activity[sid], let t = a.tool { blockedWhat[sid] = (t, a.detail ?? ""); return }
        guard let url = history.first(where: { $0.sessionId == sid })?.fileURL else { return }
        Task {
            if let found = await Task.detached(operation: { SessionDetail.pendingTool(url) }).value, blockedSince[sid] != nil { blockedWhat[sid] = (ApprovalRequest.title(tool: found.tool), found.summary) }
        }
    }

    private func record(_ e: LogEntry) {
        log.append(e)
        let activityLog = self.activityLog
        Task.detached { activityLog.append(e) }
    }

    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    func approvePlan(_ r: ApprovalRequest, acceptEdits: Bool, via: LogEntry.Via = .menu) {
        if acceptEdits { autoAcceptEdits.insert(r.sessionId) }
        // The hook only approves the plan; the edits are accepted at the next edit prompt, so the log says so here.
        // A plain approve is asked again through the permission hook, the only one that can set the mode back to asking.
        if !acceptEdits, r.movesToTerminalAt != nil { plansApproved[r.sessionId] = Date() }
        answer(r.id, acceptEdits ? .acceptEdits : .allow(always: false), via: via, send: acceptEdits ? .allow(always: false) : .planAskingEdits)
    }

    private func handle(_ e: AgentEvent) {
        let sid = e.sessionId
        if let m = e.permissionMode, modes[sid] != m { modes[sid] = m }
        var a = activity[sid] ?? Activity()
        switch e.name {
        case "PreToolUse": (a.tool, a.detail) = (e.toolName.map(ApprovalRequest.title), e.toolSummary)
        case "PostToolUse":
            a.tool = nil
            for counts in [\AppModel.away, \AppModel.taskCounts] {
                var w = self[keyPath: counts][sid] ?? Away()
                if let tool = e.toolName, Self.editTools.contains(tool), let file = e.toolSummary?.split(separator: "\n").first { w.files.insert(String(file)) }
                if e.toolName == "Bash" { w.commands += 1 }
                self[keyPath: counts][sid] = w
            }
            // That tool ran, so a card still asking about it was answered in the terminal.
            for r in approvals where r.sessionId == sid && r.toolName == e.toolName && r.detail == e.toolSummary.map({ String($0.prefix(4000)) }) {
                answer(r.id, .terminal)
            }
            settleTerminal(sid, ran: true, tool: e.toolName, detail: e.toolSummary, answers: e.answers, mode: e.permissionMode)
        case "SubagentStart": if let id = e.subagentId { a.subagents.insert(id) }
        case "SubagentStop":
            // Only helpers that were seen starting count: Claude Code also stops internal agents it never announced.
            guard let id = e.subagentId, a.subagents.remove(id) != nil else { break }
            away[sid, default: Away()].agents += 1
            taskCounts[sid, default: Away()].agents += 1
        case "Stop":
            a = Activity()
            autoAcceptEdits.remove(sid)
            settleFromTranscript(sid)
            for r in approvals where r.sessionId == sid { answer(r.id, .terminal) }
        default: break
        }
        activity[sid] = a
    }

    /// `send` is what the hook gets when it differs from what the log should say.
    func answer(_ id: Int, _ a: ApprovalAnswer, via: LogEntry.Via = .menu, send: ApprovalAnswer? = nil) {
        guard outcomes[id] == nil else { return }
        approvalServer?.answer(id, send ?? a)
        if let r = approvals.first(where: { $0.id == id }) {
            if a != .terminal { away[r.sessionId] = nil; UserDefaults.standard.set(true, forKey: Self.answeredHereKey) }
            if case .allow(true, let scope) = a { logRules(r, scope) }
            if r.sessionId != Self.testSessionId {
                if a == .terminal { owe(r) } else { logAnswer(r, a, via: via) }
            }
        }
        guard a != .terminal, approvals.contains(where: { $0.id == id }) else { removeApproval(id); return }
        outcomes[id] = a
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        notifier.approvalDone(id)
        Task { try? await Task.sleep(nanoseconds: 700_000_000); removeApproval(id) }
    }

    /// Set by "New session…" in Dot's right-click menu; the dropdown opens on the new-session form.
    @ObservationIgnored var startNewSession = false

    var pendingApprovals: [ApprovalRequest] { approvals.filter { outcomes[$0.id] == nil } }

    private func removeApproval(_ id: Int) {
        // Gone with no answer from here: the hook timed out or the terminal took it.
        if outcomes[id] == nil, let r = approvals.first(where: { $0.id == id }), r.sessionId != Self.testSessionId { owe(r) }
        outcomes[id] = nil
        guard let r = approvals.first(where: { $0.id == id }) else { return }
        cardSeen[r.sessionId] = Date()
        approvals.removeAll { $0.id == id }
        notifier.approvalDone(id)
        if r.movesToTerminalAt != nil { Task { await refresh() } }
    }

    private func owe(_ r: ApprovalRequest) {
        guard !terminalPending.contains(where: { $0.request.id == r.id }) else { return }
        terminalPending.append((r, Date()))
    }

    /// A session that stopped or went idle owes no more: its transcript says whether each call ran or was turned down.
    /// (Tool events arrive in the background, so an idle session can be seen before the PostToolUse that ran it.)
    private func settleFromTranscript(_ sid: String, ended: Bool = false) {
        let owed = terminalPending.filter { $0.request.sessionId == sid }
        guard !owed.isEmpty else { return }
        terminalPending.removeAll { $0.request.sessionId == sid }
        let url = history.first { $0.sessionId == sid }?.fileURL
        Task {
            for (r, at) in owed {
                let found = await Task.detached { url.flatMap { SessionDetail.outcome($0, tool: r.toolName, summary: r.detail) } }.value
                logOwed(r, at: at, ran: found?.ran, answers: found?.answers, mode: nil, ended: ended)
            }
        }
    }

    /// Logs a card the session owed the terminal once it shows what happened there: the tool ran (allowed, answered,
    /// approved) or was turned down. `ran: nil` means it couldn't be told.
    private func settleTerminal(_ sid: String, ran: Bool, tool: String?, detail: String?, answers: [String: String]?, mode: String?) {
        let owed = terminalPending.filter { p in
            let r = p.request
            return r.sessionId == sid && r.toolName == tool && (r.kind != .permission || r.detail == detail.map { String($0.prefix(4000)) })
        }
        guard !owed.isEmpty else { return }
        terminalPending.removeAll { p in owed.contains { $0.request.id == p.request.id } }
        for (r, at) in owed { logOwed(r, at: at, ran: ran, answers: answers, mode: mode) }
    }

    /// A permission was settled when its card left; a question or plan only when the terminal shows an answer.
    private func logOwed(_ r: ApprovalRequest, at owedAt: Date, ran: Bool?, answers: [String: String]?, mode: String?, ended: Bool = false) {
        let held = r.movesToTerminalAt != nil && (r.permissionMode == "auto" || r.permissionMode == "bypassPermissions")
        let text: String = switch (r.kind, ran) {
        case (_, nil): ended ? "Not answered (the session ended)" : "Answered in the terminal"
        case (.question, true): answers.map { a in r.questions.compactMap { a[$0.question] }.filter { !$0.isEmpty }.joined(separator: "; ") }
            .flatMap { $0.isEmpty ? nil : "\($0) (in the terminal)" } ?? "Answered in the terminal"
        case (.question, _): "Not answered (the terminal moved on)"
        case (.plan, true): mode == "acceptEdits" ? "Approved in the terminal, auto-accept edits" : "Approved the plan in the terminal"
        case (.plan, _): "Kept planning (answered in the terminal)"
        case (.permission, true): held ? "No answer here in time; it ran" : "Allowed in the terminal"
        case (.permission, _): held ? "No answer here in time; it didn't run" : "Denied in the terminal"
        }
        logText(r, text, via: .terminal, at: r.kind == .permission ? owedAt : Date())
    }

    // MARK: Alerts

    /// With the dropdown open the prompt is already there as a card: just the sound.
    func peek(_ alert: PeekAlert) -> Bool {
        if menuOpen, alert.kind == .needs || alert.kind == .risky {
            if !alert.quiet { NSSound(named: alert.kind.sound)?.play() }
            return true
        }
        return Peek.show(alert, percent: shownPercent)
    }

    func canReply(_ sid: String) -> Bool {
        guard let s = live.first(where: { $0.sessionId == sid }) else { return false }
        return s.kind == .interactive && typingBlockers[sid] == nil
    }

    func replyFromAlert(_ sid: String) {
        replyTarget = sid
        StatusMenu.open()
    }

    /// The Done alert already says how long it took, so only the counts. Read once, then cleared.
    func takeAwayCounts(_ sid: String) -> String? {
        defer { away[sid] = nil }
        return taskCounts[sid]?.counts ?? away[sid]?.counts
    }

    // A notification posted before its category changed can still carry an Allow button.
    func answerFromNotification(_ id: Int, _ a: ApprovalAnswer) {
        if case .allow = a, approvals.first(where: { $0.id == id })?.risk != nil { openPrompt(id); return }
        answer(id, a, via: .notification)
    }

    private func openPrompt(_ id: Int) {
        if let r = approvals.first(where: { $0.id == id }) { openSession(id: r.sessionId) }
    }

    /// Claude Code doesn't stop the hook when you answer in the terminal. Once the session's pid file
    /// no longer says it's waiting, the prompt is gone. The 3 s grace covers a pid file that hasn't
    /// caught up with a brand-new prompt yet. Questions and plans are held back by the PreToolUse hook
    /// before the terminal shows them, so the session never reads as waiting; their hook times out instead.
    /// So are risky-word prompts in auto mode (movesToTerminalAt set).
    private func dropAnsweredElsewhere() {
        let waiting = Dictionary(live.map { ($0.sessionId, $0.state == .blocked) }, uniquingKeysWith: { a, _ in a })
        for r in approvals where r.movesToTerminalAt == nil && waiting[r.sessionId] == false && Date().timeIntervalSince(r.receivedAt) > 3 {
            answer(r.id, .terminal)
        }
    }

    func sessionName(_ sessionId: String, cwd: String) -> String {
        if sessionId == Self.testSessionId { return "Heydot" }
        return live.first { $0.sessionId == sessionId }.map(displayName) ?? history.first { $0.sessionId == sessionId }?.name ?? Fmt.folderTitle(cwd)
    }

    // MARK: Health

    /// The copy inside the app, so hooks can be repaired even if ~/.claude/heydot is gone.
    private var hookScript: String {
        Bundle.main.path(forResource: "hook", ofType: "py") ?? paths.appDir.appendingPathComponent("hook.py").path
    }

    func checkHealth() async {
        lastHealthCheck = Date()
        await checkHooks()
        await checkNotifications()
        if let cli, let v = try? await cli.run(["--version"], timeout: 15) { claudeVersion = Compatibility.version(v) }
        let paths = self.paths
        compat = await Task.detached { Compatibility.checks(paths) }.value
        itermAllowed = await Task.detached { Automation.allowed(SessionWindow.itermBundleId) }.value
    }

    /// Only `hook.py check`: cheap enough to repeat while Health is on screen.
    func checkHooks() async {
        let out = await Self.python(hookScript, "check")
        let now = out.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? ["error": true]
        if (now as NSDictionary) != (health as NSDictionary?) { health = now }
    }

    /// Unanswered counts as off too: until someone allows them, macOS drops every alert.
    func checkNotifications() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsOff = status == .denied || status == .notDetermined
    }

    var missingHooks: Set<String> {
        Set(["claude", "statusLine"].filter { health?[$0] as? String == "missing" })
    }

    func projectUsage(since: Date) async -> [ProjectUsage.Entry] {
        let sessions = history
        return await Task.detached { ProjectUsage.load(sessions, since: since) }.value
    }

    func repairHooks() async {
        let fixed = await Self.python(hookScript, "install") != nil
        await checkHealth()
        // Repair only puts the hooks back; the status line comes from install.sh.
        banner = !fixed ? Banner(text: "Couldn't repair the hooks. Check that ~/.claude/settings.json is valid JSON, then try again.", isError: true)
            : missingHooks.contains("statusLine") ? Banner(text: "Prompts work again. For usage numbers, run install.sh again.", isError: true)
            : Banner(text: "Fixed. Prompts and usage work again.")
    }

    private static func python(_ args: String...) async -> String? {
        guard let r = try? await Subprocess.run(URL(fileURLWithPath: "/usr/bin/python3"), args, timeout: 60), r.status == 0 else { return nil }
        return String(decoding: r.output, as: UTF8.self)
    }

    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            banner = Banner(text: "Couldn't change Open at login. \(error.localizedDescription)", isError: true)
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

enum Fmt {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func folderName(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func shortPath(_ path: String) -> String {
        var p = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        let parts = p.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 4 { p = "\(parts[0])/…/\(parts[parts.count - 2])/\(parts[parts.count - 1])" }
        return p
    }

    static func folderTitle(_ path: String) -> String { path == home ? "Home" : folderName(path) }

    static func place(_ cwd: String, branch: String?, name: String, grouped: Bool = false) -> String? {
        // A worktree's own folder is named after its branch, which shows anyway; the project says more.
        let folder = folderTitle(cwd.range(of: "/.claude/worktrees/").map { String(cwd[..<$0.lowerBound]) } ?? cwd)
        let showFolder = !grouped && !folder.isEmpty && !name.localizedCaseInsensitiveContains(folder)
        let parts = [showFolder ? folder : nil, branch.flatMap { $0 == "main" || $0 == "master" ? nil : $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func ago(_ d: Date) -> String {
        let now = Date()
        if now.timeIntervalSince(d) < 60 { return "now" }
        return Fmt.span(now.timeIntervalSince(d)) + " ago"
    }

    static func resets(_ d: Date?) -> String {
        guard let d else { return "" }
        return d <= Date() ? "reset" : "resets " + clock(d)
    }

    /// `resets(_:)` for the start of a sentence. `.capitalized` would also turn "PM" into "Pm".
    static func resetsTitle(_ d: Date?) -> String {
        let s = resets(d)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func clock(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.weekday().hour().minute())
    }

    static func hour(_ h: Int) -> String {
        Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date())?.formatted(date: .omitted, time: .shortened) ?? "\(h):00"
    }

    static func duration(_ t: TimeInterval) -> String {
        if t < 60 { return "\(max(Int(t), 1)) s" }
        let m = Int(t / 60)
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    static func span(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        return m < 60 ? "\(max(m, 1)) min" : m < 48 * 60 ? "\(m / 60) h" : "\(m / 1440) d"
    }

    // Foundation's grammar agreement ("1 session", "3 sessions"), so plurals stay localizable.
    static func count(_ n: Int, _ noun: String) -> String {
        String(AttributedString(localized: "^[\(n) \(noun)](inflect: true)").characters)
    }

    static func bytes(_ n: Int64) -> String { BlastRadius.size(n) }

    static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.0fk", Double(n) / 1e3) : "\(n)"
    }

    static func model(_ id: String?) -> String {
        guard let id else { return "—" }
        // claude-opus-5-5 → Opus 5.5
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix(2).filter { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.capitalized + (version.isEmpty ? "" : " \(version)")
    }
}
