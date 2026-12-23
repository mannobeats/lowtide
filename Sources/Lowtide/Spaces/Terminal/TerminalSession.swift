import AppKit
import Darwin
import LowtideKit
import SwiftTerm
import SwiftUI

/// The terminal's NSView: SwiftTerm's view plus the few hooks a session needs.
final class LowtideTerminalView: TerminalView {
    weak var session: TerminalSession?

    override func mouseDown(with event: NSEvent) {
        session?.clicked()
        super.mouseDown(with: event)
        session?.caretMoved()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        session?.selectionSettled()
    }

    override func rightMouseDown(with event: NSEvent) {
        session?.clicked()
        guard currentMouseMode == .off || event.modifierFlags.contains(.option) else {
            super.rightMouseDown(with: event)
            return
        }
        NSMenu.popUpContextMenu(contextMenu(at: convert(event.locationInWindow, from: nil)), with: event, for: self)
    }

    private func contextMenu(at point: CGPoint) -> NSMenu {
        let menu = NSMenu()
        if let link = session?.link(at: point) {
            let item = menu.addItem(withTitle: "Open Link", action: #selector(openLink(_:)), keyEquivalent: "")
            item.representedObject = link
            menu.addItem(.separator())
        }
        let copy = menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        copy.isEnabled = selectionActive
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        if let session, let block = session.block(at: point) {
            menu.addItem(.separator())
            session.addItems(for: block, to: menu)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Split Right", action: #selector(splitRight), keyEquivalent: "")
        menu.addItem(withTitle: "Split Down", action: #selector(splitDown), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Find…", action: #selector(showFind), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Clear Scrollback", action: #selector(clearHistory), keyEquivalent: "")
        return menu
    }

    /// SwiftTerm turns off every item it doesn't know; these are ours.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(openLink(_:)), #selector(splitRight), #selector(splitDown), #selector(showFind), #selector(clearHistory): true
        default: super.validateUserInterfaceItem(item)
        }
    }

    @objc private func clearHistory() {
        clearScrollback()
        session?.scrollbackCleared()
    }
    @objc private func splitRight() { session.map { $0.store?.split($0.id, axis: .row) } }
    @objc private func splitDown() { session.map { $0.store?.split($0.id, axis: .column) } }
    @objc private func openLink(_ item: NSMenuItem) {
        if let link = item.representedObject as? String { session?.open(link: link) }
    }

    /// Lowtide blinks the caret itself, and only for a while (`CaretBlink`):
    /// an animation without end keeps the display awake over an idle prompt.
    override nonisolated func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
        super.cursorStyleChanged(source: source, newStyle: newStyle.steady)
        Task { @MainActor [weak self] in self?.session?.caretStyled(newStyle) }
    }

    // Files dropped on the terminal type their paths, as in Terminal.
    func acceptFileDrops() { registerForDraggedTypes([.fileURL]) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        session?.type(urls.map { SSHCommand.shellQuote($0.path) }.joined(separator: " ") + " ", run: false)
        window?.makeFirstResponder(self)
        return true
    }
    @objc private func showFind() { session?.store?.openFind() }
}

nonisolated extension CursorStyle {
    /// The same shape without SwiftTerm's own blinking.
    var steady: CursorStyle {
        switch self {
        case .blinkBlock, .steadyBlock: .steadyBlock
        case .blinkBar, .steadyBar: .steadyBar
        case .blinkUnderline, .steadyUnderline: .steadyUnderline
        }
    }
}

/// One shell or ssh connection: its view, its process, and what the pane
/// knows about it (the line being typed, the folder, the suggestions).
/// Lives in the session store, so it survives navigating away.
@Observable
final class TerminalSession: NSObject, TerminalViewDelegate {
    let id: String
    let view: LowtideTerminalView
    @ObservationIgnored weak var store: SessionStore?
    @ObservationIgnored private var process: LocalProcess
    @ObservationIgnored private var bridge: ProcessBridge
    @ObservationIgnored private(set) lazy var decor = TerminalDecor(session: self)
    @ObservationIgnored private var askpassToken: String?

    var tab: TerminalTab
    private(set) var exited = false
    private(set) var cwd: String
    /// The title the running program gave itself (OSC 0/2). What a prompt
    /// theme sets between commands is only the folder again.
    private(set) var programTitle: String?

    // Commands
    /// The commands the shell marked, with their places in the scrollback.
    @ObservationIgnored private(set) var tracker = CommandTracker()
    /// What runs now, once it has run long enough to be worth a word.
    private(set) var running: Running?
    /// The last command that ended.
    private(set) var last: CommandBlock?
    private(set) var git: GitGlance?
    /// What happened here while another tab was in front.
    private(set) var news: News?
    /// The process's exit code, once it ended.
    private(set) var exitCode: Int32?
    @ObservationIgnored private var runningTask: Task<Void, Never>?
    @ObservationIgnored private var gitTask: Task<Void, Never>?
    @ObservationIgnored private var anchorTask: Task<Void, Never>?

