import AppKit
import QuartzCore
import SwiftUI
import OpCompute
import OpKnowledge
import OpWeb

/// The Quick Panel: a floating "Search or Ask" pill with a scope list below it.
/// Created once at launch and kept warm, so opening it is a show, not a build.
@MainActor
final class QuickPanelController {
    static let shared = QuickPanelController()

    enum Trigger { case hotKey, menu, benchmark }

    /// What the request is about. Chosen with a click or Cmd+1 to Cmd+4.
    /// Not stored with the task yet: search over these arrives in a later milestone.
    enum Scope: Int, CaseIterable {
        case applications, files, actions, clipboard

        var title: String {
            switch self {
            case .applications: "Applications"
            case .files: "Files"
            case .actions: "Actions"
            case .clipboard: "Clipboard"
            }
        }

        var symbol: String {
            switch self {
            case .applications: "square.grid.2x2"
            case .files: "folder"
            case .actions: "square.stack.3d.up"
            case .clipboard: "doc.on.doc"
            }
        }

        var shortcut: String { "\u{2318}\(rawValue + 1)" }
    }

    private static let width: CGFloat = 680
    private static let gap: CGFloat = 12
    private static let listPadding: CGFloat = 8
    private static let hintHeight: CGFloat = 22

    private var panel: QuickPanel?
    private var textView: SubmitTextView?
    private var rows: [ScopeRowView] = []
    private var answerView: AnswerView?
    private var sourcesView: SourcesView?
    private var lookupTask: Task<Void, Never>?
    private var hintLabel: NSTextField?
    /// The lower card. Shown only while it holds an answer (Gagan, 2026-12-12): on open, while
    /// typing and while listening the panel is just the input bar and the hint under it.
    private var listCard: NSView?
    private var spinner: NSProgressIndicator?
    private var hintUnderList: NSLayoutConstraint?
    private var hintUnderPill: NSLayoutConstraint?
    private var micButton: NSButton?
    private static let defaultHint = "Return to submit \u{00B7} Shift+Return for a new line \u{00B7} Esc to close \u{00B7} requests are saved to the Task Workspace"
    private weak var model: AppModel?
    private var openStartedAt: CFTimeInterval?
    private(set) var scope: Scope? {
        didSet { updateScope() }
    }

    var isVisible: Bool { panel?.isVisible ?? false }
    /// Still showing "Thinking…" for a task (not closed, not typed over).
    var isShowingTask: Bool { isVisible && sourcesView?.isHidden == false }
    /// A task asked from the panel is still working: losing focus (a macOS permission prompt,
    /// say) must not close the panel, or the answer would have nowhere to go.
    private(set) var waitingForTask = false
    /// Set while a macOS prompt the panel opened (the microphone) is up.
    var holdOpen = false

