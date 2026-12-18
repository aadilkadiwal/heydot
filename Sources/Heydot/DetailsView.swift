import AppKit
import Charts
import UniformTypeIdentifiers
import CoreImage
import HeydotCore
import SwiftUI

enum DetailsTab: String {
    case sessions, waiting, usage, approvals, deleted
}

enum SidebarItem: Hashable {
    case tab(DetailsTab)
    case project(String)
}

struct DetailsView: View {
    let model: AppModel
    @AppStorage("detailsTab") private var tab = DetailsTab.sessions.rawValue
    @State private var project: String?
    @State private var allProjects = false
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings

    private var current: DetailsTab { DetailsTab(rawValue: tab) ?? .sessions }
    private var waitingCount: Int { model.live.filter { $0.state == .blocked && !$0.isLeftover }.count }
    private var hooksNeedRepair: Bool {
        SettingsView.hookKeys.contains { model.health?[$0.0] as? String == "missing" }
    }

    private var selection: Binding<SidebarItem?> {
        Binding(get: { project.map(SidebarItem.project) ?? .tab(current) },
                set: { item in
                    switch item {
                    case .tab(let t): tab = t.rawValue; project = nil
                    case .project(let p): tab = DetailsTab.sessions.rawValue; project = p
                    case nil: break
                    }
                })
    }

