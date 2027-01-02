#if canImport(UIKit)
import SwiftUI
import UIKit

struct MessageTextView: UIViewRepresentable {
    let shown: MessageText.Shown
    let fills: Bool
    let actions: MessageActions
    let identifier: String

    func makeUIView(context: Context) -> MessageUITextView {
        let view = MessageUITextView()
        view.accessibilityIdentifier = identifier
        return view
    }

    func updateUIView(_ view: MessageUITextView, context: Context) {
        view.actions = actions
        view.show(shown)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MessageUITextView, context: Context) -> CGSize? {
        uiView.message.size(width: proposal.width, fills: fills)
    }
}

/// Touch and hold selects in place; the menu over the selection also copies the message and the chat.
final class MessageUITextView: UITextView, UITextViewDelegate {
    let message: MessageLayout
    var actions: MessageActions?
    private var shown: MessageText.Shown?
    private var copyButtons: [UIButton] = []
    private var pictures: [(room: MessageImage, view: UIView)] = []

    init() {
        message = MessageLayout()
        super.init(frame: .zero, textContainer: message.container)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        message.container.widthTracksTextView = false
        message.container.heightTracksTextView = false
        dataDetectorTypes = []
        linkTextAttributes = [:]
        // A drag over the chat scrolls it.
        textDragInteraction?.isEnabled = false
        delegate = self
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Copy Message") { [weak self] _ in
            self?.actions?.copyMessage()
            return true
        }]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ new: MessageText.Shown) {
        guard new != shown else { return }
        shown = new
        let selected = message.show(new.text, lines: new.lines, selected: selectedRange)
        textContainerInset = UIEdgeInsets(top: message.inset, left: 0, bottom: message.inset, right: 0)
        selectedRange = selected
        copyButtons.forEach { $0.removeFromSuperview() }
        copyButtons = []
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        message.use(width: bounds.width)
        placeCopyButtons()
        placePictures()
    }

    // MARK: Copy

    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return super.copy(sender) }
        Clipboard.copy(textStorage.messageCopy(in: selectedRange))
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: suggestedActions + [
            UIAction(title: "Copy Message") { [weak self] _ in self?.actions?.copyMessage() },
            UIAction(title: "Copy Chat") { [weak self] _ in self?.actions?.copyChat() },
        ])
    }

    /// A touch and hold on a link shows its menu without a preview, which would load the page.
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        UITextItem.MenuConfiguration(preview: nil, menu: defaultMenu)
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
            let view = UIHostingConfiguration { ChatImageCard(image: room.image, source: source) }.margins(.all, 0).makeContentView()
            view.backgroundColor = .clear
            addSubview(view)
            pictures.append((room, view))
        }
        for (picture, place) in zip(pictures, boxes) {
            picture.view.frame = place.box.offsetBy(dx: 0, dy: message.inset)
        }
    }

    // MARK: Code

    private func placeCopyButtons() {
        let boxes = message.manager.codeBoxes()
        if copyButtons.count != boxes.count {
            copyButtons.forEach { $0.removeFromSuperview() }
            copyButtons = boxes.map { button(for: $0.code) }
            copyButtons.forEach(addSubview)
        }
        for (button, code) in zip(copyButtons, boxes) {
            button.frame = CGRect(x: code.box.maxX - minTouch, y: code.box.minY + message.inset - 6, width: minTouch, height: minTouch)
        }
    }

    private func button(for code: MessageCode) -> UIButton {
        let button = UIButton(type: .system)
        let symbol = { (name: String) in UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)) }
        button.setImage(symbol("doc.on.doc"), for: .normal)
        button.tintColor = PlatformColor(Palette.textSecondary)
        button.accessibilityLabel = "Copy Code"
        button.accessibilityIdentifier = "chat.copy.code"
        button.addAction(UIAction { [weak button] _ in
            Clipboard.copy(code.code)
            button?.setImage(symbol("checkmark"), for: .normal)
            Task {
                try? await Task.sleep(for: CopyFeedback.time)
                button?.setImage(symbol("doc.on.doc"), for: .normal)
            }
        }, for: .touchUpInside)
        return button
    }
}
#endif