    func prepare(model: AppModel) {
        self.model = model
        let theme = QuickPanelTheme.self
        let listHeight = CGFloat(Scope.allCases.count) * theme.rowHeight + Self.listPadding * 2
        let height = theme.pillHeight + Self.gap + listHeight + Self.hintHeight

        let panel = QuickPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass surfaces draw their own shadows; a window shadow on this
        // transparent, borderless panel shows up as a box around the list.
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        // Pill: glass with a black tint, a glowing caret and a mic button.
        let pillContent = NSView()
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let text = SubmitTextView()
        text.font = .systemFont(ofSize: 24, weight: .regular)
        text.textColor = theme.text
        text.insertionPointColor = theme.coral
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.placeholder = "Search or Ask"
        text.onSubmit = { [weak self] value in self?.submit(value) }
        text.onCancel = { [weak self] in
            // Escape first stops listening or speaking; a second Escape closes the panel.
            if VoiceCenter.shared.escape() { return }
            self?.hide()
        }
        text.onEdit = { [weak self] in self?.clearAnswer() }
        scroll.documentView = text

        let mic = NSButton()
        mic.isBordered = false
        mic.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Voice input")?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        mic.contentTintColor = theme.text.withAlphaComponent(0.85)
        mic.toolTip = "Click to talk, click again to send. Or hold Option+Space."
        mic.setAccessibilityLabel("Voice input")
        mic.target = self
        mic.action = #selector(micClicked)

        // Working indicator: replaces the mic from the end of a request (Return, or the end of
        // speech while it is transcribed) until the answer shows.
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.setAccessibilityLabel("Working")

        for view in [scroll, mic, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pillContent.addSubview(view)
        }
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: mic.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: mic.centerYAnchor),
        ])
        self.spinner = spinner
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: pillContent.leadingAnchor, constant: 30),
            scroll.trailingAnchor.constraint(equalTo: mic.leadingAnchor, constant: -12),
            scroll.centerYAnchor.constraint(equalTo: pillContent.centerYAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 38),
            mic.trailingAnchor.constraint(equalTo: pillContent.trailingAnchor, constant: -26),
            mic.centerYAnchor.constraint(equalTo: pillContent.centerYAnchor),
            mic.widthAnchor.constraint(equalToConstant: 28),
        ])
        let pill = Self.glass(content: pillContent, cornerRadius: theme.pillHeight / 2, tint: theme.pillTint)
        let accent = AccentLineView()

        // Scope list.
        let listContent = NSView()
        var previous: NSLayoutYAxisAnchor = listContent.topAnchor
        var rows: [ScopeRowView] = []
        for scope in Scope.allCases {
            let row = ScopeRowView(scope: scope)
            row.onClick = { [weak self] in self?.toggle(scope) }
            row.translatesAutoresizingMaskIntoConstraints = false
            listContent.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: listContent.leadingAnchor, constant: Self.listPadding),
                row.trailingAnchor.constraint(equalTo: listContent.trailingAnchor, constant: -Self.listPadding),
                row.topAnchor.constraint(equalTo: previous, constant: scope == .applications ? Self.listPadding : 0),
                row.heightAnchor.constraint(equalToConstant: theme.rowHeight),
            ])
            previous = row.bottomAnchor
            rows.append(row)
        }
        // Answer card: takes the scope list's place when a request is answered on the spot.
        let answer = AnswerView()
        answer.isHidden = true
        answer.translatesAutoresizingMaskIntoConstraints = false
        listContent.addSubview(answer)
        NSLayoutConstraint.activate([
            answer.leadingAnchor.constraint(equalTo: listContent.leadingAnchor, constant: 30),
            answer.trailingAnchor.constraint(equalTo: listContent.trailingAnchor, constant: -30),
            answer.centerYAnchor.constraint(equalTo: listContent.centerYAnchor),
        ])
        // Sources card: web lookup results with where each came from.
        let sources = SourcesView()
        sources.isHidden = true
        sources.translatesAutoresizingMaskIntoConstraints = false
        listContent.addSubview(sources)
        NSLayoutConstraint.activate([
            sources.leadingAnchor.constraint(equalTo: listContent.leadingAnchor, constant: 30),
            sources.trailingAnchor.constraint(equalTo: listContent.trailingAnchor, constant: -30),
            sources.centerYAnchor.constraint(equalTo: listContent.centerYAnchor),
            sources.heightAnchor.constraint(lessThanOrEqualTo: listContent.heightAnchor, constant: -24),
        ])
        let list = Self.glass(content: listContent, cornerRadius: theme.listCornerRadius, tint: theme.listTint)

        let hint = NSTextField(labelWithString: Self.defaultHint)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = theme.text.withAlphaComponent(0.85)
        // No surface behind the hint, so a dark halo keeps it legible on light wallpapers.
        let halo = NSShadow()
        halo.shadowColor = theme.ink.withAlphaComponent(0.8)
        halo.shadowBlurRadius = 3
        halo.shadowOffset = .zero
        hint.shadow = halo
        hint.alignment = .center

        for view in [pill, accent, list, hint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: root.topAnchor),
            pill.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pill.heightAnchor.constraint(equalToConstant: theme.pillHeight),
            accent.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
            accent.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
            accent.widthAnchor.constraint(equalTo: pill.widthAnchor, multiplier: 0.76),
            accent.heightAnchor.constraint(equalToConstant: 2),
            list.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: Self.gap),
            list.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            list.heightAnchor.constraint(equalToConstant: listHeight),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])

        let underList = hint.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 6)
        let underPill = hint.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 8)
        underPill.isActive = true
        list.isHidden = true
        self.listCard = list
        self.hintUnderList = underList
        self.hintUnderPill = underPill

        panel.contentView = root
        panel.onResignKey = { [weak self] in
            guard let self, self.isVisible, self.openStartedAt == nil, !self.waitingForTask, !self.holdOpen else { return }
            self.hide()
        }
        panel.onScopeShortcut = { [weak self] index in
            guard let scope = Scope(rawValue: index) else { return false }
            self?.toggle(scope)
            return true
        }
        self.panel = panel
        self.textView = text
        self.rows = rows
        self.answerView = answer
        self.sourcesView = sources
        self.hintLabel = hint
        self.micButton = mic
    }

    // MARK: Voice (M14)

    @objc private func micClicked() {
        VoiceCenter.shared.micClicked()
    }

    /// Listening: the mic turns coral and the field says so.
    func setListening(_ on: Bool) {
        let theme = QuickPanelTheme.self
        micButton?.image = NSImage(systemSymbolName: on ? "waveform" : "mic", accessibilityDescription: on ? "Listening" : "Voice input")?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        micButton?.contentTintColor = on ? theme.coral : theme.text.withAlphaComponent(0.85)
        micButton?.setAccessibilityLabel(on ? "Listening, click to send" : "Voice input")
        textView?.placeholder = on ? "Listening\u{2026}" : (scope.map { "Search \($0.title)" } ?? "Search or Ask")
        textView?.needsDisplay = true
        if on {
            if !waitingForTask { clearAnswer() }
            hintLabel?.stringValue = "Release to send \u{00B7} Esc to cancel \u{00B7} audio stays on this Mac and is not saved"
        } else if hintLabel?.stringValue.hasPrefix("Release to send") == true {
            hintLabel?.stringValue = Self.defaultHint
        }
    }

    /// The microphone level while listening (0...1), shown as the mic's opacity.
    func setVoiceLevel(_ level: Float) {
        guard let micButton, micButton.contentTintColor == QuickPanelTheme.coral else { return }
        micButton.alphaValue = CGFloat(0.55 + 0.45 * min(1, level * 4))
    }

    func showVoiceHint(_ line: String) {
        if !isVisible { show(trigger: .hotKey) }
        hintLabel?.stringValue = line
    }

    /// A spoken request: shown in the field, then handled like a typed one, recorded as voice.
    func submitSpoken(_ text: String) {
        if !isVisible { show(trigger: .hotKey) }
        clearAnswer()
        textView?.string = text
        submit(text, inputMode: "voice")
    }

    /// Liquid Glass surface (macOS 26) with a tint, holding `content`.
    private static func glass(content: NSView, cornerRadius: CGFloat, tint: NSColor) -> NSView {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        glass.tintColor = tint
        glass.contentView = content
        return glass
    }

    func toggle(trigger: Trigger) {
        isVisible ? hide() : show(trigger: trigger)
    }

    func show(trigger: Trigger, completion: ((Double) -> Void)? = nil) {
        guard let panel, let textView else { return }
        openStartedAt = CACurrentMediaTime()
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let top = frame.maxY - frame.height * 0.2
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: top - panel.frame.height))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        // Measured when the text view is first responder and the frame has been committed.
        DispatchQueue.main.async { [weak self] in
            guard let self, let start = self.openStartedAt else { return }
            self.openStartedAt = nil
            let ms = (CACurrentMediaTime() - start) * 1000
            if trigger != .benchmark { self.model?.recordOpenLatency(ms) }
            completion?(ms)
        }
    }

    /// Takes focus back after a macOS prompt, without moving the panel or clearing it.
    func refocus() {
        guard let panel, panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        waitingForTask = false
        setWorking(false)
        panel?.orderOut(nil)
        clearAnswer()
    }

    private func toggle(_ next: Scope) {
        scope = (scope == next) ? nil : next
    }

    private func updateScope() {
        for row in rows { row.isSelected = (row.scope == scope) }
        textView?.placeholder = scope.map { "Search \($0.title)" } ?? "Search or Ask"
        textView?.needsDisplay = true
    }

    private func submit(_ value: String, inputMode: String = "text") {
        let spoken = inputMode == "voice"
        if !spoken { VoiceCenter.shared.typedRequestStarted() }
        // Return on an answer already showing closes the panel.
        if !spoken, let answerView, let sourcesView, !answerView.isHidden || !sourcesView.isHidden {
            textView?.string = ""
            scope = nil
            hide()
            return
        }
        // The clock, opening an app, live information: answered here, never planned.
        if let quick = QuickActions.answer(value) {
            show(answer: quick)
            VoiceCenter.shared.finished(answer: quick)
            return
        }
        // With a model installed, anything the deterministic router can't answer is planned (M6).
        // A plain answer (the task only read) shows here with its sources; a task that changes
        // files or needs a confirmation moves to the task window.
        if TaskCenter.shared.canPlan, ComputeRouter(today: .today()).answer(value) == nil {
            if TaskCenter.shared.isBusy {
                textView?.string = ""
                hide()
                TaskCenter.shared.run(value, inputMode: inputMode)
                return
            }
            showSources()
            sourcesView?.showMessage("Thinking\u{2026}", detail: value)
            hintLabel?.stringValue = "Working on this Mac \u{00B7} Esc to close (a task that changes files opens its own window)"
            waitingForTask = true
            setWorking(true)
            TaskCenter.shared.run(value, inputMode: inputMode, inPanel: true)
            return
        }
        if let answer = model?.submit(value, inputMode: inputMode) {
            show(answer: answer.text)
            VoiceCenter.shared.finished(answer: answer.text)
            return
        }
        if WebLookupCenter.looksLikeQuestion(value) {
            lookUp(value)
            return
        }
        textView?.string = ""
        scope = nil
        if spoken {
            VoiceCenter.shared.finished(answer: "Saved to the Task Workspace.")
            return
        }
        hide()
    }

    private func show(answer text: String) {
        // "2 + 2 = 4": the result large, the full line small above it.
        let result = text.components(separatedBy: " = ").last ?? text
        answerView?.set(result: result, detail: text)
        answerView?.isHidden = false
        setWorking(false)
        syncList()
        for row in rows { row.isHidden = true }
        hintLabel?.stringValue = "Answered on your Mac, no model used \u{00B7} Return or Esc to close \u{00B7} keep typing for a new request"
        textView?.selectAll(nil)
        if let answerView {
            NSAccessibility.post(element: answerView, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func lookUp(_ question: String) {
        guard let sourcesView else { return }
        let web = WebLookupCenter.shared
        showSources()
        guard web.isEnabled else {
            sourcesView.showMessage("Web lookup is off", detail: "Turn it on in Settings > Web lookup to look questions up on Wikipedia or with your own search key. Your request was saved to the Task Workspace.")
            hintLabel?.stringValue = "Return or Esc to close \u{00B7} keep typing for a new request"
            return
        }
        sourcesView.showMessage("Looking up \u{201C}\(WebLookupCenter.searchQuery(from: question))\u{201D}\u{2026}", detail: "")
        hintLabel?.stringValue = "Searching through the network gate \u{00B7} Esc to close"
        lookupTask?.cancel()
        setWorking(true)
        lookupTask = Task { [weak self] in
            let lookup = await web.lookup(question)
            self?.setWorking(false)
            guard let self, !Task.isCancelled, let view = self.sourcesView, !view.isHidden else { return }
            if let error = lookup.error {
                view.showMessage("Couldn\u{2019}t look that up", detail: error)
            } else if lookup.results.isEmpty {
                view.showMessage("Not sure", detail: "No results for \u{201C}\(lookup.query)\u{201D}. Try other words.")
            } else {
                view.show(results: lookup.results, provider: lookup.provider)
                NSAccessibility.post(element: view, notification: .announcementRequested,
                                     userInfo: [.announcement: lookup.results[0].title + ". " + lookup.results[0].snippet,
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
            self.hintLabel?.stringValue = "From the web, not checked by Sevo \u{00B7} click a source to open it \u{00B7} Return or Esc to close"
            VoiceCenter.shared.finished(answer: lookup.results.isEmpty ? "I couldn't find anything on the web for that." : "Here's what I found on the web. The sources are on screen.")
        }
        textView?.selectAll(nil)
    }

    /// A task's answer from the Quick Panel, with the files it came from.
    func showTaskAnswer(_ text: String, sources: [KnowledgeCitations.Source], folder: URL) {
        guard let sourcesView else { return }
        waitingForTask = false
        setWorking(false)
        showSources()
        let files = sources.map { s in
            (label: s.label, url: s.path.hasPrefix("/") ? URL(fileURLWithPath: s.path) : folder.appendingPathComponent(s.path))
        }
        sourcesView.show(answer: text, files: files)
        hintLabel?.stringValue = files.isEmpty
            ? "Answered on this Mac \u{00B7} Return or Esc to close \u{00B7} keep typing for a new request"
            : "From your files \u{00B7} click a source to show it in Finder \u{00B7} Return or Esc to close"
        textView?.selectAll(nil)
        NSAccessibility.post(element: sourcesView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The task needs its window (a change, a confirmation, an error): the panel steps aside.
    func taskMovedToWindow() {
        waitingForTask = false
        setWorking(false)
        guard isVisible, let sourcesView, !sourcesView.isHidden else { return }
        textView?.string = ""
        scope = nil
        hide()
    }

    private func showSources() {
        answerView?.isHidden = true
        sourcesView?.isHidden = false
        for row in rows { row.isHidden = true }
        syncList()
    }

    /// Spinner in place of the mic while a request is worked on.
    func setWorking(_ on: Bool) {
        if on { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
        micButton?.isHidden = on
        if on, (textView?.string ?? "").isEmpty { textView?.placeholder = "Working\u{2026}"; textView?.needsDisplay = true }
    }

    /// The lower card shows only with an answer in it; the hint sits under whatever is last.
    private func syncList() {
        let empty = (answerView?.isHidden ?? true) && (sourcesView?.isHidden ?? true)
        listCard?.isHidden = empty
        hintUnderList?.isActive = false
        hintUnderPill?.isActive = false
        (empty ? hintUnderPill : hintUnderList)?.isActive = true
    }

    private func clearAnswer() {
        defer { syncList() }
        lookupTask?.cancel()
        if let sourcesView, !sourcesView.isHidden {
            sourcesView.isHidden = true
            for row in rows { row.isHidden = false }
            hintLabel?.stringValue = Self.defaultHint
        }
        guard let answerView, !answerView.isHidden else { return }
        answerView.isHidden = true
        for row in rows { row.isHidden = false }
        hintLabel?.stringValue = Self.defaultHint
    }
}

final class QuickPanel: NSPanel {
    var onResignKey: (() -> Void)?
    /// Cmd+1 to Cmd+4, as a zero-based index. Returns whether it was handled.
    var onScopeShortcut: ((Int) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers,
           let digit = Int(chars), (1...4).contains(digit),
           onScopeShortcut?(digit - 1) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// One row of the scope list: coral icon, title, shortcut.
final class ScopeRowView: NSView {
    let scope: QuickPanelController.Scope
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet { updateAppearance() }
    }

    private let highlight = CAGradientLayer()
    private let shortcut: NSTextField

    init(scope: QuickPanelController.Scope) {
        self.scope = scope
        shortcut = NSTextField(labelWithString: scope.shortcut)
        super.init(frame: .zero)
        wantsLayer = true

        highlight.colors = [
            QuickPanelTheme.coral.withAlphaComponent(0.30).cgColor,
            QuickPanelTheme.red.withAlphaComponent(0.14).cgColor,
        ]
        highlight.startPoint = CGPoint(x: 0, y: 0.5)
        highlight.endPoint = CGPoint(x: 1, y: 0.5)
        highlight.cornerRadius = 14
        highlight.borderWidth = 1
        highlight.borderColor = QuickPanelTheme.coral.withAlphaComponent(0.45).cgColor
        highlight.isHidden = true
        layer?.addSublayer(highlight)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: scope.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        icon.contentTintColor = QuickPanelTheme.coral

        let title = NSTextField(labelWithString: scope.title)
        title.font = .systemFont(ofSize: 17, weight: .medium)
        title.textColor = QuickPanelTheme.text

        shortcut.font = .systemFont(ofSize: 16, weight: .regular)
        shortcut.textColor = QuickPanelTheme.grey

        for view in [icon, title, shortcut] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 26),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcut.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            shortcut.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(scope.title), Command \(scope.rawValue + 1)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    private func updateAppearance() {
        highlight.isHidden = !isSelected
        shortcut.textColor = isSelected ? QuickPanelTheme.text : QuickPanelTheme.grey
        setAccessibilitySelected(isSelected)
    }
}

/// The thin red-to-coral line under the pill.
final class AccentLineView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradient.colors = [
            NSColor.clear.cgColor,
            QuickPanelTheme.red.cgColor,
            QuickPanelTheme.hotCoral.cgColor,
            QuickPanelTheme.coral.cgColor,
            NSColor.clear.cgColor,
        ]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.cornerRadius = 1
        gradient.opacity = 0.9
        layer?.addSublayer(gradient)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Return submits, Shift+Return inserts a line break, Escape cancels.
/// Draws a placeholder and a coral, glowing caret.
final class SubmitTextView: NSTextView {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// Called when the user edits the text (not when the app sets it).
    var onEdit: (() -> Void)?
    var placeholder: String = ""

    private static let glowRadius: CGFloat = 8

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit?(string)
            }
        case #selector(cancelOperation(_:)):
            onCancel?()
        default:
            super.doCommand(by: selector)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 24),
            .foregroundColor: QuickPanelTheme.placeholder,
        ]
        let padding = textContainer?.lineFragmentPadding ?? 5
        let origin = NSPoint(x: textContainerInset.width + padding, y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard flag else {
            super.drawInsertionPoint(in: rect, color: color, turnedOn: false)
            return
        }
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = QuickPanelTheme.hotCoral.withAlphaComponent(0.9)
        glow.shadowBlurRadius = Self.glowRadius
        glow.shadowOffset = .zero
        glow.set()
        let caret = NSRect(x: rect.minX, y: rect.minY, width: 2.5, height: rect.height)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: caret, xRadius: 1.25, yRadius: 1.25).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Repaint the caret's glow too, not just its one-point-wide rect.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(rect.insetBy(dx: -Self.glowRadius * 2, dy: -Self.glowRadius), avoidAdditionalLayout: flag)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        onEdit?()
    }
}

/// Shows an on-the-spot answer: the full line small, the result large and selectable.
final class AnswerView: NSView {
    private let detail = NSTextField(labelWithString: "")
    private let result = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        detail.font = .systemFont(ofSize: 15, weight: .regular)
        detail.textColor = QuickPanelTheme.grey
        detail.lineBreakMode = .byTruncatingMiddle
        result.font = .systemFont(ofSize: 40, weight: .semibold)
        result.textColor = QuickPanelTheme.text
        result.isSelectable = true
        result.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [detail, result])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(result value: String, detail line: String) {
        // "2 + 2 = 4": the small line shows the sum, the big one the result. A sentence
        // ("13 days from ... to ...") is shown once, at reading size, wrapped.
        let sentence = value == line
        detail.isHidden = sentence
        detail.stringValue = sentence ? "" : line
        result.stringValue = value
        result.font = sentence ? .systemFont(ofSize: 20, weight: .medium) : .systemFont(ofSize: 40, weight: .semibold)
        result.maximumNumberOfLines = sentence ? 4 : 1
        result.lineBreakMode = sentence ? .byWordWrapping : .byTruncatingTail
        result.cell?.wraps = sentence
        result.preferredMaxLayoutWidth = sentence ? max(bounds.width, 480) : 0
        setAccessibilityLabel(line)
    }
}

/// Web lookup results: the top result's snippet, then up to three sources (title and site),
/// each opening in the browser. Everything shown came from the web and is labelled as such.
final class SourcesView: NSView {
    private let heading = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let snippet = NSTextField(wrappingLabelWithString: "")
    private let links = NSStackView()
    private var urls: [URL] = []
    /// Files to show in Finder instead of links to open (answers from your files).
    private var revealsFiles = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        heading.font = .systemFont(ofSize: 12, weight: .medium)
        heading.textColor = QuickPanelTheme.grey
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = QuickPanelTheme.text
        title.lineBreakMode = .byTruncatingTail
        snippet.font = .systemFont(ofSize: 14)
        snippet.textColor = QuickPanelTheme.text.withAlphaComponent(0.9)
        snippet.maximumNumberOfLines = 4
        snippet.lineBreakMode = .byTruncatingTail
        snippet.isSelectable = true
        links.orientation = .vertical
        links.alignment = .leading
        links.spacing = 2
        let stack = NSStackView(views: [heading, title, snippet, links])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: snippet)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            snippet.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func showMessage(_ text: String, detail: String) {
        revealsFiles = false
        title.isHidden = false
        snippet.maximumNumberOfLines = 4
        heading.stringValue = ""
        heading.isHidden = true
        title.stringValue = text
        snippet.stringValue = detail
        snippet.isHidden = detail.isEmpty
        setLinks([])
    }

    /// A task's answer, with the files it came from as "Show in Finder" links.
    func show(answer: String, files: [(label: String, url: URL)]) {
        heading.stringValue = files.isEmpty ? "ANSWER" : "FROM YOUR FILES \u{00B7} \(files.count) SOURCE\(files.count == 1 ? "" : "S")"
        heading.isHidden = false
        title.stringValue = ""
        title.isHidden = true
        snippet.stringValue = answer
        snippet.isHidden = false
        snippet.maximumNumberOfLines = 6
        for view in links.arrangedSubviews { links.removeArrangedSubview(view); view.removeFromSuperview() }
        urls = []
        revealsFiles = true
        for (index, f) in files.enumerated() {
            urls.append(f.url)
            let button = NSButton(title: "", target: self, action: #selector(open(_:)))
            button.isBordered = false
            button.tag = urls.count - 1
            let text = NSMutableAttributedString(string: "\(index + 1)  ", attributes: [
                .foregroundColor: QuickPanelTheme.coral, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
            text.append(NSAttributedString(string: f.label, attributes: [
                .foregroundColor: QuickPanelTheme.text, .font: NSFont.systemFont(ofSize: 13, weight: .medium)]))
            button.attributedTitle = text
            button.toolTip = f.url.path
            button.setAccessibilityLabel("Source \(index + 1): \(f.label). Show in Finder")
            links.addArrangedSubview(button)
        }
        links.isHidden = urls.isEmpty
    }

    func show(results: [WebResult], provider: String) {
        revealsFiles = false
        title.isHidden = false
        snippet.maximumNumberOfLines = 4
        guard let top = results.first else { return }
        let name = WebLookupCenter.providers.first { $0.id == provider }?.name ?? provider
        heading.stringValue = "FROM \(name.uppercased()) \u{00B7} \(results.count) RESULT\(results.count == 1 ? "" : "S")"
        heading.isHidden = false
        title.stringValue = top.title
        snippet.stringValue = top.snippet
        snippet.isHidden = top.snippet.isEmpty
        setLinks(Array(results.prefix(3)))
    }

    private func setLinks(_ results: [WebResult]) {
        for view in links.arrangedSubviews { links.removeArrangedSubview(view); view.removeFromSuperview() }
        urls = []
        for (index, r) in results.enumerated() {
            guard let url = URL(string: r.url), url.scheme == "https" || url.scheme == "http" else { continue }
            urls.append(url)
            let button = NSButton(title: "", target: self, action: #selector(open(_:)))
            button.isBordered = false
            button.tag = urls.count - 1
            let text = NSMutableAttributedString(string: "\(index + 1)  ", attributes: [
                .foregroundColor: QuickPanelTheme.coral, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
            text.append(NSAttributedString(string: r.title, attributes: [
                .foregroundColor: QuickPanelTheme.text, .font: NSFont.systemFont(ofSize: 13, weight: .medium)]))
            text.append(NSAttributedString(string: "  \(r.source)", attributes: [
                .foregroundColor: QuickPanelTheme.grey, .font: NSFont.systemFont(ofSize: 12)]))
            button.attributedTitle = text
            button.toolTip = r.url
            button.setAccessibilityLabel("Source \(index + 1): \(r.title), \(r.source)")
            links.addArrangedSubview(button)
        }
        links.isHidden = urls.isEmpty
    }

    @objc private func open(_ sender: NSButton) {
        guard urls.indices.contains(sender.tag) else { return }
        if revealsFiles {
            NSWorkspace.shared.activateFileViewerSelecting([urls[sender.tag]])
        } else {
            NSWorkspace.shared.open(urls[sender.tag])
        }
    }
}
