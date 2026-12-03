import Foundation

/// Adds `oats mcp` to Claude, from Settings → AI: the Claude app (its `claude_desktop_config.json`, edited in place,
/// other servers and keys kept, the original backed up once) and Claude Code (its own `claude mcp add`, user scope).
public enum ClaudeConnection {
    public static let serverName = MCPServer.name

    public static var desktopConfigURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude/claude_desktop_config.json")
    }

    /// The Claude app is installed (it has made its support folder).
    public static var hasDesktop: Bool {
        FileManager.default.fileExists(atPath: desktopConfigURL.deletingLastPathComponent().path)
    }

    // MARK: Claude app

    /// OpenOats's entry runs `command` (so a moved or renamed app reads as not installed).
    public static func isInDesktop(command: String, config: URL = desktopConfigURL) -> Bool {
        desktopCommand(config: config) == command
    }

    /// What the Claude app runs for this server, if it has an entry.
    public static func desktopCommand(config: URL = desktopConfigURL) -> String? {
        let entry = (try? readConfig(config))?["mcpServers"].flatMap { ($0 as? [String: Any])?[serverName] } as? [String: Any]
        return entry?["command"] as? String
    }

    /// An entry left pointing at an older copy of the app (moved, or renamed OpenOats → BettrOats) is pointed here.
    /// True when it changed.
    @discardableResult
    public static func followMovedApp(command: String, config: URL = desktopConfigURL) -> Bool {
        guard let old = desktopCommand(config: config), old != command, old.hasSuffix("/Contents/MacOS/oats") else { return false }
        return (try? addToDesktop(command: command, config: config)) != nil
    }

    public static func addToDesktop(command: String, config: URL = desktopConfigURL) throws {
        var json = try readConfig(config) ?? [:]
        var servers = json["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = ["command": command, "args": ["mcp"]]
        json["mcpServers"] = servers
        try writeConfig(json, to: config)
    }

    public static func removeFromDesktop(config: URL = desktopConfigURL) throws {
        guard var json = try readConfig(config), var servers = json["mcpServers"] as? [String: Any], servers[serverName] != nil
        else { return }
        servers[serverName] = nil
        json["mcpServers"] = servers
        try writeConfig(json, to: config)
    }

    /// nil when there is no file yet; throws when the file isn't a JSON object (never overwrite what we can't read).
    static func readConfig(_ url: URL) throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConnectionError("Claude's settings file isn't in a format BettrOats understands, so it was left alone.")
        }
        return json
    }

    static func writeConfig(_ json: [String: Any], to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = url.appendingPathExtension("before-openoats")
        if fm.fileExists(atPath: url.path), !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: url, to: backup) }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    // MARK: Claude Code

    /// The `claude` command line, where its installers put it (an app doesn't get the shell's PATH).
    public static func claudeCodeCLI(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let candidates = [
            home.appendingPathComponent(".local/bin/claude"), home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"), URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Claude Code's user-scope servers live in `~/.claude.json` → `mcpServers`.
    public static func isInClaudeCode(command: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        claudeCodeCommand(home: home) == command
    }

    public static func claudeCodeCommand(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = (json["mcpServers"] as? [String: Any])?[serverName] as? [String: Any] else { return nil }
        return entry["command"] as? String
    }

    public static func claudeCodeAddArguments(command: String) -> [String] {
        ["mcp", "add", "--scope", "user", serverName, "--", command, "mcp"]
    }

    public static let claudeCodeRemoveArguments = ["mcp", "remove", "--scope", "user", serverName]

    public struct ConnectionError: LocalizedError {
        public let errorDescription: String?
        public init(_ message: String) { errorDescription = message }
    }
}
