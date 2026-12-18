import HeydotCore
import SwiftUI

struct ApprovalCard: View {
    let model: AppModel
    let request: ApprovalRequest
    var roomy = false
    var selected = false
    @State private var expanded = false
    @State private var denying = false
    @State private var reason = ""
    @FocusState private var reasonFocused: Bool
    @State private var effect: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let previewLines = 8

    private var via: LogEntry.Via { roomy ? .details : .menu }
    private var isTest: Bool { request.sessionId == AppModel.testSessionId }

    private var outcome: ApprovalAnswer? { model.outcomes[request.id] }
    private var risk: String? { request.risk }
    private var tint: Color {
        switch outcome {
        case .deny, .denyWith: Tone.risky
        case .allow, .acceptEdits, .planAskingEdits, .allowDirectories, .answers: Tone.done
        case .terminal: .secondary
        case nil: risk == nil ? Tone.waiting : Tone.risky
        }
    }

    private var word: String {
        if isTest { return "Test prompt · nothing runs" }
        if request.customRule != nil { return "Risky · your rule" }
        if let risk { return "Risky · \(risk)" }
        switch request.kind {
        case .permission: return "Waiting for you"
        case .plan: return "Plan to review"
        case .question: return request.questions.count == 1 ? "Question" : "\(request.questions.count) questions"
        }
    }

    private var name: String { model.sessionName(request.sessionId, cwd: request.cwd) }

