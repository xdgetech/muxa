#if os(macOS)
import AppKit
import SwiftUI

struct MessageTextView: NSViewRepresentable {
    let shown: MessageText.Shown
    let fills: Bool
    let actions: MessageActions
    let identifier: String

    func makeNSView(context: Context) -> MessageNSTextView {
        let view = MessageNSTextView()
        view.setAccessibilityIdentifier(identifier)
        return view
    }

    func updateNSView(_ view: MessageNSTextView, context: Context) {
        view.actions = actions
        view.show(shown)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MessageNSTextView, context: Context) -> CGSize? {
        nsView.message.size(width: proposal.width, fills: fills)
    }
}

final class MessageNSTextView: NSTextView {
    let message: MessageLayout
    var actions: MessageActions?
    private var shown: MessageText.Shown?
    private var copyButtons: [CodeCopyButton] = []
    private var pictures: [(room: MessageImage, view: NSView)] = []

    init() {
        message = MessageLayout()
        super.init(frame: .zero, textContainer: message.container)
        isEditable = false
        isSelectable = true
        isRichText = false
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        message.container.widthTracksTextView = false
        message.container.heightTracksTextView = false
        textContainerInset = .zero
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Copy Message") { [weak self] in
            self?.actions?.copyMessage()
            return true
        }])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ new: MessageText.Shown) {
        guard new != shown else { return }
        shown = new
        let selected = message.show(new.text, lines: new.lines, selected: selectedRange())
        textContainerInset = NSSize(width: 0, height: message.inset)
        setSelectedRange(selected)
        dropCopyButtons()
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        placePictures()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        message.use(width: size.width)
        if !copyButtons.isEmpty { placeCopyButtons() }
        needsLayout = true
    }

    // MARK: Selection

    /// Tab does not stop at each message.
    override var canBecomeKeyView: Bool { false }

    /// One selection at a time: a message the user left shows none.
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        setSelectedRange(NSRange(location: 0, length: 0))
        return true
    }

    /// VoiceOver reads a message, as before, and does not announce a field to type in.
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityFrame() -> NSRect { window?.convertToScreen(convert(bounds, to: nil)) ?? .zero }
    override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []) + NSAccessibility.unignoredChildren(from: copyButtons + pictures.map(\.view)) }

    // MARK: Copy

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// ⌘C, a drag and the Services menu all write here.
    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return false }
        let text = selectedRanges.map { storage.messageCopy(in: $0.rangeValue) }.joined(separator: "\n")
        return pasteboard.setString(text, forType: .string)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard actions != nil else { return menu }
        menu.items.filter(Self.edits).forEach(menu.removeItem)
        let ours = [
            NSMenuItem(title: "Copy Message", action: #selector(copyMessage), keyEquivalent: ""),
            NSMenuItem(title: "Select Text", action: #selector(selectText), keyEquivalent: ""),
            NSMenuItem(title: "Copy Chat", action: #selector(copyChat), keyEquivalent: ""),
        ]
        ours.forEach { $0.target = self }
        let copy = menu.items.firstIndex { $0.action == #selector(NSText.copy(_:)) }
        for (at, item) in ours.enumerated() { menu.insertItem(item, at: copy.map { $0 + 1 + at } ?? at) }
        return menu
    }

    /// What a text view offers for text to write: Cut, Paste, and the Font, Spelling and Substitutions menus.
    private static func edits(_ item: NSMenuItem) -> Bool {
        let editing = [#selector(NSText.cut(_:)), #selector(NSText.paste(_:)), #selector(NSFontManager.orderFrontFontPanel(_:)),
                       #selector(NSText.checkSpelling(_:)), #selector(NSTextView.orderFrontSubstitutionsPanel(_:))]
        return item.action.map(editing.contains) == true || item.submenu?.items.contains(where: edits) == true
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        [#selector(copyMessage), #selector(selectText), #selector(copyChat)].contains(item.action) || super.validateMenuItem(item)
    }

    @objc private func copyMessage() { actions?.copyMessage() }
    @objc private func selectText() { actions?.selectText() }
    @objc private func copyChat() { actions?.copyChat() }

    // MARK: Links

    override func clicked(onLink link: Any, at index: Int) {
        guard let url = link as? URL, ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Images

    private func placePictures() {
        guard let source = actions?.images else { return }
        let boxes = message.manager.imageBoxes()
        // A reply that grows keeps the images it has.
        let same = zip(pictures, boxes).prefix { $0.room == $1.room }.count
        pictures[same...].forEach { $0.view.removeFromSuperview() }
        pictures.removeSubrange(same...)
        for (room, _) in boxes[same...] {
            let view = PictureView(rootView: ChatImageCard(image: room.image, source: source))
            view.sizingOptions = []
            addSubview(view)
            pictures.append((room, view))
        }
        for (picture, place) in zip(pictures, boxes) {
            picture.view.frame = place.box.offsetBy(dx: 0, dy: textContainerOrigin.y)
        }
    }

    // MARK: Code

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["code"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["code": true]))
    }

    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea?.userInfo?["code"] != nil else { return super.mouseEntered(with: event) }
        placeCopyButtons()
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea?.userInfo?["code"] != nil else { return super.mouseExited(with: event) }
        dropCopyButtons()
    }

    private func placeCopyButtons() {
        let boxes = message.manager.codeBoxes()
        if copyButtons.count != boxes.count {
            dropCopyButtons()
            copyButtons = boxes.map { CodeCopyButton($0.code) }
            copyButtons.forEach(addSubview)
        }
        for (button, code) in zip(copyButtons, boxes) {
            button.frame = NSRect(x: code.box.maxX - 30, y: code.box.minY + textContainerOrigin.y + 5, width: 24, height: 22)
        }
    }

    private func dropCopyButtons() {
        copyButtons.forEach { $0.removeFromSuperview() }
        copyButtons = []
    }
}

/// The text's own pointer, a beam, would show over an image.
private final class PictureView: NSHostingView<ChatImageCard> {
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// Copies one code block. It shows while the pointer is over the message.
private final class CodeCopyButton: NSButton {
    private let code: MessageCode

    init(_ code: MessageCode) {
        self.code = code
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = code.back.cgColor
        layer?.borderColor = code.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 5
        contentTintColor = PlatformColor(Palette.textSecondary)
        toolTip = "Copy the code"
        setAccessibilityIdentifier("chat.copy.code")
        setAccessibilityLabel("Copy Code")
        target = self
        action = #selector(copyCode)
        show("doc.on.doc")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private func show(_ symbol: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
    }

    @objc private func copyCode() {
        Clipboard.copy(code.code)
        show("checkmark")
        Task { [weak self] in
            try? await Task.sleep(for: CopyFeedback.time)
            self?.show("doc.on.doc")
        }
    }
}
#endif
