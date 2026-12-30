import AppKit

/// Read the short name and work signal together from the same validated PID.
struct ClaudeSession {
    let name: String?
    let working: Bool

    private struct Registration: Decodable {
        let pid: Int32
        let startedAt: UInt64  // milliseconds since epoch
        let name: String?
        let nameSource: String?
        let status: String?
        let statusUpdatedAt: UInt64?
        let parkedJobId: String?
    }

    static func lookup(_ id: ProcessID) -> Self? {
        guard let data = RegistrationFile.readData(".claude/sessions/\(id.pid).json") else { return nil }
        return read(data, for: id)
    }

    static func read(_ data: Data, for id: ProcessID, now: Date = .now) -> Self? {
        let start = id.start / 1_000
        guard let registration = RegistrationFile.decode(Registration.self, from: data),
              registration.pid == id.pid, start > 0,
              registration.startedAt >= start, registration.startedAt - start <= 10_000 else { return nil }
        let updated = registration.statusUpdatedAt ?? 0
        let working = registration.status == "busy" && registration.parkedJobId == nil &&
            updated >= registration.startedAt && Double(updated) <= now.timeIntervalSince1970 * 1_000
        return Self(name: shortName(registration), working: working)
    }

    private static func shortName(_ registration: Registration) -> String? {
        guard let source = registration.nameSource, ["user", "auto"].contains(source),
              let name = registration.name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard !name.isEmpty, name.count <= 64,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        guard (name as NSString).size(withAttributes: [.font: font]).width <= 100 else { return nil }
        return name
    }
}