    struct Running: Equatable {
        var command: String?
        var started: Date
        /// The program's name, for the tab's icon.
        var program: String?
    }

    /// In rising order of what deserves a look.
    enum News: Int, Comparable {
        case output, done, bell, failed
        static func < (a: News, b: News) -> Bool { a.rawValue < b.rawValue }
    }

    // Scrolling
    /// The view is up in the scrollback.
    private(set) var scrolledUp = false
    /// Something was printed below since.
    private(set) var newBelow = false
    /// The command whose output fills the top of the view while scrolled up.
    private(set) var overhead: CommandBlock?
    /// A full-screen program is drawing.
    private(set) var fullScreen = false
    @ObservationIgnored private(set) var viewport = Viewport()

    struct Viewport { var top = 0; var rows = 0; var columns = 0; var alternate = false }

    /// One cell. The caret has its size, unless it stands on a wide
    /// character and is two of them.
    var cell: CGSize {
        let caret = view.caretFrame.size
        guard caret.width > 0, viewport.columns > 0 else { return caret }
        let single = view.getOptimalFrameSize().width / CGFloat(viewport.columns)
        return CGSize(width: caret.width > single * 1.5 ? caret.width / 2 : caret.width, height: caret.height)
    }

    /// Where the caret stands, from the top left of the view. Read from the
    /// buffer: the drawn caret is a frame behind what was typed.
    var caretRect: CGRect {
        let cell = cell
        guard cell.height > 0, let now = view.terminalContentSnapshot(region: .rows(0..<0)) else {
            return CGRect(x: 8, y: 8, width: 8, height: 16)
        }
        return CGRect(x: CGFloat(now.cursorColumn) * cell.width, y: CGFloat(now.cursorRow - now.liveTopRow) * cell.height,
                      width: cell.width, height: cell.height)
    }

    @ObservationIgnored var caretBlinks = true { didSet { caretMoved() } }
    @ObservationIgnored private var caretRest: Task<Void, Never>?
    @ObservationIgnored private var caretMovedAt: CFTimeInterval = 0

    // Autocomplete
    private(set) var suggestions: [TerminalSuggestion] = []
    var selectedSuggestion = 0
    private(set) var ghost: (text: String, frame: CGRect)?
    @ObservationIgnored private var line = InputLine()
    @ObservationIgnored private var completion: CompletionContext?
    @ObservationIgnored private var history: [CommandHistoryRow] = []
    @ObservationIgnored private var shellHistory: [String] = []
    @ObservationIgnored private var lastCommand: String?
    @ObservationIgnored private var pendingCommand: (command: String, cwd: String)?
    /// The line just sent to a shell that marks its commands, remembered
    /// once the shell says it runs it.
    @ObservationIgnored private var typed: (command: String, accepted: Bool)?
    @ObservationIgnored private var completionStale = false
    @ObservationIgnored private var directoryCache: [String: [CompletionEntry]?] = [:]
    @ObservationIgnored private var contextTask: Task<Void, Never>?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var lastSize = (cols: 0, rows: 0)
    @ObservationIgnored private var startedAt = Date()

    // Credentials
    private(set) var secretPrompt: PromptWatcher.Prompt?
    var credentialPickerOpen = false

    var contextKey: String { tab.kind == .local ? "local" : "ssh:\(tab.hostID ?? tab.title)" }
    var isLocal: Bool { tab.kind == .local }
    var pid: pid_t { process.shellPid }

