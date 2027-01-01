import Foundation

/// The updater can use the very same executable. Require the server's precise
/// registered process identity before counting any of its work.
enum CodexServer {
    // Only recognize bundled support processes beneath the verified daemon.
    // A similarly named user command in a project remains a normal worker.
    static func isHelper(_ name: String, path: String, serverPath: String) -> Bool {
        switch name {
        case "codex-code-mode-host":
            if path == (serverPath as NSString).deletingLastPathComponent + "/codex-code-mode-host" { return true }
            // The ChatGPT bundle puts the CLI in a nested app and the host
            // under the adjacent bin directory.
            let cli = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/"
            let app = "CodexCLI.app/Contents/MacOS/codex"
            return serverPath.hasSuffix(cli + app) &&
                path == serverPath.dropLast(app.count) + "bin/codex-code-mode-host"
        case "node_repl":
            let suffix = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"
            return path == suffix || path == FileManager.default.homeDirectoryForCurrentUser.path + suffix
        default: return false
        }
    }

    // Keep only the last verified role. Never cache a measurement or infer
    // overhead from a name, a reused PID or a different server's helper.
    struct Helpers {
        private var verified: [ProcessID: (server: ProcessID, binary: String)] = [:]

        mutating func mark(_ lines: inout [ProcessLine], server: ProcessID, source: any ProcessSource) {
            func executable(_ pid: Int32) -> String? {
                source.executable(pid) ?? source.executable(pid)
            }
            lazy var serverPath = executable(server.pid)
            for i in lines.indices {
                let line = lines[i]
                guard let start = line.start else { continue }
                let id = ProcessID(pid: line.pid, start: start)
                guard line.name == "codex-code-mode-host" || line.name == "node_repl" else {
                    if !verified.isEmpty { verified.removeValue(forKey: id) }
                    continue
                }
                let binary = executable(id.pid)
                if let binary, let serverPath, source.row(id.pid)?.id == id, source.row(server.pid)?.id == server {
                    guard CodexServer.isHelper(line.name, path: binary, serverPath: serverPath) else {
                        verified.removeValue(forKey: id)
                        continue
                    }
                    verified[id] = (server, binary)
                } else {
                    guard let prior = verified[id], prior.server == server,
                          prior.binary.hasSuffix("/" + line.name), binary == nil || binary == prior.binary else {
                        verified.removeValue(forKey: id)
                        continue
                    }
                    lines[i].helperUnverified = true
                }
                lines[i].serverHelper = true
            }
        }

        mutating func retain(owners: [ProcessID: ProcessID]) {
            if !verified.isEmpty { verified = verified.filter { owners[$0.key] == $0.value.server } }
        }
    }

    private struct Registration: Decodable {
        let pid: Int32
        let processIdentity: Identity
        struct Identity: Decodable {
            let startSeconds: UInt64
            let startMicroseconds: UInt64
        }
    }

    static func lookup() -> ProcessID? {
        guard let data = RegistrationFile.readData(".codex/app-server-daemon/daemon.pid") else { return nil }
        return identity(in: data)
    }

    static func identity(in data: Data) -> ProcessID? {
        guard let record = RegistrationFile.decode(Registration.self, from: data),
              record.pid > 1 else { return nil }
        let start = record.processIdentity
        guard start.startSeconds > 0, start.startMicroseconds < 1_000_000,
              start.startSeconds <= (UInt64.max - start.startMicroseconds) / 1_000_000 else { return nil }
        return ProcessID(pid: record.pid, start: start.startSeconds * 1_000_000 + start.startMicroseconds)
    }
}
