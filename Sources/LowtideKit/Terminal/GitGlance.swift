import Foundation

/// The branch a folder is on and whether it has changes, for the line under
/// a terminal. One quick `git status`, nothing kept running.
public struct GitGlance: Equatable, Sendable {
    /// The branch, or the short commit when none is checked out.
    public var branch: String
    public var changed: Int
    public var ahead: Int
    public var behind: Int

    public init(branch: String, changed: Int = 0, ahead: Int = 0, behind: Int = 0) {
        self.branch = branch
        self.changed = changed
        self.ahead = ahead
        self.behind = behind
    }

    /// Whether `folder` or one above it is a repository, without starting git.
    static func isRepository(_ folder: String) -> Bool {
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: url.appending(path: ".git").path) { return true }
            let up = url.deletingLastPathComponent()
            if up.path == url.path { return false }
            url = up
        }
    }

    public static func load(_ folder: String) async -> GitGlance? {
        guard isRepository(folder) else { return nil }
        // A repository's own config must not get to run a command.
        let args = ["-C", folder, "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "--branch", "--untracked-files=normal"]
        guard let out = try? await Shell.run("git", args, timeout: .seconds(4), environment: ["GIT_OPTIONAL_LOCKS": "0"]),
              out.ok else { return nil }
        return parse(out.stdout)
    }

    static func parse(_ status: String) -> GitGlance? {
        var head: String?, commit = "", glance = GitGlance(branch: "")
        for line in status.split(separator: "\n") {
            if line.hasPrefix("# branch.head ") { head = String(line.dropFirst(14)) }
            else if line.hasPrefix("# branch.oid ") { commit = String(line.dropFirst(13).prefix(7)) }
            else if line.hasPrefix("# branch.ab ") {
                for part in line.dropFirst(12).split(separator: " ") {
                    if part.hasPrefix("+") { glance.ahead = Int(part.dropFirst()) ?? 0 }
                    if part.hasPrefix("-") { glance.behind = Int(part.dropFirst()) ?? 0 }
                }
            } else if !line.hasPrefix("#") { glance.changed += 1 }
        }
        guard let head else { return nil }
        glance.branch = head == "(detached)" ? commit : head
        return glance
    }
}
