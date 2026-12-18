import Foundation

/// What the desktop widget shows, written by the app to ~/.claude/heydot/widget.json. The widget is sandboxed
/// and reads only this file, so it never has to understand Claude Code's own files.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public struct Session: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case working, waiting, idle }
        public let name: String
        public let state: State
        public let detail: String
        public init(name: String, state: State, detail: String) { (self.name, self.state, self.detail) = (name, state, detail) }
    }

    public let fiveHour: Double?
    public let weekly: Double?
    public let resetsAt: Date?
    public let sessions: [Session]

    public init(fiveHour: Double?, weekly: Double?, resetsAt: Date?, sessions: [Session]) {
        (self.fiveHour, self.weekly, self.resetsAt, self.sessions) = (fiveHour, weekly, resetsAt, sessions)
    }

    public var waiting: Int { sessions.filter { $0.state == .waiting }.count }
    public var working: Int { sessions.filter { $0.state == .working }.count }

    public static let fileName = "widget.json"

    public static func load(_ url: URL) -> WidgetSnapshot? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return (try? Data(contentsOf: url)).flatMap { try? dec.decode(WidgetSnapshot.self, from: $0) }
    }

    public func save(_ url: URL) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        try? enc.encode(self).write(to: url, options: .atomic)
    }
}
