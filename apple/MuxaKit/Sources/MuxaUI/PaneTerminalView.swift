#if canImport(UIKit)
import MuxaSession
import SwiftTerm
import UIKit

/// Shows a pane at exactly its cols x rows, with the largest font that fits.
/// It may tell the bridge which grid it would like (`viewportGrid`, ADR 0020),
/// but it always renders the grid the pane has.
@MainActor
public final class PaneTerminalView: UIView {
    public typealias FitMode = PaneFit

    /// The design mocks' terminal colors, for the views around the terminal.
    public static let background = UIColor(TerminalTheme.muxa.background)
    public static let foreground = UIColor(TerminalTheme.muxa.foreground)

    /// The font family and colors the user picked; the font size still comes from the fit.
    public var look = TerminalLook() {
        didSet {
            guard look != oldValue else { return }
            applyColors()
            fit(force: true)
        }
    }

    public let terminalView: TerminalView
    public private(set) var cols = 80
    public private(set) var rows = 24
    public var fitMode: FitMode = .whole {
        didSet { if fitMode != oldValue { setNeedsLayout() } }
    }
    /// The visible part of a scroll view around this view; the font is picked for it.
    /// Zero means this view's own size.
    public var viewport: CGSize = .zero {
        didSet { if viewport != oldValue { setNeedsLayout() } }
    }
    /// Called after new bytes or a new screen, so a scroll view can follow the cursor.
    public var onUpdate: (_ reset: Bool) -> Void = { _ in }
    /// Called when a new screen brings a new grid size, before it is fitted and fed:
    /// a resize after the feed would clear the screen.
    public var onGridChange: () -> Void = {}
    /// The grid had to be reset after a screen was fed, which cleared it: ask the
    /// bridge for the screen again.
    public var onScreenLost: () -> Void = {}
    private var fed = false
    /// The program's mouse and paste modes, for `wheel` and `bracketsPaste`.
    private var mouse = TerminalMouse()
    private var drag = WheelDrag()
    private let replies = DropReplies()
    private var fitted: (size: CGSize, viewport: CGSize, cols: Int, rows: Int, mode: FitMode)?
    private var cell: CGSize?

    public override init(frame: CGRect) {
        terminalView = TerminalView(frame: .zero, font: nil, options: TerminalOptions(cols: 80, rows: 24, scrollback: 0))
        super.init(frame: frame)
        terminalView.terminalDelegate = replies
        // Keys come from KeyInputView; the terminal view never becomes first responder.
        terminalView.isUserInteractionEnabled = false
        applyColors()
        addSubview(terminalView)
    }

    required init?(coder: NSCoder) { nil }

    private func applyColors() {
        let theme = look.theme
        let background = UIColor(theme.background)
        terminalView.nativeForegroundColor = UIColor(theme.foreground)
        terminalView.nativeBackgroundColor = background
        terminalView.layer.backgroundColor = background.cgColor
        backgroundColor = background
        terminalView.installColors(theme.ansi.map { $0.map(SwiftTerm.Color.init) } ?? SwiftTerm.Color.defaultInstalledColors)
        if let cursor = theme.cursor { terminalView.caretColor = UIColor(cursor) }
        if let selection = theme.selection { terminalView.selectedTextBackgroundColor = UIColor(selection) }
    }

    public func reset(cols: Int, rows: Int, data: Data) {
        let changed = max(cols, 1) != self.cols || max(rows, 1) != self.rows
        self.cols = max(cols, 1)
        self.rows = max(rows, 1)
        if changed { onGridChange() }
        fit(force: true)
        // Before any layout the view has no size and fit does nothing; the grid must
        // still be right before the feed, when resizing clears nothing.
        let grid = terminalView.terminalDimensions
        if grid.cols != self.cols || grid.rows != self.rows {
            terminalView.resize(cols: self.cols, rows: self.rows)
        }
        mouse = TerminalMouse()
        mouse.feed(data)
        terminalView.feed(byteArray: [UInt8](data)[...])
        fed = true
        onUpdate(true)
    }

    /// A new grid for the screen already shown, as after a RESIZE: no paint follows
    /// (PROTOCOL-v2), and the program redraws at the new size. Until then the
    /// screen keeps its lines.
    public func resize(cols: Int, rows: Int) {
        guard max(cols, 1) != self.cols || max(rows, 1) != self.rows else { return }
        self.cols = max(cols, 1)
        self.rows = max(rows, 1)
        onGridChange()
        fit(force: true)
    }

    public func feed(_ data: Data) {
        mouse.feed(data)
        terminalView.feed(byteArray: [UInt8](data)[...])
        onUpdate(false)
    }

    /// The program asked for marked pastes (mode 2004).
    public var bracketsPaste: Bool { mouse.bracketsPaste }

    /// The wheel presses for a drag of `travel` points at `point`, in this view's
    /// coordinates; positive travel moves toward older lines. Empty unless the
    /// program reports the mouse: it keeps its own history then.
    public func wheel(travel: CGFloat, at point: CGPoint) -> [UInt8] {
        guard mouse.reports, let cell else { return [] }
        let lines = drag.lines(travel: travel, cellHeight: cell.height)
        let origin = terminalView.frame.origin
        let col = min(max(Int((point.x - origin.x) / cell.width), 0), cols - 1)
        let row = min(max(Int((point.y - origin.y) / cell.height), 0), rows - 1)
        return mouse.wheel(up: lines > 0, count: abs(lines), col: col, row: row)
    }

    /// A drag ended: its leftover travel does not carry into the next one.
    public func endWheel() { drag.reset() }