    var body: some View {
        let projects = Projects.list(model)
        NavigationSplitView {
            List(selection: selection) {
                sidebarRow(.tab(.sessions), "All sessions", "list.bullet", trailing: "\(model.live.count + model.closed.count)")
                sidebarRow(.tab(.waiting), "Waiting", "exclamationmark.circle.fill", trailing: waitingCount > 0 ? "\(waitingCount)" : nil, dot: waitingCount > 0)
                sidebarRow(.tab(.usage), "Usage", "chart.xyaxis.line")
                sidebarRow(.tab(.approvals), "Approvals", "checkmark.shield")
                if !model.deletedItems.isEmpty || current == .deleted {
                    sidebarRow(.tab(.deleted), "Recently deleted", "trash", trailing: "\(model.deletedItems.count)")
                }
                if !projects.isEmpty {
                    Section("Projects") {
                        let shown = allProjects ? projects : projects.enumerated().filter { $0.offset < Projects.shown || $0.element.folder == project }.map(\.element)
                        ForEach(shown) { p in
                            sidebarRow(.project(p.folder), Fmt.folderTitle(p.folder), "folder",
                                       trailing: "\(p.count)", dot: p.waiting)
                                .help(Fmt.shortPath(p.folder))
                        }
                        let hidden = projects.count - shown.count
                        if allProjects || hidden > 0 {
                            Button(allProjects ? "Show fewer" : "Show \(hidden) more") { allProjects.toggle() }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).font(.subheadline)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top) { sidebarHeader }
            .safeAreaInset(edge: .bottom) { sidebarFooter }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } detail: {
            VStack(spacing: 0) {
                BannerView(model: model).padding([.horizontal, .top], 12)
                    .animation(Motion.spring(reduced: reduceMotion), value: model.banner?.id)
                Group {
                    switch current {
                    case .sessions: SessionsTab(model: model, search: $search, waitingOnly: false, project: project)
                    case .waiting: SessionsTab(model: model, search: $search, waitingOnly: true, project: nil)
                    case .usage: UsageTab(model: model) { folder in selection.wrappedValue = .project(folder) }
                    case .approvals: ApprovalsTab(model: model)
                    case .deleted: DeletedTab(model: model)
                    }
                }
                .id(project.map { "project:\($0)" } ?? current.rawValue)
                .transition(.opacity)
            }
            .animation(Motion.fast(reduceMotion), value: current)
            .navigationTitle(title)
            .toolbar {
                if current == .sessions || current == .waiting {
                    ToolbarItem(placement: .primaryAction) {
                        TextField("Search  ⌘F", text: $search)
                            .textFieldStyle(.roundedBorder)
                            // The toolbar drops an item whose ideal width doesn't fit, which hid search
                            // at the minimum window size with the side panel open.
                            .frame(minWidth: 120, idealWidth: 160, maxWidth: 220)
                            .focused($searchFocused)
                    }
                }
            }
        }
        .background {
            // No menu bar in a menu bar app, so the usual shortcuts live here.
            Group {
                Button("") { if current != .waiting { tab = DetailsTab.sessions.rawValue }; searchFocused = true }.keyboardShortcut("f")
                Button("") { openSettings(); StatusMenu.bringForward("Settings") }.keyboardShortcut(",")
            }
            .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .frame(minWidth: 900, minHeight: 560)
        .onAppear {
            model.detailsOpen = true
            Task { await model.refresh(history: true, agents: true) }
            Task { await model.checkHealth() }
        }
        .onDisappear { model.detailsOpen = false }
        .onChange(of: projects.map(\.folder)) { _, folders in
            if let p = project, !folders.contains(p) { project = nil }
        }
    }

    private var title: String {
        if let project { return Fmt.folderTitle(project) }
        switch current {
        case .sessions: return "Sessions"
        case .waiting: return "Waiting for you"
        case .usage: return "Usage"
        case .approvals: return "Approvals"
        case .deleted: return "Recently deleted"
        }
    }

    private var sidebarHeader: some View {
        let running = model.live.filter { !$0.isLeftover }.count
        return HStack(spacing: 12) {
            Dot(mood: model.mood(for: model.closestWindow), percent: model.shownPercent, size: 32, celebrate: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(running == 0 ? "Nothing running" : "\(running) running").font(.callout.weight(.semibold))
                Text(waitingCount == 0 ? "Nothing waiting" : "\(waitingCount) waiting for you")
                    .font(.subheadline).foregroundStyle(waitingCount == 0 ? Color.secondary : Tone.warnText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var sidebarFooter: some View {
        if hooksNeedRepair {
            Button {
                UserDefaults.standard.set(SettingsPage.health.rawValue, forKey: SettingsPage.key)
                openSettings()
                StatusMenu.bringForward("Settings")
            } label: {
                Label("Hooks need repair", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Tone.warnText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .help("Open Settings → Health")
        }
    }

    private func sidebarRow(_ item: SidebarItem, _ name: String, _ symbol: String,
                            trailing: String? = nil, dot: Bool = false) -> some View {
        HStack {
            Label(name, systemImage: symbol).lineLimit(1)
            Spacer()
            if dot { Circle().fill(Tone.waiting).frame(width: 7, height: 7).accessibilityLabel("Waiting for you") }
            if let trailing { Text(trailing).monospacedDigit().foregroundStyle(.secondary) }
        }
        .tag(item)
    }
}

enum Projects {
    static let shown = 8

    struct Entry: Identifiable, Equatable {
        let folder: String
        var count = 0
        var running = false
        var waiting = false
        var lastActive = Date.distantPast
        var id: String { folder }
    }

    @MainActor
    static func list(_ model: AppModel) -> [Entry] {
        var by: [String: Entry] = [:]
        for s in model.live where !s.cwd.isEmpty {
            let folder = ClaudeCLI.project(s.cwd)
            var e = by[folder] ?? Entry(folder: folder)
            e.count += 1
            e.running = true
            e.waiting = e.waiting || (s.state == .blocked && !s.isLeftover)
            e.lastActive = max(e.lastActive, s.startedAt)
            by[folder] = e
        }
        for h in model.closed where !h.cwd.isEmpty {
            let folder = ClaudeCLI.project(h.cwd)
            var e = by[folder] ?? Entry(folder: folder)
            e.count += 1
            e.lastActive = max(e.lastActive, h.lastActive)
            by[folder] = e
        }
        return by.values.sorted { ($0.running ? 1 : 0, $0.lastActive, $0.folder) > ($1.running ? 1 : 0, $1.lastActive, $1.folder) }
    }
}

/// One line in the table: a running session, a saved one, or both (running sessions are saved too).
struct SessionRow: Identifiable {
    let id: String
    let live: LiveSession?
    let saved: HistorySession?
    var liveName: String?
    var liveBranch: String?

    var name: String { liveName ?? saved?.name ?? id }
    var folder: String { ClaudeCLI.project(live?.cwd ?? saved?.cwd ?? "") }
    var shortId: String { String(id.prefix(8)) }
    var lastActive: Date { saved?.lastActive ?? live?.startedAt ?? .distantPast }
    var bytes: Int64 { saved?.bytes ?? 0 }
    var model: String { Fmt.model(saved?.model) }
    var branch: String { liveBranch ?? saved?.branch ?? "" }
    var duration: TimeInterval? { saved?.duration }
    var durationSort: Double { live.map { Date().timeIntervalSince($0.startedAt) } ?? duration ?? -1 }
    var lastPrompt: String? { saved?.lastPrompt.flatMap { $0.isEmpty ? nil : $0 } }
    var promptLine: String? { lastPrompt.flatMap { $0.hasPrefix(name) ? nil : $0 } }
    var isClosed: Bool { live == nil }
    var status: String {
        guard let s = live else { return "Closed" }
        if s.isLeftover { return "Old entry" }
        switch s.state { case .busy: return "Working"; case .idle: return "Idle"; case .blocked: return "Waiting" }
    }
    var statusColor: Color {
        guard let s = live, !s.isLeftover else { return .secondary }
        switch s.state { case .busy: return Tone.working; case .idle: return .secondary; case .blocked: return Tone.waiting }
    }
}

enum SessionFilter: String, CaseIterable, Identifiable {
    case all = "All", running = "Running", phone = "On phone", background = "Background", closed = "Closed"
    var id: String { rawValue }
    func matches(_ r: SessionRow) -> Bool {
        switch self {
        case .all: return true
        case .running: return r.live != nil
        case .phone: return r.live?.isOnPhone == true
        case .background: return r.live?.kind == .background
        case .closed: return r.isClosed
        }
    }
}

struct StatusPill: View {
    let row: SessionRow
    var body: some View {
        Group {
            if row.isClosed {
                Text(row.status).foregroundStyle(.secondary)
            } else {
                Text(row.status)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(row.statusColor.opacity(0.18)))
            }
        }
        .font(.subheadline.weight(.medium))
        .accessibilityLabel("Status: \(row.status)")
    }
}

struct SessionsTab: View {
    let model: AppModel
    @Binding var search: String
    let waitingOnly: Bool
    let project: String?
    @State private var filter = SessionFilter.all
    @State private var range = ActiveRange.any
    @State private var selection = Set<String>()
    @State private var pendingDelete: [HistorySession]?
    @State private var renaming: SessionRow?
    @State private var stopping: LiveSession?
    @State private var compacting: LiveSession?
    @State private var inspectorHidden = false
    @State private var sortOrder = [KeyPathComparator(\SessionRow.lastActive, order: .reverse)]
    @State private var sparkle = false
    @SceneStorage("sessionColumns") private var columns = TableColumnCustomization<SessionRow>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var allRows: [SessionRow] {
        let saved = Dictionary(model.history.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        let live = model.live.map { SessionRow(id: $0.sessionId, live: $0, saved: saved[$0.sessionId], liveName: model.displayName($0),
                                               liveBranch: model.branches[$0.cwd]) }
        let closed = model.closed.map { SessionRow(id: $0.sessionId, live: nil, saved: $0) }
        return live + closed
    }

    private func visible(_ all: [SessionRow]) -> [SessionRow] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return all
            .filter { project == nil || $0.folder == project }
            .filter { waitingOnly ? $0.live?.state == .blocked && $0.live?.isLeftover == false : filter.matches($0) && range.matches($0.lastActive) }
            .filter { q.isEmpty || [$0.name, $0.folder, $0.id, $0.lastPrompt ?? ""].contains { $0.lowercased().contains(q) } }
            .sorted(using: sortOrder)
    }

    private var selectedClosed: [HistorySession] { model.closed.filter { selection.contains($0.sessionId) } }

    var body: some View {
        let all = allRows
        let rows = visible(all)
        let selectedRow = selection.count == 1 ? all.first { selection.contains($0.id) } : nil
        VStack(alignment: .leading, spacing: 12) {
            if waitingOnly {
                let carded = Set(model.approvals.map(\.sessionId))
                let uncarded = rows.filter { !carded.contains($0.id) }
                if !model.approvals.isEmpty { cards }
                if !uncarded.isEmpty { table(uncarded, all: all).frame(minHeight: 120) }
                if model.approvals.isEmpty && uncarded.isEmpty { emptyState }
            } else {
                controls(all)
                table(rows, all: all)
                    .overlay { if rows.isEmpty { emptyState } }
            }
        }
        .padding(12)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pendingDelete != nil || renaming != nil || stopping != nil || compacting != nil || selection.count > 1 {
                bottomBar
                    .confirmBar()
                    .padding([.horizontal, .bottom], 12)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.spring(reduced: reduceMotion), value: selection.count > 1)
        .animation(Motion.spring(reduced: reduceMotion), value: pendingDelete?.map(\.sessionId))
        .animation(Motion.spring(reduced: reduceMotion), value: renaming?.id)
        .animation(Motion.spring(reduced: reduceMotion), value: stopping?.id)
        .inspector(isPresented: Binding(get: { selectedRow != nil && !inspectorHidden }, set: { if !$0 { selection = [] } })) {
            if let r = selectedRow {
                Inspector(model: model, row: r, primary: primary(for: r)) { actions(for: r, includeOpen: false) }
                    .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
            }
        }
        .animation(Motion.spring(reduced: reduceMotion), value: selectedRow?.id)
        // A search or filter that hides a selected row unselects it, so Delete only ever acts on rows you can see.
        .onChange(of: rows.map(\.id)) { _, ids in selection.formIntersection(ids) }
        // Deleted from the menu meanwhile: the confirm drops them, and closes with nothing left.
        .onChange(of: model.history.map(\.sessionId)) { _, ids in
            guard let p = pendingDelete else { return }
            let left = p.filter { ids.contains($0.sessionId) }
            if left.count != p.count { pendingDelete = left.isEmpty ? nil : left }
        }
    }

    private var cards: some View {
        let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
            ForEach(model.approvals) {
                ApprovalCard(model: model, request: $0, roomy: true)
                    .transition(ApprovalCard.transition(model.outcomes[$0.id], reduced: reduceMotion))
            }
        }
        .animation(Motion.spring(reduced: reduceMotion), value: model.approvals.map(\.id))
        return ViewThatFits(in: .vertical) { grid; ScrollView { grid } }
            .layoutPriority(1)
    }

    private func controls(_ all: [SessionRow]) -> some View {
        let scoped = all.filter { project == nil || $0.folder == project }
        let empty = model.emptySessions.filter { project == nil || ClaudeCLI.project($0.cwd) == project }
        let filterPicker = Picker("", selection: $filter) {
            ForEach(SessionFilter.allCases.filter { f in f == .all || f == filter || scoped.contains(where: f.matches) }) { f in
                Text("\(f.rawValue) \(scoped.filter(f.matches).count)").tag(f)
            }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        let cleanup = Group {
            if !empty.isEmpty {
                Button { pendingDelete = empty } label: {
                    Label {
                        // No size here: the confirm counts everything Claude keeps for them, which is a little more.
                        Text("\(Fmt.count(empty.count, "empty session")) · Clean up")
                    } icon: {
                        Image(systemName: "sparkles").symbolEffect(.bounce, value: sparkle)
                    }
                }
                .onAppear { if !reduceMotion { sparkle.toggle() } }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Sessions that ended before Claude replied")
            }
        }
        // A fixed width: sized to its content, the menu shrank to "A" beside its label.
        let rangePicker = HStack(spacing: 6) {
            Text("Last active")
            Picker("Last active", selection: $range) {
                ForEach(ActiveRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().frame(width: 150)
        }
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { filterPicker; cleanup; Spacer(); rangePicker }
            VStack(alignment: .leading, spacing: 8) {
                filterPicker
                HStack(spacing: 16) { rangePicker; Spacer(); cleanup }
            }
        }
        .font(.callout)
    }

    private func table(_ rows: [SessionRow], all: [SessionRow]) -> some View {
        // Running sessions stay on top whatever the column sort.
        let running = rows.filter { $0.live != nil }, closed = rows.filter(\.isClosed)
        return Table(of: SessionRow.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            // Ideal widths plus the gaps between columns fit a 980-point window beside the sidebar, so Size isn't cut.
            TableColumn("Status") { r in StatusPill(row: r) }.width(min: 70, ideal: 76)
                .customizationID("status")
            TableColumn("Name", value: \.name) { r in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(highlighted(r.name, search)).lineLimit(1)
                        if r.live?.isOnPhone == true { Image(systemName: "iphone").foregroundStyle(.secondary).help("On your phone") }
                        if r.live?.kind == .background { Pill(text: "Background").help("Runs in the background, without a terminal window") }
                        if r.live != nil, let mode = model.modeLabel(r.id) { ModeChip(label: mode) }
                    }
                    if model.beforeClear.contains(r.id) || r.promptLine != nil {
                        let line = [model.beforeClear.contains(r.id) ? "Before clear" : nil, r.promptLine.map { "“\($0)”" }]
                            .compactMap { $0 }.joined(separator: " · ")
                        Text(highlighted(line, search)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .help(r.lastPrompt.map { "Last prompt: \($0)" } ?? r.name)
            }
            .width(min: 140, ideal: 170)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)
            // The project's own name, which a shortened path cut off; the whole path is in the tooltip.
            TableColumn("Folder", value: \.folder) { r in
                Text(highlighted(Fmt.folderTitle(r.folder), search)).lineLimit(1).truncationMode(.middle).help(r.folder)
            }
                .width(min: 80, ideal: 100)
                .customizationID("folder")
            TableColumn("Branch", value: \.branch) { r in
                Text(r.branch.isEmpty ? "—" : r.branch).lineLimit(1).truncationMode(.middle).foregroundStyle(r.branch.isEmpty ? .tertiary : .primary)
            }
            .width(min: 60, ideal: 80)
            .customizationID("branch")
            TableColumn("Time", value: \.durationSort) { r in
                if let s = r.live {
                    Text("open \(Fmt.span(Date().timeIntervalSince(s.startedAt)))").monospacedDigit()
                        .help("Open since \(Fmt.clock(s.startedAt))")
                } else {
                    Text(r.duration.map(Fmt.duration) ?? "—").monospacedDigit().foregroundStyle(r.duration == nil ? .tertiary : .primary)
                        .help("How long it ran, first message to last")
                }
            }
            .width(min: 80, ideal: 90)
            .customizationID("duration")
            TableColumn("Session ID") { r in Text(r.shortId).font(.subheadline.monospaced()).foregroundStyle(.secondary) }
                .width(80)
                .customizationID("sessionId")
                .defaultVisibility(.hidden)
            TableColumn("Model") { r in Text(r.model) }.width(min: 70, ideal: 80)
                .customizationID("model")
                .defaultVisibility(.hidden)
            TableColumn("Last active", value: \.lastActive) { r in Text(Fmt.ago(r.lastActive)).lineLimit(1) }.width(min: 70, ideal: 78)
                .customizationID("lastActive")
            TableColumn("Size", value: \.bytes) { r in
                Text(Fmt.bytes(r.bytes)).monospacedDigit().lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 64)
                .customizationID("size")
        } rows: {
            if !running.isEmpty {
                Section("Running · \(running.count)") { ForEach(running) { TableRow($0) } }
            }
            if !closed.isEmpty {
                Section("Closed · \(closed.count)") { ForEach(closed) { TableRow($0) } }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count > 1 {
                let picked = model.closed.filter { ids.contains($0.sessionId) }
                Button("Delete \(Fmt.count(picked.count, "closed session"))…", role: .destructive) { pendingDelete = picked }
                    .disabled(picked.isEmpty)
            } else if let r = all.first(where: { ids.first == $0.id }) {
                actions(for: r, includeOpen: true)
            }
        } primaryAction: { ids in
            if ids.count == 1, let r = all.first(where: { ids.first == $0.id }) { open(r) }
        }
        .onDeleteCommand {
            if !selectedClosed.isEmpty { pendingDelete = selectedClosed }
        }
        .onKeyPress(.return) {
            guard selection.count == 1, let r = all.first(where: { selection.contains($0.id) }) else { return .ignored }
            open(r)
            return .handled
        }
        .onKeyPress(.space) {
            guard selection.count == 1 else { return .ignored }
            withAnimation(Motion.spring(reduced: reduceMotion)) { inspectorHidden.toggle() }
            return .handled
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView.search(text: search)
        } else if waitingOnly {
            ContentUnavailableView {
                VStack(spacing: 12) {
                    Dot(mood: .back, percent: model.shownPercent, size: 64, extras: false)
                    Text("Nothing is waiting for you")
                }
            } description: {
                Text("Prompts, questions and plans show up here as cards you can answer, just like in the menu.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No sessions", systemImage: "tray")
            } description: {
                Text(filter == .all && range == .any ? "Start one from the menu bar with New session." : "Nothing matches these filters.")
            } actions: {
                if filter != .all || range != .any { Button("Show all") { filter = .all; range = .any } }
            }
        }
    }

    @ViewBuilder private var bottomBar: some View {
        HStack {
            if let pending = pendingDelete {
                DeleteConfirm(model: model, sessions: pending) { pendingDelete = nil }
            } else if let s = compacting {
                ConfirmRow(message: "Compact \(model.displayName(s))? Claude keeps a short summary. Nothing is deleted.",
                           confirmTitle: "Compact", cancel: { compacting = nil }) { compacting = nil; model.compact(s) }
            } else if let s = stopping {
                ConfirmRow(message: s.state == .blocked ? "\(model.displayName(s)) is waiting for your answer. Stop it anyway?"
                                    : s.isOnPhone ? "Stop \(model.displayName(s))? It closes on your phone too." : "Stop \(model.displayName(s))?",
                           confirmTitle: "Stop", destructive: true, cancel: { stopping = nil }) { stopping = nil; model.stop(s) }
            } else if let r = renaming {
                Text("Rename \(r.name):").lineLimit(1)
                EntryField(placeholder: "Name", initial: r.name, button: "Save") { name in
                    renaming = nil
                    guard let name else { return }
                    if let s = r.live { model.rename(s, to: name) } else if let h = r.saved { model.rename(h, to: name) }
                }
                .controlSize(.small)
            } else {
                let picked = selectedClosed
                let runningCount = selection.count - picked.count
                Text("\(selection.count) selected · \(Fmt.bytes(picked.reduce(0) { $0 + $1.bytes }))")
                    .contentTransition(.numericText(value: Double(selection.count)))
                if runningCount > 0 {
                    Text("· \(runningCount) running, kept").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear selection") { selection.removeAll() }
                Button(runningCount > 0 ? "Delete \(picked.count) closed…" : "Delete…", role: .destructive) { pendingDelete = picked }
                    .disabled(picked.isEmpty)
                    .help("Moves them to the Trash. Running sessions are never deleted. ⌫ does the same.")
            }
        }
    }

    private func primary(for r: SessionRow) -> Inspector<EmptyView>.Primary {
        if let s = r.live {
            return .init(title: s.kind == .interactive ? "Show its window" : "Open in \(TerminalApp.current.title)", symbol: "macwindow") { model.open(s) }
        }
        return .init(title: "Resume in \(TerminalApp.current.title)", symbol: "terminal") { open(r) }
    }

    @ViewBuilder private func actions(for r: SessionRow, includeOpen: Bool) -> some View {
        Button("Rename…") { renaming = r }
            .disabled(r.live.map { $0.kind == .background || model.typingBlockers[$0.sessionId] != nil } ?? false)
        if let s = r.live {
            if includeOpen { Button(s.kind == .interactive ? "Show its window" : "Open in \(TerminalApp.current.title)") { model.open(s) } }
            if s.kind == .interactive {
                Button("Compact context…") { compacting = s }
                    .disabled(s.state != .idle || model.typingBlockers[s.sessionId] != nil)
            }
            if s.isOnPhone, s.kind == .interactive { Button("Disconnect phone (keeps running)") { model.phoneOff(s) } }
            if !s.isOnPhone { Button(s.kind == .interactive ? "Also open on phone" : "Open in \(TerminalApp.current.title) and on your phone") { model.phoneOn(s) } }
            if s.isOnPhone, s.kind == .background { Button("Open in \(TerminalApp.current.title) too (stays on your phone)") { model.phoneOn(s) } }
            if let url = s.phoneURL {
                Button("Copy phone link") { copy(url.absoluteString) }
                Button("Open on claude.ai") { NSWorkspace.shared.open(url) }
            }
        } else if let h = r.saved {
            if includeOpen { Button("Resume in \(TerminalApp.current.title)") { model.resumeInTerminal(h) } }
            Button("Show file in Finder") { NSWorkspace.shared.activateFileViewerSelecting([h.fileURL]) }
        }
        Button("Copy session ID") { copy(r.id) }
        Divider()
        if let s = r.live {
            Button(s.isLeftover ? "Remove from list" : s.stopAsksFirst ? "Stop…" : "Stop", role: .destructive) {
                if s.stopAsksFirst { stopping = s } else { model.stop(s) }
            }
        } else if let h = r.saved {
            Button("Delete…", role: .destructive) { pendingDelete = [h] }
        }
    }

    private func open(_ r: SessionRow) {
        if let s = r.live { model.open(s) } else if let h = r.saved { model.resumeInTerminal(h) }
    }
}

func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

struct Inspector<Actions: View>: View {
    struct Primary {
        let title: String
        let symbol: String
        let run: () -> Void
    }

    let model: AppModel
    let row: SessionRow
    let primary: Inspector<EmptyView>.Primary
    @ViewBuilder let actions: Actions
    @AppStorage("inspectorPage") private var page = "info"
    @State private var detail: SessionDetail?
    @State private var detailFor: String?
    @State private var reader: Conversation.Reader?
    @State private var scrolledFor: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    Picker("", selection: $page) {
                        Text("Info").tag("info")
                        Text("Conversation").tag("conversation")
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(row.saved == nil)
                    if page == "conversation", row.saved != nil {
                        if let c = reader?.conversation, c.entries.count > 2 {
                            SessionTimeline(entries: c.entries, waits: model.log.filter { $0.sessionId == row.id }) { id in
                                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .top) }
                            }
                        }
                        ConversationView(conversation: reader?.conversation, folder: row.folder)
                    } else {
                        info
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .font(.callout)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Keyed on activity too, so a running session's last reply stays current.
            .task(id: "\(row.id)-\(row.bytes)-\(row.lastActive.timeIntervalSince1970)-\(String(describing: row.live?.state))") {
                if detailFor != row.id { detail = nil }
                detailFor = row.id
                guard let url = row.saved?.fileURL else { return }
                let next = await Task.detached { SessionDetail.load(url) }.value
                if !Task.isCancelled { detail = next }
            }
            // Keyed on size too, so a running session's conversation picks up new lines as its transcript grows.
            .task(id: "\(row.id)-\(row.bytes)-\(page)") {
                guard page == "conversation", let url = row.saved?.fileURL else { return }
                if reader?.url != url { reader = nil }
                var next = reader ?? Conversation.Reader(url: url)
                next = await Task.detached { [next] in
                    var r = next
                    r.read()
                    return r
                }.value
                guard !Task.isCancelled else { return }
                reader = next
                if scrolledFor != row.id {
                    proxy.scrollTo("end", anchor: .bottom)
                    scrolledFor = row.id
                }
            }
            .onChange(of: page) { scrolledFor = nil }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(row.name).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
            HStack(spacing: 8) {
                StatusPill(row: row)
                if let s = row.live {
                    // The app it really runs in (iTerm, Terminal, an editor), not the word "Terminal".
                    let host = s.kind == .background ? "Background" : s.pid.flatMap { ClaudeCLI.owningApp(pid: $0)?.localizedName } ?? "Terminal"
                    Text("\(host) · open \(Fmt.span(Date().timeIntervalSince(s.startedAt)))\(s.isOnPhone ? " · on your phone" : "")")
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                Button(action: primary.run) { Label(primary.title, systemImage: primary.symbol) }
                    .buttonStyle(.borderedProminent)
                Menu { actions } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderedButton).menuIndicator(.hidden).fixedSize()
                    .help("More actions")
                    .accessibilityLabel("More actions")
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder private var info: some View {
        if let d = detail {
            field("Activity", [d.prompts > 0 ? "\(Fmt.count(d.prompts, "prompt"))" : "no prompts",
                               d.duration.map { "ran \(Fmt.duration($0))" },
                               d.tokens > 0 ? "\(Fmt.tokens(d.tokens)) tokens" : nil].compactMap { $0 }.joined(separator: " · "))
        }
        if let p = row.lastPrompt { field("Last prompt", p, lines: 3) }
        if let reply = detail?.lastReply { field("Last reply", reply, lines: 4) }
        field("Folder", Fmt.shortPath(row.folder)).help(row.folder)
        if !row.branch.isEmpty { field("Branch", row.branch) }
        VStack(alignment: .leading, spacing: 2) {
            Text("Session ID").foregroundStyle(.secondary)
                .help("Use it with claude --resume to pick this conversation up again.")
            HStack {
                Text(row.id).font(.subheadline.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Button { copy(row.id) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copy").accessibilityLabel("Copy session ID")
            }
        }
        if let url = row.live?.phoneURL, let qr = QRCode.image(url.absoluteString) {
            HStack(spacing: 12) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 84, height: 84)
                Text("Scan to open on your phone").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ label: String, _ value: String, lines: Int = 2) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(value).lineLimit(lines).textSelection(.enabled)
        }
    }
}

struct ConversationView: View {
    let conversation: Conversation?
    let folder: String

    var body: some View {
        if let c = conversation {
            if c.entries.isEmpty {
                Text("No messages in this session yet.").foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if c.dropped > 0 {
                        Text("\(Fmt.count(c.dropped, "earlier entry")) not shown").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(c.entries) { entry($0).id($0.id) }
                }
                if !c.files.isEmpty { files(c.files) }
            }
        } else {
            HStack(spacing: 4) { ProgressView().controlSize(.small); Text("Reading the transcript…").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func entry(_ e: Conversation.Entry) -> some View {
        switch e.kind {
        case .prompt, .reply:
            // Claude writes markdown: `code`, **bold** and links show as such, not as raw marks.
            Text((try? AttributedString(markdown: e.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(e.text))
                .lineLimit(14)
                .textSelection(.enabled)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.row).fill(e.kind == .prompt ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)))
                .help(e.at.map { Fmt.clock($0) } ?? "")
                .accessibilityLabel("\(e.kind == .prompt ? "You" : "Claude"): \(e.text)")
        case .tool, .command:
            HStack(spacing: 4) {
                Image(systemName: e.failed ? "xmark.circle.fill" : e.kind == .tool ? "chevron.right" : "terminal")
                    .font(.system(size: e.failed ? 11 : 9, weight: .semibold))
                Text(e.text).lineLimit(1).truncationMode(.middle)
                if e.failed { Text("failed").font(.subheadline) }
            }
            .font(.subheadline.monospaced()).foregroundStyle(e.failed ? Tone.riskText : .secondary)
            .padding(.leading, 4)
            .help(e.failed ? "\(e.text)\nIt failed or was turned down" : e.text)
        }
    }

    private func files(_ files: [Conversation.File]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("FILES CHANGED · \(files.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(files) { f in
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)])
                } label: {
                    HStack(spacing: 8) {
                        Text(f.created ? "A" : "M").foregroundStyle(f.created ? Tone.okText : Tone.warnText).frame(width: 10)
                        Text(relative(f.path)).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.subheadline.monospaced())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(f.created ? "Created" : "Edited") · \(f.path) · click to show in Finder")
            }
        }
        .padding(.top, 8)
    }

    private func relative(_ path: String) -> String {
        path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : Fmt.shortPath(path)
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: ci)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

struct UsageTab: View {
    let model: AppModel
    var pick: (String) -> Void = { _ in }
    @AppStorage("usageChartKey") private var chartKey = "five_hour"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let u = model.usage {
                    HStack(alignment: .center, spacing: 16) {
                        Dot(mood: model.mood(for: model.closestWindow), percent: model.shownPercent, size: 44, celebrate: false)
                        VStack(spacing: 8) {
                            ForEach(u.windows) { w in Meter(window: w, forecast: model.forecast(w), checking: model.canCheckUsage).font(.callout) }
                        }
                        .frame(maxWidth: 460)
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Shared account").font(.body.weight(.semibold))
                            InfoButton(topic: "Shared account", text: "Everyone on your Claude account shares these limits, so use in the Claude app, on claude.ai or on another computer counts too.")
                            Spacer()
                            Text(model.usageIsAccount ? "Read from Anthropic" : "From Claude Code on this Mac").foregroundStyle(.secondary)
                        }
                        if model.lastHour.total >= 1 { LastHourBar(model: model) }
                        else { Text("Nobody on your account used it in the last hour.").foregroundStyle(.secondary) }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Color.primary.opacity(0.05)))

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(chartKey == "five_hour" ? "5-hour limit, last 24 hours" : "Weekly limit, last 7 days")
                                .font(.body.weight(.semibold))
                            InfoButton(topic: "the usage chart", text: "The same numbers /usage shows. The dashed line is where you're heading at your current pace.")
                            Spacer()
                            Picker("", selection: $chartKey) {
                                Text("5-hour").tag("five_hour")
                                Text("Weekly").tag("seven_day")
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                        UsageChart(window: u.window(chartKey), samples: model.samples, key: chartKey,
                                   span: chartKey == "five_hour" ? 24 * 3600 : 7 * 24 * 3600,
                                   forecast: u.window(chartKey).map(model.forecast) ?? .unknown)
                            .id(chartKey)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Color.primary.opacity(0.05)))

                    WeekView(model: model)

                    UsageHeatmapView(samples: model.samples)

                    ProjectUsageView(model: model, pick: pick)

                    Text("Updated \(Fmt.ago(u.updatedAt))\(u.model.map { " · \($0)" } ?? "")")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView("No usage numbers yet", systemImage: "chart.xyaxis.line",
                                           description: Text("They show up after your next Claude Code message."))
                        .frame(maxWidth: .infinity, minHeight: 360)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ProjectUsageView: View {
    let model: AppModel
    let pick: (String) -> Void
    @AppStorage("projectUsageSpan") private var span = "five_hour"
    @State private var entries: [ProjectUsage.Entry]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let shown = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(span == "five_hour" ? "Tokens by project, last 5 hours" : "Tokens by project, last 7 days")
                    .font(.body.weight(.semibold))
                InfoButton(topic: "Tokens by project", text: "Input, output and cache-write tokens from your transcripts. Click a project to see its sessions.")
                Spacer()
                Picker("", selection: $span) {
                    Text("5 hours").tag("five_hour")
                    Text("7 days").tag("seven_day")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let entries {
                if entries.isEmpty {
                    Text("No Claude Code replies in this period.").font(.callout).foregroundStyle(.secondary)
                } else {
                    let most = Double(entries[0].tokens)
                    ForEach(entries.prefix(Self.shown)) { e in bar(e, share: Double(e.tokens) / most) }
                    if entries.count > Self.shown {
                        Text("and \(entries.count - Self.shown) more").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Color.primary.opacity(0.05)))
        .task(id: span) {
            entries = nil
            let since = Date().addingTimeInterval(span == "five_hour" ? -5 * 3600 : -7 * 86400)
            let e = await model.projectUsage(since: since)
            withAnimation(Motion.spring(reduced: reduceMotion)) { entries = e }
        }
    }

    private func bar(_ e: ProjectUsage.Entry, share: Double) -> some View {
        Button { pick(e.folder) } label: {
            HStack(spacing: 12) {
                Text(Fmt.folderTitle(e.folder)).lineLimit(1).truncationMode(.middle)
                    .frame(width: 150, alignment: .leading)
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 3).fill(Color.gray.opacity(0.6))
                        .frame(width: max(3, g.size.width * share))
                        .frame(maxHeight: .infinity)
                }
                .frame(height: 14)
                Text(Fmt.tokens(e.tokens)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help("Show sessions in \(Fmt.shortPath(e.folder))")
        .accessibilityLabel("\(Fmt.folderTitle(e.folder)), \(Fmt.tokens(e.tokens)) tokens")
    }
}

struct UsageChart: View {
    let window: LimitWindow?
    let samples: [UsageSample]
    let key: String
    let span: TimeInterval
    let forecast: Forecast
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Point: Identifiable {
        let at: Date
        let percent: Double
        var segment = 0
        var id: String { "\(segment)-\(at.timeIntervalSince1970)" }
    }

    /// Splits the line at each reset and carries each piece up to its reset, so a reset reads as a break, not a drop.
    static func segments(_ points: [Point], resets: [Date]) -> [Point] {
        var out: [Point] = []
        var seg = 0
        for p in points {
            while seg < resets.count, p.at >= resets[seg] {
                if let last = out.last, last.segment == seg { out.append(Point(at: resets[seg], percent: last.percent, segment: seg)) }
                seg += 1
            }
            out.append(Point(at: p.at, percent: p.percent, segment: seg))
        }
        return out
    }

    var body: some View {
        let now = Date()
        let start = now.addingTimeInterval(-span)
        var points = samples.filter { $0.key == key && $0.at >= start }.sorted { $0.at < $1.at }.map { Point(at: $0.at, percent: $0.percent) }
        // Carry the latest value up to now (readings are only logged when they change).
        if let w = window, !points.isEmpty { points.append(Point(at: now, percent: w.percent(at: now))) }
        // Readings give the same reset a minute or two apart; windows are hours apart, so close ones are one reset.
        let resets = Set(samples.filter { $0.key == key }.compactMap(\.resetsAt)).filter { $0 > start && $0 <= now }.sorted()
            .reduce(into: [Date]()) { out, r in
                if let last = out.last, r.timeIntervalSince(last) < 600 { out[out.count - 1] = r } else { out.append(r) }
            }
        let pieces = Self.segments(points, resets: resets)
        let eta: Date? = if case .reachesLimit(let at) = forecast, at > now { at } else { nil }

        return Group {
            if points.count < 2 {
                ContentUnavailableView("Not enough readings yet", systemImage: "chart.xyaxis.line",
                                       description: Text("The chart fills in as you use Claude Code."))
                    .frame(height: 220)
            } else {
                Chart {
                    RuleMark(y: .value("Alert", Notifier.warnAt)).foregroundStyle(Tone.waiting.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) { Text("Warn at \(Int(Notifier.warnAt))%").font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(resets, id: \.self) { r in
                        // With a forecast drawn, "reset" would sit on its "100% at …" label, so the line goes unlabelled.
                        // Solid: the time grid is dashed, and a dashed reset beside a grid line read as two resets.
                        RuleMark(x: .value("Reset", r)).foregroundStyle(Color.secondary.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            // Kept inside the chart: above the top line it was cut in half.
                            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                if eta == nil { Text("reset").font(.subheadline).foregroundStyle(.secondary) }
                            }
                    }
                    ForEach(pieces) { p in
                        AreaMark(x: .value("Time", p.at), y: .value("Used", p.percent), series: .value("Series", "Used \(p.segment)"))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(Color.gray.opacity(0.15))
                        LineMark(x: .value("Time", p.at), y: .value("Used", p.percent), series: .value("Series", "Used \(p.segment)"))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(Color.primary.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    if let eta, let last = points.last {
                        ForEach([(last.at, last.percent), (eta, 100.0)], id: \.0) { at, pct in
                            LineMark(x: .value("Time", at), y: .value("Used", pct), series: .value("Series", "Pace"))
                                .foregroundStyle(Tone.waiting)
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        }
                        PointMark(x: .value("Time", eta), y: .value("Used", 100))
                            .foregroundStyle(Tone.waiting)
                            .annotation(position: .leading) {
                                Text("100% at \(Fmt.clock(eta))").font(.subheadline.weight(.medium)).foregroundStyle(Tone.warnText)
                            }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: start...max(now, eta ?? now), range: .plotDimension(startPadding: 0, endPadding: 28))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: span > 86400 ? .dateTime.weekday(.abbreviated).day() : .dateTime.hour().minute())
                } }
                .chartYAxis { AxisMarks(values: [0, 25, 50, 75, 100]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let n = v.as(Int.self) { Text("\(n)%") } }
                } }
                .padding(.top, 22)
                .frame(height: 242)
                .mask {
                    GeometryReader { g in
                        Rectangle().frame(width: revealed ? g.size.width : 0).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onAppear {
                    if reduceMotion { revealed = true } else { withAnimation(.easeOut(duration: 0.6)) { revealed = true } }
                }
                .accessibilityLabel("\(key == "five_hour" ? "5-hour" : "Weekly") usage over time, now \(Int(points.last?.percent ?? 0)) percent")
            }
        }
    }
}


struct InfoButton: View {
    let topic: String
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle") }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(text)
            .accessibilityLabel("About \(topic)")
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading).padding(12)
            }
    }
}

struct UsageHeatmapView: View {
    let samples: [UsageSample]
    @State private var map = UsageHeatmap()

    var body: some View {
        let m = map
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("When you use the most, last 7 days").font(.body.weight(.semibold))
                InfoButton(topic: "the usage heatmap", text: "Each square is one hour. Darker means more of your 5-hour limit went in that hour.")
                Spacer()
            }
            if m.peak <= 0 {
                Text("Not enough readings yet. This fills in as you use Claude Code.").font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    GridRow {
                        Text("")
                        ForEach(0..<24, id: \.self) { h in
                            Text(h % 6 == 0 ? "\(h)" : "").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                    }
                    ForEach(0..<7, id: \.self) { d in
                        GridRow {
                            Text(m.weekdaySymbols[d]).font(.subheadline).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
                            ForEach(0..<24, id: \.self) { h in
                                let v = m.cells[d][h]
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(v > 0 ? heat(v / m.peak) : Color.secondary.opacity(0.08))
                                    .frame(height: 14)
                                    .help(v > 0 ? "\(m.weekdaySymbols[d]) \(Fmt.hour(h)) · +\(Int(v.rounded())) points" : "")
                            }
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summary(m))
                (Text(busiest(m)).foregroundStyle(.secondary) + Text(hits(m)).foregroundStyle(Tone.warnText)).font(.callout)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Color.primary.opacity(0.05)))
        .task(id: "\(samples.count)-\(samples.last?.at.timeIntervalSince1970 ?? 0)") { map = UsageHeatmap.compute(samples) }
    }

    private func heat(_ x: Double) -> Color { Color.primary.opacity(0.1 + 0.75 * x) }

    private func busiest(_ m: UsageHeatmap) -> String { m.busiest.map { "Busiest: \($0.day) \(hour($0.from))–\(hour($0.to))." } ?? "" }
    private func hits(_ m: UsageHeatmap) -> String { m.limitHits > 0 ? " You reached the 5-hour limit \(Fmt.count(m.limitHits, "time"))." : "" }

    private func summary(_ m: UsageHeatmap) -> String { busiest(m) + hits(m) }

    private func hour(_ h: Int) -> String {
        Calendar.current.date(bySettingHour: h % 24, minute: 0, second: 0, of: .now)?.formatted(.dateTime.hour()) ?? "\(h)"
    }
}

struct SessionTimeline: View {
    let entries: [Conversation.Entry]
    let waits: [LogEntry]
    let jump: (Int) -> Void

    private enum Lane: String, CaseIterable { case read = "Read", edit = "Edit", bash = "Bash", agents = "Agents", waited = "Waited" }

    private static func lane(_ e: Conversation.Entry) -> Lane? {
        guard e.kind == .tool else { return nil }
        switch e.text.split(separator: " ").first.map(String.init) ?? "" {
        case "Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch": return .read
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return .edit
        case "Bash": return .bash
        case "Task", "Agent": return .agents
        default: return nil
        }
    }

    var body: some View {
        let timed = entries.filter { $0.at != nil }
        if let first = timed.first?.at, let last = timed.last?.at, last.timeIntervalSince(first) >= 60 {
            let span = last.timeIntervalSince(first)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Lane.allCases, id: \.self) { lane in
                    HStack(spacing: 6) {
                        Text(lane.rawValue).font(.subheadline).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.06))
                                if lane == .waited {
                                    ForEach(waits.filter { $0.at >= first && $0.since <= last }) { w in
                                        let x = g.size.width * max(0, w.since.timeIntervalSince(first)) / span
                                        let width = max(3, g.size.width * min(w.waited, span) / span)
                                        RoundedRectangle(cornerRadius: 2).fill(Tone.waiting).frame(width: width).offset(x: min(x, g.size.width - width))
                                            .help("Waited \(Fmt.duration(w.waited)) on you · \(w.answer ?? "")")
                                    }
                                } else {
                                    ForEach(timed.filter { Self.lane($0) == lane }) { e in
                                        let x = g.size.width * (e.at?.timeIntervalSince(first) ?? 0) / span
                                        Rectangle().fill(color(lane)).frame(width: 3).offset(x: min(x, g.size.width - 3))
                                            .contentShape(Rectangle().inset(by: -2))
                                            .help("\(e.at.map(Fmt.clock) ?? "") · \(e.text)")
                                            .onTapGesture { jump(e.id) }
                                    }
                                }
                            }
                        }
                        .frame(height: 10)
                    }
                }
                HStack {
                    Text(Fmt.clock(first))
                    Spacer()
                    Text(Fmt.clock(last))
                }
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().padding(.leading, 58)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: Radius.row).fill(Color.primary.opacity(0.04)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary(timed))
        }
    }

    private func color(_ lane: Lane) -> Color {
        switch lane { case .read: Color.secondary; case .edit: .teal; case .bash: .indigo; case .agents: .cyan; case .waited: Tone.waiting }
    }

    private func summary(_ timed: [Conversation.Entry]) -> String {
        let counts = Lane.allCases.filter { $0 != .waited }.map { l in "\(timed.filter { Self.lane($0) == l }.count) \(l.rawValue.lowercased())" }
        return "Timeline: " + counts.joined(separator: ", ") + ", waited on you \(waits.count == 1 ? "once" : "\(waits.count) times")"
    }
}

struct ApprovalsTab: View {
    let model: AppModel
    @State private var filter = Filter.all
    @State private var search = ""

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All", risky = "Risky", denied = "Denied", waits = "Waits"
        var id: String { rawValue }
    }

    private var rows: [LogEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return model.log.reversed().filter { e in
            switch filter {
            case .all: true
            case .risky: e.risk != nil
            case .denied: Self.turnedDown(e)
            case .waits: e.kind == .wait
            }
        }.filter { q.isEmpty || [$0.name, $0.cwd, $0.asked ?? "", $0.answer ?? ""].contains { $0.lowercased().contains(q) } }
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Spacer()
                Button("Export CSV…") { export() }.disabled(model.log.isEmpty)
            }
            // Ideal widths plus the gaps between columns fit a 980-point window, so Waited isn't cut.
            Table(rows) {
                TableColumn("Time") { e in Text(Self.time(e.at)).monospacedDigit().lineLimit(1).help(e.at.formatted(date: .abbreviated, time: .standard)) }
                    .width(min: 90, ideal: 96)
                TableColumn("Session") { e in Text(e.name).lineLimit(1).help(e.cwd) }.width(min: 80, ideal: 110)
                TableColumn("Asked") { e in
                    HStack(spacing: 4) {
                        if let risk = e.risk { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.riskText).help("Risky: \(risk)") }
                        Text(e.asked ?? e.tool ?? "").font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
                    }
                    .help(e.asked ?? "")
                }
                .width(min: 140, ideal: 190)
                TableColumn("Answer") { e in
                    Text(Self.shortAnswer(e)).lineLimit(1).foregroundStyle(Self.turnedDown(e) ? Tone.riskText : .primary).help(e.answer ?? "")
                }
                .width(min: 90, ideal: 150)
                TableColumn("From") { e in Text(Self.place(e.via)).lineLimit(1).foregroundStyle(.secondary) }.width(min: 60, ideal: 70)
                TableColumn("Waited") { e in Text(Fmt.duration(e.waited)).monospacedDigit().lineLimit(1).foregroundStyle(.secondary) }
                    .width(min: 50, ideal: 56)
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(model.log.isEmpty ? "No answers yet" : "Nothing matches", systemImage: "checkmark.shield",
                                           description: Text(model.log.isEmpty ? "Every prompt you answer, here or in the terminal, is listed for 30 days. It stays on this Mac." : "Try another filter."))
                }
            }
            Text("Kept for 30 days on this Mac. Rules Claude Code applies by itself never reach Heydot and aren't listed.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    /// Today: the time. This week: the weekday. Older: "3 Dec, 15:30", short enough for the column.
    static func time(_ d: Date) -> String {
        if d.timeIntervalSinceNow > -6 * 86400 { return Fmt.clock(d) }
        return d.formatted(.dateTime.day().month(.abbreviated)) + ", " + d.formatted(date: .omitted, time: .shortened)
    }

    /// From already says Terminal, so the answer drops it: "Denied in the terminal" fits as "Denied".
    static func shortAnswer(_ e: LogEntry) -> String {
        guard let a = e.answer, e.via == .terminal else { return e.answer ?? "" }
        if a == "Answered in the terminal" { return "Answered" }
        return a.replacingOccurrences(of: " (in the terminal)", with: "").replacingOccurrences(of: " (answered in the terminal)", with: "")
            .replacingOccurrences(of: " in the terminal", with: "")
    }

    static func turnedDown(_ e: LogEntry) -> Bool { e.answer.map { $0.hasPrefix("Denied") || $0.contains("didn't run") } ?? false }

    static func place(_ v: LogEntry.Via?) -> String {
        switch v {
        case .menu?: "Menu"
        case .details?: "Details"
        case .notch?: "Alert"
        case .notification?: "Notification"
        case .terminal?: "Terminal"
        case .rule?: "Auto"
        case nil: ""
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "heydot-approvals.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ActivityLog.csv(model.log).write(to: url, atomically: true, encoding: .utf8) }
        catch { model.banner = Banner(text: "Couldn't save it. \(error.localizedDescription)", isError: true) }
    }
}

struct WeekView: View {
    let model: AppModel
    @State private var week: WeekSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("This week").font(.body.weight(.semibold))
                InfoButton(topic: "This week", text: "Your last 7 days on this Mac: prompts answered, how long they waited and when the 5-hour limit ran out.")
                Spacer()
            }
            if let w = week {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    tile("\(w.answered)", w.answered == 0 ? "prompts answered" : "prompts answered · \(w.answeredHere) here")
                    tile(w.medianAnswer.map(Self.short) ?? "—", "usual time to answer")
                    tile(Self.short(w.waitedOnYou), "Claude waited on you")
                    tile("\(w.limitHits)", w.limitHits == 1 ? "5-hour limit hit" : "5-hour limit hits")
                    if let b = w.busiest { tile(Fmt.folderTitle(b.folder), "busiest · \(Int((b.share * 100).rounded()))% of tokens") }
                    if let r = w.usualRunOut { tile(runOut(r), "when it usually runs out") }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Color.primary.opacity(0.05)))
        .task(id: model.log.count) {
            let projects = await model.projectUsage(since: Date().addingTimeInterval(-7 * 86400))
            let (log, samples) = (model.log, model.samples)
            week = await Task.detached { WeekSummary.compute(log, samples: samples, projects: projects) }.value
        }
    }

    static func short(_ t: TimeInterval) -> String { t < 60 ? "\(Int(t)) s" : Fmt.duration(t) }

    private func tile(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Text(caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Radius.row).fill(Color.primary.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    private func runOut(_ c: DateComponents) -> String {
        let hour = Fmt.hour(c.hour ?? 0)
        guard let wd = c.weekday else { return "around \(hour)" }
        return "\(Calendar.current.shortWeekdaySymbols[wd - 1]) \(hour)"
    }
}

/// Deletes from the last day, each with Restore. Gone from here once the Trash is emptied.
struct DeletedTab: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.deletedItems.isEmpty {
                ContentUnavailableView("Nothing deleted today", systemImage: "trash",
                                       description: Text("Sessions you delete stay here for a day. Restore puts them back."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.deletedItems) { item in
                    HStack(spacing: 12) {
                        Image(systemName: "trash").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).lineLimit(1)
                            Text("\(Fmt.folderTitle(item.cwd)) · deleted \(Fmt.clock(item.at)) · \(Fmt.count(item.moved.count, "item"))")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Restore") { model.restore(item) }
                    }
                    .padding(.vertical, 2)
                }
                Text("Kept for a day while the files are still in the Trash.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }
}