    private var sentence: String {
        switch request.kind {
        case .permission: return "\(name) wants to \(request.toolName == "Bash" ? "run" : "use") \(request.toolTitle)"
        case .plan: return "\(name) has a plan for you"
        case .question: return "\(name) asks"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if outcome == nil {
                    Image(systemName: request.symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(risk == nil ? Tone.warnText : Tone.riskText)
                        .accessibilityHidden(true)
                }
                Text(word.uppercased()).font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(outcome == nil ? (risk == nil ? Tone.warnText : Tone.riskText) : tint)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let end = request.movesToTerminalAt, outcome == nil {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, Int(end.timeIntervalSince(ctx.date).rounded(.up)))
                        Text("\(left / 60):\(String(format: "%02d", left % 60))").font(.subheadline.monospacedDigit())
                            .foregroundStyle(left <= 15 ? Tone.warnText : .secondary).lineLimit(1).fixedSize()
                            .help("Answer here within this time, or it moves to the terminal")
                            .accessibilityLabel("\(left) seconds left to answer here")
                    }
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        let m = Int(ctx.date.timeIntervalSince(request.receivedAt) / 60)
                        Text(m < 1 ? "now" : Fmt.span(Double(m) * 60)).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                    }
                }
                IconButton(symbol: "terminal", help: "Answer in the terminal") {
                    // Claude Code shows its own prompt only once a holding hook lets go.
                    if request.movesToTerminalAt != nil { model.answer(request.id, .terminal) }
                    model.openSession(id: request.sessionId)
                }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(sentence).font(.body.weight(.semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    if let place = Fmt.place(request.cwd, branch: model.branches[request.cwd], name: name) {
                        Text(place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    if let mode = model.modeLabel(request.sessionId) { ModeChip(label: mode) }
                }
            }
            .accessibilityElement(children: .combine)
            .help(risk.map { "This one \($0). Shortcuts can't allow it; click Allow once if you're sure." } ?? request.cwd)
            if let away = model.away[request.sessionId], let short = away.short {
                Text(short).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(away.line ?? short)
            }
            if let d = request.description, request.kind == .permission {
                Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let word = request.customRule {
                Text("Contains “\(word)”, a word you marked risky in Settings").font(.callout).foregroundStyle(Tone.riskText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !request.detail.isEmpty {
                let lines = request.detail.split(separator: "\n", omittingEmptySubsequences: false)
                let long = !roomy && lines.count > Self.previewLines
                ScrollView {
                    Text(styled(long && !expanded ? lines.prefix(Self.previewLines).joined(separator: "\n") : request.detail))
                        .font(request.kind == .plan ? .callout : .subheadline.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: roomy ? 520 : expanded ? 260 : 150)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: Radius.inner).fill(Color.primary.opacity(0.05)))
                .overlay { if risk != nil { RoundedRectangle(cornerRadius: Radius.inner).strokeBorder(Tone.risky.opacity(0.6)) } }
                if long {
                    Button(expanded ? "Show less" : "Show all \(lines.count) lines") { withAnimation(Motion.spring(reduced: reduceMotion)) { expanded.toggle() } }
                        .buttonStyle(.link).font(.subheadline)
                }
            }
            if risk != nil, request.toolName == "Bash", outcome == nil { whatItDoes }
            switch request.kind {
            case .permission: permissionButtons
            case .plan: planButtons
            case .question: QuestionForm(questions: request.questions) { model.answer(request.id, .answers($0), via: via) }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Radius.row).fill(Color.primary.opacity(0.05)))
        .overlay { if selected { RoundedRectangle(cornerRadius: Radius.row).strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.5) } }
        .overlay { if let o = outcome { outcomeView(o) } }
        .accessibilityElement(children: .contain)
        .animation(Motion.snappy(reduceMotion), value: outcome)
    }

    static func transition(_ outcome: ApprovalAnswer?, reduced: Bool) -> AnyTransition {
        if reduced { return .opacity }
        let denied: Bool = switch outcome { case .deny, .denyWith: true; default: false }
        return .asymmetric(insertion: .push(from: .top),
                           removal: denied ? .move(edge: .leading).combined(with: .opacity)
                                           : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
    }

    /// Worked out on this Mac without running anything or asking a model.
    private var whatItDoes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What will this do?").font(.subheadline.weight(.semibold))
            Text(effect ?? "Can't tell what this changes. Read it first.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(effect == nil ? .secondary : .primary)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Radius.inner).fill(Color.primary.opacity(0.05)))
        .task(id: request.id) {
            let (cmd, cwd) = (request.detail, request.cwd)
            effect = await Task.detached { BlastRadius.explain(cmd, cwd: cwd) }.value
        }
    }

    private func outcomeView(_ o: ApprovalAnswer) -> some View {
        let (text, symbol, color): (String, String, Color) = switch o {
        case .deny: ("Denied", "xmark.circle.fill", Tone.riskText)
        case .denyWith: ("Denied, with your reason", "xmark.circle.fill", Tone.riskText)
        case .answers: ("Answer sent", "checkmark.circle.fill", Tone.okText)
        case .allow(let always, let scope):
            (request.kind == .plan ? "Plan approved" : !always ? "Allowed"
             : scope == .session ? "Allowed for this session" : scope == .project ? "Always allowed in \(Fmt.folderTitle(request.cwd))" : "Always allowed in every project",
             "checkmark.circle.fill", Tone.okText)
        case .acceptEdits: ("Allowed", "checkmark.circle.fill", Tone.okText)
        case .planAskingEdits: ("Plan approved", "checkmark.circle.fill", Tone.okText)
        case .allowDirectories: ("Allowed \(request.directoryLabel ?? "the folder") for this session", "checkmark.circle.fill", Tone.okText)
        case .terminal: ("Answered in the terminal", "terminal.fill", .secondary)
        }
        return ZStack {
            RoundedRectangle(cornerRadius: Radius.row).fill(.background.opacity(0.88))
            RoundedRectangle(cornerRadius: Radius.row).fill(color.opacity(0.1))
            OutcomeBadge(text: text, symbol: symbol, color: color)
        }
        .transition(.opacity)
    }

    private func styled(_ detail: String) -> AttributedString {
        if request.kind == .plan { return Self.plan(detail) }
        guard request.kind == .permission, ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(request.toolName) else {
            return AttributedString(detail)
        }
        var out = AttributedString()
        for (i, line) in detail.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var a = AttributedString((i == 0 ? "" : "\n") + line)
            a.foregroundColor = i == 0 ? .secondary : line.hasPrefix("- ") ? Tone.risky : line.hasPrefix("+ ") ? Tone.done : .primary
            out += a
        }
        return out
    }

    // Text renders only inline Markdown, so headings and list markers are converted by hand.
    static func plan(_ markdown: String) -> AttributedString {
        var out = AttributedString()
        for (i, raw) in markdown.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = String(raw), heading = false
            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line.removeSubrange(r)
                heading = true
            } else if let r = line.range(of: #"^\s*[-*+]\s+"#, options: .regularExpression) {
                let indent = String(line[r].prefix { $0 == " " })
                line.replaceSubrange(r, with: indent + "• ")
            }
            var a = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line)
            if heading { a.font = .callout.weight(.semibold) }
            if i > 0 { out += AttributedString("\n") }
            out += a
        }
        return out
    }

    @ViewBuilder private var permissionButtons: some View {
        if denying { denyForm } else { decideButtons }
    }

    private var denyForm: some View {
        HStack(spacing: 8) {
            TextField("Tell Claude why (optional)", text: $reason)
                .textFieldStyle(.roundedBorder)
                .focused($reasonFocused)
                .onSubmit(deny)
                // A pass later: set while the field is still being inserted, the focus doesn't take.
                .task { reasonFocused = true }
                .onExitCommand { denying = false }
            Button("Cancel") { denying = false }
            Button("Deny", role: .destructive, action: deny).keyboardShortcut(.defaultAction)
        }
    }

    private func deny() {
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        model.answer(request.id, why.isEmpty ? .deny : .denyWith(reason: why), via: via)
    }

    @ViewBuilder private var decideButtons: some View {
        if risk != nil { riskyButtons } else { normalButtons }
    }

    // Risky: Deny is the primary button and sits where Allow usually is, so a habit click is the safe one.
    private var riskyButtons: some View {
        HStack {
            Button("Allow once") { model.answer(request.id, .allow(always: false), via: via) }
                .help("Allows just this run. Risky commands can't be always allowed.")
            Spacer()
            Button("Deny…") { withAnimation(Motion.snappy(reduceMotion)) { denying = true } }
                .buttonStyle(.borderedProminent).tint(Tone.risky)
                .help("Deny it, and tell Claude why if you like")
        }
    }

    private var normalButtons: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Deny…") { withAnimation(Motion.snappy(reduceMotion)) { denying = true } }
                    .help("Deny it, and tell Claude why if you like")
                Spacer()
                if let rule = request.alwaysLabel {
                    Menu("For this session") {
                        ForEach([RuleScope.project, .everywhere], id: \.self) { scope in
                            Button(scope == .project ? "Always allow in \(Fmt.folderTitle(request.cwd))" : "Always allow in every project") { model.answer(request.id, .allow(always: true, scope: scope), via: via) }
                        }
                    } primaryAction: { model.answer(request.id, .allow(always: true, scope: .session), via: via) }
                    .menuStyle(.borderedButton).fixedSize()
                    .help("Allows \(rule) until this session ends. The arrow keeps it for this project or every project.")
                    .padding(.trailing, 4)
                }
                if let folders = request.directoryLabel {
                    Button("Allow \(folders) for this session") { model.answer(request.id, .allowDirectories, via: via) }
                        .help("Lets Claude work in \(request.alwaysDirectories.map(Fmt.shortPath).joined(separator: ", ")) without asking until the session ends")
                        .padding(.trailing, 4)
                }
                Button("Allow") { model.answer(request.id, .allow(always: false), via: via) }.buttonStyle(.borderedProminent)
            }
            if let rule = request.alwaysLabel {
                Text("Covers \(rule) until the session ends").font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(rule)
            }
        }
    }

    private var planButtons: some View {
        HStack {
            Spacer()
            Button("Approve, auto-accept edits") { model.approvePlan(request, acceptEdits: true, via: via) }
                .help("Approves the plan and lets Claude edit files in this session without asking")
            Button("Approve plan") { model.approvePlan(request, acceptEdits: false, via: via) }.buttonStyle(.borderedProminent)
        }
    }
}

