import HeydotCore
import AppIntents
import Foundation

// Shortcuts actions and a Focus filter. Shortcuts finds them through Resources/Metadata.appintents, which
// scripts/build-app.sh regenerates whenever Xcode's metadata tool is there (commit the result when these change).
// Approving prompts is deliberately not an action: answering stays where the risk checks are.

enum Intents {
    @MainActor static weak var model: AppModel?

    @MainActor static func app() throws -> AppModel {
        guard let model else { throw Failure.notRunning }
        return model
    }

    enum Failure: Error, CustomLocalizedStringResourceConvertible {
        case notRunning, noSuchSession(String), noFolder(String), noUsage
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .notRunning: "Heydot isn't running."
            case .noSuchSession(let n): "No running session is called \(n)."
            case .noFolder(let f): "There's no folder at \(f)."
            case .noUsage: "No usage numbers yet. They arrive with your next Claude Code message."
            }
        }
    }
}

enum UsageWindow: String, AppEnum {
    case fiveHour, weekly
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Usage limit"
    static let caseDisplayRepresentations: [UsageWindow: DisplayRepresentation] = [.fiveHour: "5-hour limit", .weekly: "Weekly limit"]
}

struct GetUsageIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Claude usage"
    static let description = IntentDescription("How much of a Claude usage limit is used, from 0 to 100.")
    @Parameter(title: "Limit", default: .fiveHour) var window: UsageWindow

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$window) usage") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let u = try Intents.app().usage
        let w = window == .fiveHour ? u?.fiveHour : u?.weekly
        guard let w else { throw Intents.Failure.noUsage }
        return .result(value: w.percent().rounded())
    }
}

enum SessionState: String, AppEnum {
    case all, waiting, working, idle
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sessions"
    static let caseDisplayRepresentations: [SessionState: DisplayRepresentation] = [.all: "All running", .waiting: "Waiting for you", .working: "Working", .idle: "Idle"]
}

struct GetSessionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Claude Code sessions"
    static let description = IntentDescription("The names of running Claude Code sessions.")
    @Parameter(title: "Which", default: .all) var which: SessionState

    static var parameterSummary: some ParameterSummary { Summary("Get \(\.$which) sessions") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let model = try Intents.app()
        let state: LiveSession.State? = switch which { case .all: nil; case .waiting: .blocked; case .working: .busy; case .idle: .idle }
        return .result(value: model.live.filter { !$0.isLeftover && (state == nil || $0.state == state) }.map(model.displayName))
    }
}

struct StartSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a Claude Code session"
    static let description = IntentDescription("Opens a new session in a folder, in your terminal or on your phone.")
    @Parameter(title: "Folder path") var folder: String
    @Parameter(title: "First prompt") var prompt: String?
    @Parameter(title: "On your phone", default: false) var phone: Bool

    static var parameterSummary: some ParameterSummary { Summary("Start a session in \(\.$folder)") { \.$prompt; \.$phone } }

    @MainActor func perform() async throws -> some IntentResult {
        let model = try Intents.app()
        let path = (folder as NSString).expandingTildeInPath
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue else { throw Intents.Failure.noFolder(folder) }
        if phone { await model.newOnPhone(folder: path, name: "", prompt: prompt ?? "") } else { model.newInTerminal(folder: path, name: "", prompt: prompt ?? "") }
        return .result()
    }
}

struct OpenSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Show a Claude Code session"
    static let description = IntentDescription("Brings a running session's window to the front.")
    @Parameter(title: "Session name") var name: String

    @MainActor func perform() async throws -> some IntentResult {
        let model = try Intents.app()
        let running = model.live.filter { !$0.isLeftover }
        guard let s = running.first(where: { model.displayName($0).caseInsensitiveCompare(name) == .orderedSame })
                ?? running.first(where: { model.displayName($0).localizedCaseInsensitiveContains(name) }) else { throw Intents.Failure.noSuchSession(name) }
        model.open(s)
        return .result()
    }
}

struct OpenMenuIntent: AppIntent {
    static let title: LocalizedStringResource = "Open the Heydot menu"
    @MainActor func perform() async throws -> some IntentResult {
        _ = try Intents.app()
        StatusMenu.open()
        return .result()
    }
}

struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(Fmt.folderTitle(id))", subtitle: "\(Fmt.shortPath(id))") }
}

struct ProjectQuery: EntityQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [ProjectEntity] { identifiers.map(ProjectEntity.init) }
    @MainActor func suggestedEntities() async throws -> [ProjectEntity] {
        guard let model = Intents.model else { return [] }
        var seen = Set<String>()
        return (model.live.map(\.cwd) + model.history.map(\.cwd)).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(30).map(ProjectEntity.init)
    }
}

/// In a Focus with this filter, alerts come only from the chosen projects; the rest stay in the menu.
struct HeydotFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Heydot alerts"
    static let description = IntentDescription("Choose which projects can alert you in this Focus.")
    @Parameter(title: "Alert only for") var projects: [ProjectEntity]?

    var displayRepresentation: DisplayRepresentation {
        let names = (projects ?? []).map { Fmt.folderTitle($0.id) }
        return DisplayRepresentation(title: names.isEmpty ? "All projects" : "Only \(names.joined(separator: ", "))")
    }

    static let key = "focusAlertProjects"

    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set((projects ?? []).map(\.id), forKey: Self.key)
        return .result()
    }

    /// With the filter on and a project list set, only those folders get through.
    static func allows(cwd: String?) -> Bool {
        let list = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !list.isEmpty, let cwd else { return true }
        return list.contains { cwd == $0 || cwd.hasPrefix($0 + "/") }
    }
}
