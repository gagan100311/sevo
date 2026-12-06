import AppKit
import QuartzCore
import SwiftUI

/// The Quick Panel: a floating panel with a focused text field. Created once at
/// launch and kept warm, so opening it is a show, not a build.
@MainActor
final class QuickPanelController {
    static let shared = QuickPanelController()

    enum Trigger { case hotKey, menu, benchmark }

    private var panel: QuickPanel?
    private var textView: SubmitTextView?
    private weak var model: AppModel?
    private var openStartedAt: CFTimeInterval?

    var isVisible: Bool { panel?.isVisible ?? false }

    func prepare(model: AppModel) {
        self.model = model
        let panel = QuickPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let text = SubmitTextView()
        text.font = .systemFont(ofSize: 20)
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.textContainerInset = NSSize(width: 4, height: 8)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.placeholder = "What should I do?  Return to submit, Shift+Return for a new line, Esc to close"
        text.onSubmit = { [weak self] value in self?.submit(value) }
        text.onCancel = { [weak self] in self?.hide() }
        scroll.documentView = text

        let hint = NSTextField(labelWithString: "Nothing runs yet: requests are saved to the Task Workspace.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        for view in [scroll, hint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: effect.topAnchor, constant: 28),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 20),
            hint.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -10),
        ])
        panel.contentView = effect
        panel.onResignKey = { [weak self] in
            guard let self, self.isVisible, self.openStartedAt == nil else { return }
            self.hide()
        }
        self.panel = panel
        self.textView = text
    }

    func toggle(trigger: Trigger) {
        isVisible ? hide() : show(trigger: trigger)
    }

    func show(trigger: Trigger, completion: ((Double) -> Void)? = nil) {
        guard let panel, let textView else { return }
        openStartedAt = CACurrentMediaTime()
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + frame.height * 0.66))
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

    func hide() {
        panel?.orderOut(nil)
    }

    private func submit(_ value: String) {
        model?.submit(value)
        textView?.string = ""
        hide()
    }
}

final class QuickPanel: NSPanel {
    var onResignKey: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

/// Return submits, Shift+Return inserts a line break, Escape cancels.
final class SubmitTextView: NSTextView {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var placeholder: String = ""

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
            .font: font ?? NSFont.systemFont(ofSize: 20),
            .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}