    /// The cursor cell, in this view's coordinates. Read from the emulator: SwiftTerm
    /// moves its caret view on a later frame, so the caret can still be the last screen's.
    public var cursorFrame: CGRect {
        guard let cell else { return .zero }
        let cursor = terminalView.terminalStateSnapshot().cursor
        let origin = terminalView.frame.origin
        return CGRect(
            x: origin.x + cell.width * CGFloat(cursor.col), y: origin.y + cell.height * CGFloat(cursor.row),
            width: cell.width, height: cell.height)
    }

    /// The mode a view of `viewport` size picks for itself.
    public func automaticFit(in viewport: CGSize) -> FitMode {
        let metrics = self.metrics
        return .automatic(
            wide: viewport.width > viewport.height,
            wholeFont: metrics.largestFontSize(cols: cols, rows: rows, in: viewport),
            widthFont: metrics.largestFontSize(cols: cols, rows: nil, in: viewport))
    }

    /// The grid `area` shows at `fontSize`, with cells measured as the fit measures them.
    public func viewportGrid(in area: CGSize, fontSize: CGFloat) -> PaneViewport? {
        let metrics = self.metrics
        let cell = metrics.cell(for: look.font(size: fontSize))
        return PaneViewport.fitting(area, cell: cell)
    }

    /// The size the grid needs in `fitMode` for a view of `viewport` size.
    public func gridSize(in viewport: CGSize) -> CGSize {
        let metrics = self.metrics
        let cell = metrics.cell(for: font(in: viewport, metrics: metrics))
        return CGSize(
            width: (cell.width * CGFloat(cols)).rounded(.up) + 1,
            height: (cell.height * CGFloat(rows)).rounded(.up) + 1)
    }

    private func font(in viewport: CGSize, metrics: CellMetrics) -> UIFont {
        let size = fitMode.fontSize(
            wholeFont: fitMode == .whole ? metrics.largestFontSize(cols: cols, rows: rows, in: viewport) : 0,
            widthFont: fitMode == .whole ? 0 : metrics.largestFontSize(cols: cols, rows: nil, in: viewport))
        return look.font(size: size)
    }

    private var metrics: CellMetrics { CellMetrics(scale: displayScale, look: look) }

    private var displayScale: CGFloat {
        max(window?.screen.scale ?? traitCollection.displayScale, 1)
    }

    /// The screen as text, for VoiceOver and UI tests.
    public var screenText: String {
        String(decoding: terminalView.getBufferAsData(kind: .active), as: UTF8.self)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        fit(force: false)
    }

    /// Picks the font, then sets the terminal view's frame to exactly the grid.
    private func fit(force: Bool) {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let viewport = viewport == .zero ? size : viewport
        if !force, let f = fitted, f.size == size, f.viewport == viewport, f.cols == cols, f.rows == rows,
            f.mode == fitMode
        {
            return
        }
        fitted = (size, viewport, cols, rows, fitMode)

        let metrics = self.metrics
        let font = font(in: viewport, metrics: metrics)
        let fontSize = font.pointSize
        let cell = metrics.cell(for: font)
        self.cell = cell

        // Less than one cell of slack, so SwiftTerm's floor(frame / cell) is exactly the grid.
        let width = cell.width * CGFloat(cols) + min(0.5, cell.width / 2)
        let height = cell.height * CGFloat(rows) + min(0.5, cell.height / 2)
        terminalView.frame = CGRect(
            x: max(0, ((size.width - width) / 2).rounded(.down)), y: 0, width: width, height: height)
        // The font last: setting it recomputes cols and rows from the frame just set.
        if terminalView.font.pointSize != fontSize { terminalView.font = font }
        // SwiftTerm takes a new frame's grid in its layout, keeping the program's modes;
        // its `resize` below soft-resets them.
        terminalView.layoutIfNeeded()

        // A fallback. It soft-resets, which clears a screen already fed.
        let grid = terminalView.terminalDimensions
        if grid.cols != cols || grid.rows != rows {
            terminalView.resize(cols: cols, rows: rows)
            if fed {
                fed = false
                onScreenLost()
            }
        }
    }
}

/// Cell size for a font, computed as SwiftTerm does (`computeFontDimensions`):
/// the width of "W" rounded to the pixel grid, the line height rounded up.
struct CellMetrics {
    let scale: CGFloat
    var look = TerminalLook()

    func cell(for font: UIFont) -> CGSize {
        let width = "W".size(withAttributes: [.font: font]).width
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return CGSize(
            width: max(1, (width * scale).rounded() / scale),
            height: max(1, ceil(height * scale) / scale))
    }

    /// With `rows` nil, only the width limits the font.
    func largestFontSize(cols: Int, rows: Int?, in size: CGSize) -> CGFloat {
        func fits(_ s: CGFloat) -> Bool {
            let c = cell(for: look.font(size: s))
            guard c.width * CGFloat(cols) + 1 <= size.width else { return false }
            guard let rows else { return true }
            return c.height * CGFloat(rows) + 1 <= size.height
        }
        // Cell size grows with the font size, so search it.
        var low: CGFloat = 2, high: CGFloat = 64
        guard fits(low) else { return low }
        while high - low > 0.25 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return low
    }
}

/// The emulator's replies to host queries (device attributes, cursor position)
/// must not reach the pane: tmux answers those itself. Size changes are ignored.
/// A program's clipboard write (OSC 52, as Codex's copy sends) goes to this
/// device's clipboard; SwiftTerm's default refuses a clipboard read.
final class DropReplies: TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        UIPasteboard.general.string = String(decoding: content, as: UTF8.self)
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