    init(tab: TerminalTab, store: SessionStore) {
        id = tab.id
        self.tab = tab
        self.store = store
        cwd = tab.command?.cwd ?? Paths.home.path
        let settings = TerminalSettings.shared
        var options = TerminalOptions()
        options.scrollback = settings.scrollback
        options.cursorStyle = settings.cursorStyle
        options.termName = "xterm-256color"
        view = LowtideTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: settings.font, options: options)
        bridge = ProcessBridge(feed: view.feedSender, view: view)
        // Setting the line height below already asks for the size.
        process = LocalProcess(delegate: bridge, dispatchQueue: DispatchQueue(label: "terminal.\(tab.id)"))
        super.init()
        view.session = self
        view.terminalDelegate = self
        view.optionAsMetaKey = settings.optionAsMeta
        view.resolvesLinksAgainstShellDirectory = tab.kind == .local
        view.linkHighlightMode = .hoverWithModifier
        view.scrollerStyle = .overlay
        view.lineSpacing = settings.lineSpacing
        view.notifyUpdateChanges = true
        caretBlinks = settings.cursorBlink
        view.acceptFileDrops()
        bridge.session = self
        applyColors(TerminalColors.current)
    }

    // MARK: Lifecycle

    /// Starts the process once the view has its real size.
    func start(again: Bool = false) {
        guard process.shellPid == 0, !exited else { return }
        let command = tab.command ?? SessionStore.defaultShell()
        var env = Self.environment()
        if tab.kind == .ssh, let host = store?.remote.host(tab.hostID) {
            let secrets = store?.remote.resolution.secrets(for: host) ?? []
            if !secrets.isEmpty, let ticket = try? AskpassServer.shared.register(secrets: secrets, interactive: true, label: host.name) {
                env.merge(ticket.environment) { _, new in new }
                askpassToken = ticket.token
            }
        }
        let isShell = tab.command == nil || (command.program.hasSuffix("sh") && command.args == ["-l"])
        let execName = isShell ? "-" + (command.program as NSString).lastPathComponent : nil
        let args = isShell ? [] : command.args
        if isShell, TerminalSettings.shared.marks { env.merge(ShellIntegration.environment(shell: command.program, current: env)) { _, new in new } }
        // Started again, a shell opens where the last one stood.
        let directory = [again ? cwd : nil, command.cwd].compactMap(\.self).first { FileManager.default.fileExists(atPath: $0) } ?? Paths.home.path
        cwd = directory
        process.startProcess(executable: command.program, args: args,
                             environment: env.map { "\($0.key)=\($0.value)" }, execName: execName,
                             currentDirectory: directory)
        let pid = process.shellPid
        if pid > 0 {
            if let askpassToken { AskpassServer.shared.attach(askpassToken, pid: pid) }
            TerminalSessions.shared.register(id, kind: tab.kind.rawValue, shell: pid, fd: process.childfd)
        }
        if let input = tab.initialInput {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.type(input, run: true)
            }
        }
        Task { await loadHistory() }
        if isLocal { refreshContext(cwd) }
    }

    /// Whether starting it again is what a person would expect: a shell or a
    /// connection, never a one-off job.
    var canRestart: Bool { exited && !tab.oneShot }

    /// The same shell or connection again, under what it printed before.
    func restart() {
        guard canRestart else { return }
        exited = false
        exitCode = nil
        startedAt = Date()
        line.reset()
        process = LocalProcess(delegate: bridge, dispatchQueue: DispatchQueue(label: "terminal.\(tab.id)"))
        view.feed(text: "\u{1b}[0m\r\n")
        store?.sessionRestarted(id)
        start(again: isLocal)
        focus()
    }

    /// The environment of every session: the person's own, a full PATH,
    /// UTF-8 and true colour, without what leaked into this app from
    /// whatever launched it.
    static func environment() -> [String: String] {
        var env = Shell.environment(quiet: false)
        let leakedPrefixes = ["npm_config_", "npm_package_", "npm_lifecycle_", "npm_node_", "NPM_CONFIG_", "PNPM_", "pnpm_",
                              "YARN_", "BERRY_", "COREPACK_", "VSCODE_", "ITERM_", "DYLD_", "LD_", "SSH_ASKPASS", "LOWTIDE_",
                              "__CF", "XPC_"]
        let leaked: Set<String> = ["INIT_CWD", "_", "TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "LC_TERMINAL", "LC_TERMINAL_VERSION",
                                   "SHLVL", "OLDPWD", "PWD", "COLORFGBG", "ELECTRON_RUN_AS_NODE", "NO_COLOR"]
        for key in env.keys where leaked.contains(key) || leakedPrefixes.contains(where: key.hasPrefix) { env[key] = nil }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Lowtide"
        env["THELOWTIDE_TERMINAL"] = "1"
        if env["LANG"] == nil || env["LANG"]?.contains("UTF-8") == false {
            let id = Locale.current.identifier.replacingOccurrences(of: "-", with: "_")
            env["LANG"] = (id.contains("_") ? id : "en_US") + ".UTF-8"
        }
        return env
    }

    /// Ends the process: a hangup first (shells ignore SIGTERM), then a kill.
    func close() {
        for task in [contextTask, resizeTask, runningTask, gitTask, anchorTask] { task?.cancel() }
        caretRest?.cancel()
        if let askpassToken { AskpassServer.shared.unregister(askpassToken) }
        askpassToken = nil
        TerminalSessions.shared.unregister(id)
        let pid = process.shellPid
        guard pid > 0, !exited else { return }
        kill(pid, SIGHUP)
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    /// `source` is the process that ended: one replaced by a restart no longer counts.
    func exited(_ code: Int32?, from ended: ObjectIdentifier) {
        guard !exited, ended == ObjectIdentifier(process) else { return }
        exited = true
        exitCode = code
        if let askpassToken { AskpassServer.shared.unregister(askpassToken) }
        askpassToken = nil
        TerminalSessions.shared.unregister(id)
        hideSuggestions()
        secretPrompt = nil
        credentialPickerOpen = false
        runningTask?.cancel()
        running = nil
        programTitle = nil
        if tracker.running != nil, let now = view.terminalContentSnapshot(region: .rows(0..<0)) {
            tracker.shellEnded(code, row: now.cursorRow)
            last = tracker.latest
            decor.refresh()
        }
        if !inFront { report(code == 0 ? .done : .failed) }
        store?.sessionExited(id)
    }

    // MARK: Appearance

    func applyColors(_ colors: TerminalColors) {
        view.nativeBackgroundColor = colors.background
        view.nativeForegroundColor = colors.foreground
        view.caretColor = colors.cursor
        view.caretTextColor = colors.cursorText
        view.selectedTextBackgroundColor = colors.selection
        view.selectedTextForegroundColor = colors.selectionText
        view.installColors(colors.ansi)
        view.layer?.backgroundColor = colors.background.cgColor
        decor.refresh()
    }

    @ObservationIgnored private var scrollback = TerminalSettings.shared.scrollback

    func applySettings(_ settings: TerminalSettings) {
        if view.font != settings.font { view.font = settings.font }
        if view.lineSpacing != settings.lineSpacing { view.lineSpacing = settings.lineSpacing }
        if scrollback != settings.scrollback {
            scrollback = settings.scrollback
            view.changeScrollback(settings.scrollback)
        }
        view.setCursorStyle(settings.cursorStyle)
        caretBlinks = settings.cursorBlink
        view.optionAsMetaKey = settings.optionAsMeta
        if !settings.autocomplete { hideSuggestions() }
    }

    // MARK: Input

    /// Types text into the session as if it was typed, optionally with Return.
    func type(_ text: String, run: Bool) {
        guard !exited else { return }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        send(normalized)
        // Return on its own, as a key: the line is recorded and the next one tracked.
        if run { send("\r") }
    }

    private func send(_ text: String) {
        let bytes = Array(text.utf8)
        process.send(data: bytes[...])
        track(text)
    }

    /// Autocomplete and history bookkeeping, after the shell has the keys.
    private func track(_ data: String) {
        if secretPrompt != nil {
            if bridge.inputEndsPrompt(data) {
                secretPrompt = nil
                credentialPickerOpen = false
            }
            return
        }
        let alternate = view.terminalContentSnapshot(region: .rows(0..<0))?.inputState.isAlternateBuffer == true
        switch line.feed(data, alternateScreen: alternate) {
        case .refresh:
            refreshSuggestions()
        case .hide:
            hideSuggestions()
        case .ignored:
            break
        case .submitted(let command, let accepted):
            hideSuggestions()
            if tracker.active {
                // The shell will say what it runs; this may be an answer to a program.
                typed = tracker.running == nil ? command.map { ($0, accepted) } : nil
            } else if !TerminalSessions.shared.isBusy(id) {
                if let command { remember(command, accepted: accepted) }
                guessRunning(command)
            }
            if isLocal {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(180))
                    self?.followShellFolder()
                }
            }
        }
    }

    private func remember(_ command: String, accepted: Bool) {
        let key = contextKey, folder = cwd
        history = CommandHistory.remember(history, command: command, contextKey: key, cwd: folder, accepted: accepted)
        shellHistory = [command] + shellHistory.filter { $0 != command }.prefix(999)
        pendingCommand = (command, folder)
        lastCommand = command
        Task { await CommandHistory.record(command, contextKey: key, cwd: folder, accepted: accepted) }
    }

    // MARK: Commands

    /// Marks found in the output, in order.
    func shellReported(_ reports: [ShellReport]) {
        for report in reports {
            if case .notice(let title, let body) = report.mark {
                noticed(title: title, body: body)
                continue
            }
            switch tracker.apply(report.mark, at: report.place, anchor: report.anchor, date: report.date) {
            case .started(let block): commandStarted(block)
            case .finished(let block): commandFinished(block)
            case nil: break
            }
        }
        if tracker.running == nil, line.unknown { line.reset() }
        decor.refresh()
    }

    private func commandStarted(_ block: CommandBlock) {
        let typed = typed
        self.typed = nil
        if block.command == nil, let typed { tracker.name(block.id, typed.command) }
        let command = block.command ?? typed?.command
        // Recalled, completed or typed: the shell knows the line it runs.
        if let command, !command.hasPrefix(" ") {
            let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty, !CommandHistory.isSensitive(line) {
                remember(line, accepted: typed.map { $0.accepted && $0.command == line } ?? false)
            }
        }
        programTitle = nil
        startRunning(command, at: block.started)
    }

    /// Shown once it has run for a moment: `ls` shouldn't flash by.
    private func startRunning(_ command: String?, at started: Date) {
        runningTask?.cancel()
        runningTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            self.running = Running(command: command, started: started, program: command.flatMap(CommandName.program))
        }
    }

    private func commandFinished(_ block: CommandBlock) {
        runningTask?.cancel()
        if running != nil { running = nil }
        programTitle = nil
        last = block
        completionStale = true
        if let pending = pendingCommand {
            pendingCommand = nil
            let key = contextKey
            if let code = block.exitCode {
                Task { await CommandHistory.recordOutcome(pending.command, contextKey: key, cwd: pending.cwd, succeeded: code == 0) }
            }
        }
        followShellFolder()
        refreshGit()
        announce(block)
    }

    /// Shells that don't mark their commands: whether one holds the terminal
    /// is all that can be known, so look once a second while it does.
    private func guessRunning(_ command: String?) {
        guard isLocal else { return }
        runningTask?.cancel()
        let started = Date()
        runningTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            while let self, !Task.isCancelled, !self.tracker.active, TerminalSessions.shared.isBusy(self.id) {
                if self.running == nil {
                    self.running = Running(command: command, started: started, program: command.flatMap(CommandName.program))
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            let was = self.running
            self.running = nil
            self.programTitle = nil
            self.completionStale = true
            self.followShellFolder()
            self.refreshGit()
            if let was {
                self.announce(CommandBlock(command: was.command, started: was.started, ended: Date()))
            }
        }
    }

    /// Another tab, page or app was in front: a dot on the tab, and for
    /// something that took a while a notification.
    private func announce(_ block: CommandBlock) {
        guard !inFront else { return }
        report(block.failed ? .failed : .done)
        let seconds = block.duration()
        guard TerminalSettings.shared.notifies, seconds >= 10 else { return }
        let command = AppModel.shared.privacy ? nil : block.command.map { String($0.prefix(120)) }
        Notify.post(block.failed ? "Failed after \(TerminalTime.short(seconds))" : "Done in \(TerminalTime.short(seconds))",
                    [command ?? (AppModel.shared.privacy ? "A command" : displayTitle)])
    }

    private func noticed(title: String?, body: String) {
        guard !inFront else { return }
        report(.bell)
        guard TerminalSettings.shared.notifies else { return }
        let limited = String(body.prefix(240))
        Notify.post(String((title ?? tab.title).prefix(80)).masked, [AppModel.shared.privacy ? "Wants your attention" : limited])
    }

    private func report(_ item: News) { if news.map({ $0 < item }) ?? true { news = item } }

    /// On screen, in the window someone looks at.
    var inFront: Bool {
        guard let store, store.page == .sessions, NSApp.isActive, let window = view.window, window.occlusionState.contains(.visible),
              let active = store.workspace.activeID else { return false }
        return store.workspace.root(of: id) == active
    }

    func seen() { if news != nil { news = nil } }

    /// The block under a point of the view: the command standing or printing there.
    func block(at point: CGPoint) -> CommandBlock? {
        let height = cell.height
        guard height > 0, !viewport.alternate else { return nil }
        let row = viewport.top + Int((view.bounds.height - point.y) / height)
        return tracker.blocks.last { block in
            guard let rows = block.rows else { return false }
            return rows.prompt <= row && row < (rows.end ?? .max)
        }
    }

    func addItems(for block: CommandBlock, to menu: NSMenu) {
        func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
            let item = MenuClosure.item(title, action)
            menu.addItem(item)
        }
        if let command = block.command { add("Copy Command") { Files.copy(command) } }
        if output(of: block) != nil { add("Copy Output") { [weak self] in self?.copyOutput(of: block) } }
        if let command = block.command, tracker.running == nil, !exited {
            add("Run Again") { [weak self] in
                self?.scrollToBottom()
                self?.type(command, run: true)
            }
        }
    }

    private func output(of block: CommandBlock) -> Range<Int>? {
        guard let rows = tracker.blocks.first(where: { $0.id == block.id })?.rows else { return nil }
        let end = rows.end ?? view.terminalContentSnapshot(region: .rows(0..<0))?.cursorRow ?? rows.output
        return end > rows.output ? rows.output..<end : nil
    }

    func copyOutput(of block: CommandBlock) {
        guard let range = output(of: block), let rows = view.terminalContentSnapshot(region: .rows(range), buffer: .normal)?.rows else { return }
        Files.copy(TerminalText.output(rows))
        Toasts.shared.show("Output copied", detail: LowtideKitFormat.count(rows.count, "line"))
    }

    /// The last command that printed something.
    var lastWithOutput: CommandBlock? { tracker.blocks.last { !$0.running && output(of: $0) != nil } }

    // MARK: Scrolling

    /// After every frame and scroll: where the view stands, and what is
    /// drawn over it.
    private func followView() {
        guard let now = view.terminalContentSnapshot(region: .rows(0..<0)) else { return }
        let oldest = now.capturedRange.lowerBound, hidden = now.liveTopRow - oldest
        let alternate = now.inputState.isAlternateBuffer
        let position = alternate || hidden <= 0 ? 1 : view.scrollPosition
        viewport = Viewport(top: position >= 1 ? now.liveTopRow : oldest + Int((position * Double(hidden)).rounded()),
                            rows: now.dimensions.rows, columns: now.dimensions.cols, alternate: alternate)
        if fullScreen != alternate { fullScreen = alternate }
        let up = viewport.top < now.liveTopRow
        if scrolledUp != up { scrolledUp = up }
        if !up, newBelow { newBelow = false }
        let top = viewport.top
        let over = up ? tracker.blocks.last { block in block.rows.map { $0.prompt < top && top < ($0.end ?? .max) - 1 } ?? false } : nil
        if overhead != over { overhead = over }
        decor.refresh()
    }

    func scrollToBottom() { view.scroll(toPosition: 1) }

    func scroll(to block: CommandBlock) {
        guard let rows = block.rows, let now = view.terminalContentSnapshot(region: .rows(0..<0)) else { return }
        view.scrollTo(row: rows.prompt - now.capturedRange.lowerBound)
    }

    /// ⌘↑ and ⌘↓: from prompt to prompt.
    func jump(_ step: Int) {
        guard !fullScreen else { return }
        if let row = step < 0 ? view.previousSemanticPromptRow() : view.nextSemanticPromptRow() {
            view.scrollTo(row: row)
        } else {
            view.scroll(toPosition: step < 0 ? 0 : 1)
        }
    }

    func scrollbackCleared() {
        tracker.apply(.erased(history: true), at: .init(row: 0))
        followView()
    }

    // MARK: Caret

    /// The caret stays lit while things move and blinks once they rest, a
    /// dozen times: then it stays on and an idle prompt costs nothing.
    func caretMoved() {
        caretMovedAt = CACurrentMediaTime()
        guard caretRest == nil else { return }
        caretLayer?.removeAnimation(forKey: "blink")
        guard caretBlinks, view.window != nil else { return }
        caretRest = Task { [weak self] in
            while let self, CACurrentMediaTime() - self.caretMovedAt < 0.55 {
                try? await Task.sleep(for: .seconds(0.6))
            }
            self?.caretRested()
        }
    }

    private func caretRested() {
        caretRest = nil
        guard caretBlinks, let window = view.window, window.firstResponder === view, window.isKeyWindow else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0, 1]
        blink.keyTimes = [0, 0.42, 0.5, 0.92, 1]
        blink.duration = 1.1
        blink.repeatCount = 12
        caretLayer?.add(blink, forKey: "blink")
    }

    /// A program asked for another caret, or gave the usual one back.
    func caretStyled(_ style: CursorStyle) {
        let settings = TerminalSettings.shared
        caretBlinks = style != style.steady || (style == settings.cursorStyle && settings.cursorBlink)
    }

    /// SwiftTerm's caret is a view of its own over the text.
    private var caretLayer: CALayer? {
        view.subviews.first { $0.frame.size == view.caretFrame.size && $0.frame.origin == view.caretFrame.origin }?.layer
    }

    // MARK: Links

    func link(at point: CGPoint) -> String? {
        let cell = cell
        guard cell.width > 0, cell.height > 0 else { return nil }
        let row = viewport.top + Int((view.bounds.height - point.y) / cell.height), column = Int(point.x / cell.width)
        guard let cells = view.terminalContentSnapshot(region: .rows(row..<(row + 1)))?.rows.first?.cells else { return nil }
        guard let link = LinkFinder.link(in: cells.map { $0.width == 0 ? "" : $0.isBlank ? " " : $0.text }, at: column) else { return nil }
        if link.contains("://") || link.hasPrefix("mailto:") { return link }
        return isLocal && FileManager.default.fileExists(atPath: file(link).path) ? link : nil
    }

    func open(link: String) {
        if link.contains("://") || link.hasPrefix("mailto:") {
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        } else {
            NSWorkspace.shared.open(file(link))
        }
    }

    private func file(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
    }

    // MARK: Folder context

    private func loadHistory() async {
        async let rows = CommandHistory.load()
        async let shell = Task.detached { CommandHistory.shellHistory() }.value
        history = await rows
        shellHistory = await shell
    }

    /// The shell's own working folder, read from the process (no lsof).
    static func workingDirectory(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    func currentDirectory() -> String { Self.workingDirectory(of: pid) ?? cwd }

    private func followShellFolder() {
        guard isLocal, let folder = Self.workingDirectory(of: pid) else { return }
        if folder != cwd || completion == nil { refreshContext(folder) }
    }

    private func refreshGit() {
        guard isLocal else { return }
        let folder = cwd
        gitTask?.cancel()
        gitTask = Task { [weak self] in
            // A script that runs ten commands asks once.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let glance = await GitGlance.load(folder)
            guard let self, !Task.isCancelled, self.cwd == folder, self.git != glance else { return }
            self.git = glance
        }
    }

    private func refreshContext(_ folder: String) {
        if cwd != folder { git = nil }
        cwd = folder
        completionStale = false
        refreshGit()
        directoryCache = [:]
        contextTask?.cancel()
        contextTask = Task { [weak self] in
            let context = await CompletionContext.load(cwd: folder)
            guard !Task.isCancelled, let self else { return }
            self.completion = context
            self.cwd = context.cwd
            if !self.line.text.isEmpty { self.refreshSuggestions() }
        }
    }

    // MARK: Suggestions

    private func suggestionContext() -> SuggestionContext {
        var context = SuggestionContext(completion: isLocal ? completion : nil, contextKey: contextKey, cwd: cwd)
        context.history = history
        context.shellHistory = shellHistory
        context.lastCommand = lastCommand
        context.hosts = store?.remote.snapshot.hosts.map(\.hostname) ?? []
        context.snippets = store?.remote.snapshot.snippets.map { (name: $0.name, content: $0.content) } ?? []
        context.listDirectory = { [weak self] dir in self?.listDirectory(dir) }
        return context
    }

    private func listDirectory(_ dir: String) -> [CompletionEntry]? {
        if let cached = directoryCache[dir] { return cached }
        if directoryCache.count > 200 { directoryCache = [:] }
        directoryCache[dir] = .some(nil)
        let folder = cwd
        Task { [weak self] in
            let entries = await Task.detached { CompletionContext.listDirectory(cwd: folder, dir) }.value
            guard let self else { return }
            self.directoryCache[dir] = .some(entries)
            self.refreshSuggestions()
        }
        return nil
    }

    private func refreshSuggestions() {
        guard TerminalSettings.shared.autocomplete, !line.unknown, !exited else {
            hideSuggestions()
            return
        }
        // Commands change branches and files: read them again for the next line.
        if completionStale, isLocal, !line.text.isEmpty { refreshContext(cwd) }
        let next = TerminalIntelligence.suggestions(for: line.text, context: suggestionContext())
        if next.isEmpty && suggestions.isEmpty { return }
        suggestions = next
        selectedSuggestion = 0
        updateGhost()
    }

    func hideSuggestions() {
        if !suggestions.isEmpty { suggestions = [] }
        selectedSuggestion = 0
        if ghost != nil { ghost = nil }
    }

    func moveSelection(_ step: Int) {
        guard !suggestions.isEmpty else { return }
        selectedSuggestion = (selectedSuggestion + step + suggestions.count) % suggestions.count
        updateGhost()
    }

    /// Fish-style ghost text: the rest of the selected suggestion after the
    /// cursor. Skipped when the shell already draws its own
    /// (zsh-autosuggestions) or the cursor is mid-line.
    func updateGhost() {
        guard suggestions.indices.contains(selectedSuggestion) else {
            ghost = nil
            return
        }
        let insert = suggestions[selectedSuggestion].insertText
        let typed = line.text
        guard line.atEnd, insert.hasPrefix(typed), insert.count > typed.count,
              let cursor = view.terminalContentSnapshot(region: .rows(0..<0)),
              let snapshot = view.terminalContentSnapshot(region: .rows(cursor.cursorRow..<(cursor.cursorRow + 1))) else {
            ghost = nil
            return
        }
        let after = snapshot.rows.first.map { String($0.text.dropFirst(cursor.cursorColumn)) } ?? ""
        guard after.trimmingCharacters(in: .whitespaces).isEmpty else {
            ghost = nil
            return
        }
        ghost = (String(insert.dropFirst(typed.count)), caretRect)
    }

    func accept(_ suggestion: TerminalSuggestion) {
        guard !exited else { return }
        let data = line.accept(suggestion.insertText)
        hideSuggestions()
        process.send(data: Array(data.utf8)[...])
        focus()
        // A completed word leads straight into the next: `git ` → its
        // subcommands, `src/` → the folder's contents.
        if suggestion.insertText.hasSuffix(" ") || suggestion.insertText.hasSuffix("/") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                self?.refreshSuggestions()
            }
        }
    }

    /// True when the selected suggestion extends what was typed (Tab accepts
    /// only then, so the shell's own Tab completion keeps working).
    var selectedExtendsLine: Bool {
        suggestions.indices.contains(selectedSuggestion) && line.atEnd
            && suggestions[selectedSuggestion].insertText.hasPrefix(line.text)
    }

    var lineAtEnd: Bool { line.atEnd }

    // MARK: Output

    func outputArrived() {
        if ghost != nil { updateGhost() }
        if scrolledUp, !newBelow { newBelow = true }
        if !inFront { report(.output) }
    }

    func promptChanged(_ prompt: PromptWatcher.Prompt?) {
        guard !exited else { return }
        secretPrompt = prompt
        if prompt == nil {
            credentialPickerOpen = false
        } else if preferredCredential(for: prompt) != nil {
            // Only an obviously matching credential is offered at once; the
            // full list stays behind ⌥⌘F so remote output can't fish for it.
            credentialPickerOpen = true
        }
    }

    /// The tab's own credential, when it answers this kind of prompt.
    func preferredCredential(for prompt: PromptWatcher.Prompt?) -> String? {
        guard let prompt, let identity = store?.remote.identity(tab.identityID ?? store?.remote.host(tab.hostID)?.identityID) else {
            return nil
        }
        switch (prompt, identity.kind) {
        case (.passphrase, .sshKey) where identity.hasPassphrase: return Identity.passphraseAccount(identity.id)
        case (.password, .password): return Identity.passwordAccount(identity.id)
        default: return nil
        }
    }

    /// Types a saved credential: Keychain → PTY, inside the app.
    func sendSecret(_ account: String) -> Bool {
        guard secretPrompt != nil, account.hasPrefix("identity:"), let secret = Keychain.get(account) else { return false }
        process.send(data: Array((secret + "\r").utf8)[...])
        bridge.resetPrompt()
        secretPrompt = nil
        credentialPickerOpen = false
        focus()
        return true
    }

    // MARK: Focus

    func focus() {
        guard let window = view.window else { return }
        if window.firstResponder !== view { window.makeFirstResponder(view) }
        caretMoved()
    }

    func clicked() { store?.focusPane(id) }

    func selectionSettled() {
        guard TerminalSettings.shared.copyOnSelect, view.selectionActive, let text = view.getSelection(), !text.isEmpty else { return }
        Files.copy(text)
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 1, newRows > 1 else { return }
        bridge.setSize(cols: newCols, rows: newRows)
        if process.shellPid == 0 {
            lastSize = (newCols, newRows)
            return
        }
        if newCols != lastSize.cols { findBlocksAgain() }
        // While the shell starts, a size change goes through at once (zsh's
        // first prompt pads to the width it was given); after that it waits
        // for the end of a drag so prompt themes don't redraw on every step.
        let settling = Date().timeIntervalSince(startedAt) < 1.5
        resizeTask?.cancel()
        resizeTask = Task { @MainActor [weak self] in
            if !settling { try? await Task.sleep(for: .milliseconds(90)) }
            guard let self, !Task.isCancelled, (newCols, newRows) != self.lastSize else { return }
            self.lastSize = (newCols, newRows)
            var size = winsize(ws_row: UInt16(newRows), ws_col: UInt16(newCols), ws_xpixel: 0, ws_ypixel: 0)
            _ = self.process.updateWindowSize(&size)
        }
        if ghost != nil { updateGhost() }
    }

    /// The lines were wrapped anew: find each command's place again.
    private func findBlocksAgain() {
        guard !tracker.blocks.isEmpty else { return }
        anchorTask?.cancel()
        anchorTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled,
                  let content = self.view.terminalContentSnapshot(region: .history(maximumScrollbackRows: 2000), buffer: .normal) else { return }
            self.tracker.reanchor(TerminalText.lines(content.rows), columns: content.dimensions.cols, bottom: content.cursorRow)
            self.followView()
        }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        // Prompt themes title the window at every prompt; a program's own
        // title is the one set while it runs.
        guard !title.isEmpty, running != nil || tracker.running != nil || !isLocal || TerminalSessions.shared.isBusy(id) else { return }
        if programTitle != title { programTitle = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard isLocal, let directory, let path = ShellFolder.local(directory) else { return }
        if path != cwd { refreshContext(path) }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        process.send(data: data)
        track(String(decoding: data, as: UTF8.self))
        caretMoved()
    }

    func scrolled(source: TerminalView, position: Double) { followView() }

    /// After every drawn frame that changed something.
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        followView()
        caretMoved()
    }

    /// OSC 52 may copy to the clipboard; nothing in the terminal may read it back.
    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        Files.copy(text)
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    func bell(source: TerminalView) {
        guard !inFront else { return }
        report(.bell)
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    // MARK: Name

    /// What the tab is called: the name a person gave it, else what it runs,
    /// else the folder it is in.
    var displayTitle: String {
        if tab.kind == .ssh || tab.title != SessionStore.localTitle { return tab.title }
        if let running {
            if let programTitle { return programTitle }
            if let command = running.command { return CommandName.short(command) }
        }
        let folder = (cwd as NSString).lastPathComponent
        return cwd == Paths.home.path ? "~" : folder.isEmpty ? "/" : folder
    }
}

/// A menu item's closure; the item keeps it alive.
final class MenuClosure: NSObject {
    private let perform: () -> Void
    private init(_ perform: @escaping () -> Void) { self.perform = perform }
    @objc private func run() { perform() }

    static func item(_ title: String, _ perform: @escaping () -> Void) -> NSMenuItem {
        let closure = MenuClosure(perform)
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        item.target = closure
        item.representedObject = closure
        return item
    }
}
