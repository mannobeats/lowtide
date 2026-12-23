import Foundation
import Testing
@testable import LowtideKit

private func argv(_ line: String) -> [String] { line.split(separator: " ").map(String.init) }

/// Which commands an install watch may call out: the forms that change
/// something, never the ones that only read. The command lines are the
/// shapes Homebrew, npm and pnpm really run.
@Suite struct ProtectionRuleTests {
    @Test func onlyRemovingQuarantineCounts() {
        for line in [
            "xattr -d com.apple.quarantine /Applications/X.app",
            "xattr -dr com.apple.quarantine /Applications/X.app",
            "xattr -rd com.apple.quarantine /Applications/X.app",
            "xattr -r -d com.apple.quarantine /Applications/X.app",
            "/usr/bin/xattr -s -d com.apple.quarantine x",
            "xattr -c /tmp/x", "xattr -cr /tmp/x", "xattr -rc /tmp/x", "xattr -r -c /tmp/x",
            "python3 /usr/bin/xattr -d com.apple.quarantine /tmp/x",
        ] { #expect(RunRules.notable("xattr", argv(line))?.1 == "quarantine", "\(line)") }
        for line in [
            "xattr -p com.apple.quarantine /tmp/x",
            "xattr -px com.apple.quarantine /tmp/x",
            "xattr -l /tmp/x", "xattr /tmp/x", "xattr -h",
            "xattr -w com.apple.quarantine 0181;6b289d9f;;342E94BF-67DA-48D6-AC9F-84C3A193746B /tmp/x",
            "xattr -d com.apple.FinderInfo /tmp/x",
            "xattr -p com.apple.metadata:kMDItemWhereFroms /tmp/quarantine -c",
        ] { #expect(RunRules.notable("xattr", argv(line)) == nil, "\(line)") }
    }

    @Test func readingIsNotChanging() {
        for (comm, line) in [
            ("launchctl", "launchctl list"), ("launchctl", "launchctl print gui/501/com.x"),
            ("launchctl", "launchctl managername"), ("launchctl", "launchctl getenv PATH"),
            ("launchctl", "launchctl bootout gui/501/com.x"), ("launchctl", "launchctl unload x.plist"),
            ("crontab", "crontab -l"), ("crontab", "crontab -u a -l"),
            ("security", "security find-certificate -a -p"), ("security", "security find-identity -v -p codesigning"),
            ("security", "security cms -D -i x"), ("security", "security verify-cert -c x"),
            ("security", "security list-keychains"), ("security", "security default-keychain"),
            ("security", "security -h"),
        ] { #expect(RunRules.notable(comm, argv(line)) == nil, "\(line)") }
        for (comm, line, rule) in [
            ("launchctl", "launchctl load -w x.plist", "service"),
            ("launchctl", "launchctl bootstrap gui/501 x.plist", "service"),
            ("launchctl", "launchctl submit -l x -- /tmp/x", "service"),
            ("launchctl", "launchctl kickstart -k gui/501/x", "service"),
            ("crontab", "crontab /tmp/jobs", "cron"), ("crontab", "crontab -", "cron"), ("crontab", "crontab -r", "cron"),
            ("security", "security find-generic-password -w -s x", "keychain"),
            ("security", "security find-internet-password -g x", "keychain"),
            ("security", "security -q dump-keychain -d", "keychain"),
            ("security", "security add-trusted-cert -d x", "keychain"),
            ("security", "security list-keychains -s x", "keychain"),
            ("security", "security -i", "keychain"),
        ] { #expect(RunRules.notable(comm, argv(line))?.1 == rule, "\(line)") }
    }

    @Test func homebrewsOwnStepsAreNotFindings() {
        // How Homebrew fetches every bottle and cask.
        let fetch = "/usr/bin/curl --disable --cookie /dev/null --globoff --show-error --user-agent Homebrew/7.0.22 (Macintosh; arm64 Mac OS X 27.3) curl/8.14.1 --fail --output /x"
        #expect(RunRules.notable("curl", argv(fetch)) == nil)
        #expect(RunRules.notable("curl", argv("/usr/bin/curl -q --retry 0 --silent --dump-header /opt/homebrew/Library/Taps/a/homebrew-b/.git/GITHUB_HEADERS --user-agent H…")) == nil)
        // Its "is the app open?" question before a cask upgrade.
        let running = "'use strict';\n\nObjC.import('stdlib')\n\nfunction run(argv) {\n  try {\n    var app = Application(argv[0])\n    if (app.running()) {\n      $.exit(0)\n    }\n  } catch (err) { }\n\n  $.exit(1)\n}"
        #expect(RunRules.notable("osascript", ["osascript", "-l", "JavaScript", "-e", running, "com.example.app"]) == nil)
        // The same question with anything added is judged.
        #expect(RunRules.notable("osascript", ["osascript", "-l", "JavaScript", "-e", running + "\napp.doShellScript('id')", "x"])?.0 == .alert)
        #expect(RunRules.notable("curl", argv("curl -fsSL https://x.dev/install -o /tmp/x"))?.1 == "download")
        #expect(RunRules.notable("curl", argv("curl -A Homebrewish https://x.dev/install"))?.1 == "download")
    }

    @Test func theKeychainFileIsNotAFinding() {
        // securityd rewrites it whenever any app on the Mac saves a password.
        for name in ["login.keychain-db", "login.keychain-db.sb-2e732f1f-uhu8fB"] {
            #expect(RunRules.place(of: "/Users/a/Library/Keychains/\(name)", home: "/Users/a", cwd: "/w") == nil)
        }
        #expect(RunRules.place(of: "/Users/a/.npmrc", home: "/Users/a", cwd: "/w") == .sensitive)
    }

    /// Receipts saved with yesterday's rules are judged by today's.
    @Test func addsARunToTheFileWithoutWritingItAnew() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "runs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func run(_ id: UInt64) -> Run { Run(id: id, source: .terminal, command: "npm i \(id)", started: 1, ended: 9, ecosystem: .npm) }
        let engine = RunEngine(file: file, home: "/Users/a")
        for id in 1...UInt64(RunEngine.keepRuns + RunEngine.slack + 5) { await engine.finish(run(id)) }
        let newest = await engine.list()
        #expect(newest.count == RunEngine.keepRuns && newest.first?.id == 345)
        #expect(await RunEngine(file: file, home: "/Users/a").list() == newest)
        // A damaged file is replaced, never added to.
        try Data("[{broken".utf8).write(to: file)
        let fresh = RunEngine(file: file, home: "/Users/a")
        await fresh.finish(run(9))
        #expect(await RunEngine(file: file, home: "/Users/a").list().map(\.id) == [9])
    }

    @Test func judgesSavedReceiptsAgain() async throws {
        let read = "/usr/bin/xattr -p com.apple.quarantine /tmp/x", real = "launchctl load evil.plist"
        func child(_ pid: Int32, _ name: String, _ command: String, _ rule: String) -> RunChild {
            var child = RunChild(pid: pid, name: name, command: command, started: 5)
            (child.rule, child.reason, child.severity) = (rule, "x", .alert)
            return child
        }
        func saved(_ id: UInt64, _ child: RunChild) -> Run {
            Run(id: id, source: .detected, command: "brew upgrade", started: 1, ended: 9, ecosystem: .homebrew, verdict: .alert,
                findings: [RunFinding(severity: .alert, text: "old", rule: child.rule, evidence: [child.command])],
                procs: ProcSummary(count: 2, notable: [child]))
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "runs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        JSONStore.write([saved(2, child(4, "xattr", read, "quarantine")), saved(1, child(5, "launchctl", real, "service"))], to: file)
        let runs = await RunEngine(file: file, home: "/Users/a").list()
        #expect(runs.map(\.verdict) == [.info, .alert])
        #expect(runs[0].findings.isEmpty && runs[0].procs.notable.isEmpty)
        #expect(runs[1].findings.first?.rule == "service")
    }

    @Test func readsFilesFromWindows() {
        let text = "DB_HOST=localhost\r\nAPI_TOKEN=ghp_" + String(repeating: "aB3d", count: 9)
            + "\r\n\r\nOPENAI=sk-" + String(repeating: "Zk9q", count: 12) + "\r\n"
        #expect(SecretDetector.lines("a\r\nb\n\r\nc\r\n") == ["a", "b", "", "c"])
        #expect(SecretDetector.detect(text, source: .env).map(\.line) == [2, 4])
    }
}