extension ApprovalRequest {
    /// The folder names Claude Code offered to allow, for button titles.
    var directoryLabel: String? {
        alwaysDirectories.isEmpty ? nil : alwaysDirectories.map(Fmt.folderTitle).joined(separator: ", ")
    }

    var symbol: String {
        if risk != nil { return "exclamationmark.triangle.fill" }
        switch kind {
        case .permission: return "hand.raised.fill"
        case .plan: return "list.bullet.clipboard.fill"
        case .question: return "questionmark.bubble.fill"
        }
    }
}

struct QuestionForm: View {
    let questions: [ApprovalRequest.Question]
    let send: ([String: String]) -> Void
    @State private var picked: [String: [String]] = [:]
    @State private var other: [String: String] = [:]

    private var instant: Bool { questions.count == 1 && !questions[0].multiSelect }

    private func answer(_ q: ApprovalRequest.Question) -> String {
        let typed = (other[q.question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ((picked[q.question] ?? []) + (typed.isEmpty ? [] : [typed])).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Several questions scroll here, inside the card, so its header and countdown stay in sight.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // Indexed: two questions (or options) can share the same text.
                    ForEach(Array(questions.enumerated()), id: \.offset) { _, q in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(q.question).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in option(q, o, key: instant && i < 4 ? "\(i + 1)" : nil) }
                            TextField("Other…", text: Binding(get: { other[q.question] ?? "" }, set: { other[q.question] = $0 }))
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { if instant, !answer(q).isEmpty { send([q.question: answer(q)]) } }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            if !instant {
                HStack {
                    Spacer()
                    Button("Send") { send(Dictionary(questions.map { ($0.question, answer($0)) }, uniquingKeysWith: { a, _ in a })) }
                        .buttonStyle(.borderedProminent)
                        .disabled(questions.contains { answer($0).isEmpty })
                }
            }
        }
    }

    @ViewBuilder private func option(_ q: ApprovalRequest.Question, _ o: ApprovalRequest.Option, key: String?) -> some View {
        let on = picked[q.question]?.contains(o.label) ?? false
        Button {
            if instant { send([q.question: o.label]); return }
            var list = picked[q.question] ?? []
            if q.multiSelect { if on { list.removeAll { $0 == o.label } } else { list.append(o.label) } } else { list = [o.label] }
            picked[q.question] = list
        } label: {
            HStack(alignment: .top, spacing: 8) {
                if !instant { Image(systemName: q.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(o.label).font(.callout.weight(.medium))
                    if !o.description.isEmpty { Text(o.description).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if let key { Keycap(key) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.inner).fill(Color.primary.opacity(on ? 0.12 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct OutcomeBadge: View {
    let text: String
    let symbol: String
    let color: Color
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).symbolEffect(.bounce, value: shown)
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(color)
        .onAppear { shown = !reduceMotion }
        .accessibilityElement(children: .combine)
    }
}

struct QueuedCard: View {
    let model: AppModel
    let request: ApprovalRequest
    let open: () -> Void

    private var summary: String {
        switch request.kind {
        case .permission: return request.detail.split(separator: "\n").first.map(String.init) ?? request.toolName
        case .plan: return model.away[request.sessionId]?.short ?? "Has a plan for you"
        case .question: return request.questions.first?.question ?? model.away[request.sessionId]?.short ?? "Asks you something"
        }
    }

    var body: some View {
        let risk = request.risk
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: request.symbol).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(risk == nil ? Tone.warnText : Tone.riskText).frame(width: 18, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.sessionName(request.sessionId, cwd: request.cwd)).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(summary).font(request.kind == .permission ? .subheadline.monospaced() : .subheadline)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if let risk {
                    Text("RISKY").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(Tone.riskText).help("This one \(risk)")
                }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.row).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this prompt")
    }
}
