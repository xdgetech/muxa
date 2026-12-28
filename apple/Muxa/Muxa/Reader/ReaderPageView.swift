#if canImport(UIKit)
import UIKit
import WebKit

/// The Reader's web view, scrolled by a hardware keyboard. WebKit hands most key
/// presses on a page with nothing to edit back up the responder chain unread, so
/// Space, the arrows, Page Up and Down, Home and End would do nothing.
final class ReaderPageView: WKWebView {
    /// One arrow press, in points.
    private static let line: CGFloat = 40
    /// What a page step keeps of the previous screen, in points.
    private static let overlap: CGFloat = 40
    /// In seconds.
    private static let blurTime = 0.3
    /// Shows the previous (-1) or next (1) file.
    var arrowStep: ((Int) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { nil }

    /// WebKit gives a page the keyboard only for a tap on an input. Any tap must
    /// give it: Space and the arrows arrive here.
    @objc private func tapped() {
        takeKeyboard()
        // WebKit lets the keyboard go when the tap leaves an input, after a round trip to the page.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.blurTime) { [weak self] in self?.takeKeyboard() }
    }

    private func takeKeyboard() {
        guard let window else { return }
        if window.firstResponder?.isDescendant(of: self) != true { becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let key = press.key, let target = offset(for: key) {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: true)
            } else {
                if let key = press.key, let by = key.fileStep, let arrowStep {
                    stepUnlessOwned { arrowStep(by) }
                }
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    /// Where `key` scrolls to, or nil for a key that does not scroll.
    private func offset(for key: UIKey) -> CGFloat? {
        let flags = key.modifierFlags.intersection([.shift, .command, .control, .alternate])
        let page = max(scrollView.bounds.height - scrollView.adjustedContentInset.top
            - scrollView.adjustedContentInset.bottom - Self.overlap, Self.line)
        let y = scrollView.contentOffset.y
        let delta: CGFloat
        switch (key.keyCode, flags) {
        case (.keyboardSpacebar, []), (.keyboardPageDown, []): delta = page
        case (.keyboardSpacebar, .shift), (.keyboardPageUp, []): delta = -page
        case (.keyboardDownArrow, []): delta = Self.line
        case (.keyboardUpArrow, []): delta = -Self.line
        case (.keyboardEnd, []), (.keyboardDownArrow, .command): delta = .greatestFiniteMagnitude
        case (.keyboardHome, []), (.keyboardUpArrow, .command): delta = -.greatestFiniteMagnitude
        default: return nil
        }
        let top = -scrollView.adjustedContentInset.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        return min(max(y + delta, top), bottom)
    }
}

extension ReaderPageView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#else
import WebKit

/// The Mac's web view scrolls with the keyboard by itself.
typealias ReaderPageView = WKWebView
#endif
