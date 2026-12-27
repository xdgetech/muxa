import CoreGraphics

/// Whether the program asked for mouse reports and marked pastes, read from its
/// output. SwiftTerm
/// 1.99.1 keeps these modes internal (docs/findings/terminal-modes.md),
/// so the iOS pane, which sends wheel reports and pastes, tracks them itself.
public struct TerminalMouse: Equatable, Sendable {
    /// Mouse tracking is on (DEC modes 9, 1000, 1002 or 1003).
    public private(set) var reports = false
    /// Reports use the SGR encoding (DEC mode 1006).
    public private(set) var sgr = false
    /// The program wants a paste between marks (DEC mode 2004).
    public private(set) var bracketsPaste = false
    /// An escape sequence cut off at the end of the last feed.
    private var pending: [UInt8] = []

    /// A longer sequence is not one of the modes read here.
    private static let maxSequence = 64
    private static let trackingModes: Set<Int> = [9, 1000, 1002, 1003]
    private static let sgrMode = 1006
    private static let pasteMode = 2004

    public init() {}

    /// The program wrote `bytes`.
    public mutating func feed<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        var data = pending
        data.append(contentsOf: bytes)
        pending = []
        var i = 0
        while i < data.count {
            guard data[i] == 0x1b else {
                i += 1
                continue
            }
            switch Self.sequence(in: data, at: i) {
            case .incomplete:
                if data.count - i <= Self.maxSequence { pending = Array(data[i...]) }
                return
            case .reset(let end):
                self = TerminalMouse()
                i = end
            case .modes(let modes, let on, let end):
                apply(modes, on: on)
                i = end
            case .other(let end):
                i = end
            }
        }
    }

    private enum Parsed {
        case incomplete
        case reset(end: Int)
        case modes([Int], on: Bool, end: Int)
        case other(end: Int)
    }

    /// The sequence at `start`, which holds ESC.
    private static func sequence(in data: [UInt8], at start: Int) -> Parsed {
        let next = start + 1
        guard next < data.count else { return .incomplete }
        switch data[next] {
        case UInt8(ascii: "c"):
            return .reset(end: next + 1)
        case UInt8(ascii: "["):
            return csi(in: data, from: next + 1)
        default:
            return .other(end: next)
        }
    }

    /// A CSI from its first parameter byte; only `? Pm h` and `? Pm l` matter.
    private static func csi(in data: [UInt8], from start: Int) -> Parsed {
        var i = start
        while i < data.count {
            let byte = data[i]
            if (0x40...0x7e).contains(byte) {
                let end = i + 1
                guard start < i, data[start] == UInt8(ascii: "?"),
                      byte == UInt8(ascii: "h") || byte == UInt8(ascii: "l")
                else { return .other(end: end) }
                let params = String(decoding: data[(start + 1)..<i], as: UTF8.self)
                let modes = params.split(separator: ";").compactMap { Int($0) }
                return .modes(modes, on: byte == UInt8(ascii: "h"), end: end)
            }
            // Not a CSI byte: the sequence was cut by a new one.
            if byte < 0x20 { return .other(end: i) }
            i += 1
        }
        return .incomplete
    }

    private mutating func apply(_ modes: [Int], on: Bool) {
        for mode in modes {
            if Self.trackingModes.contains(mode) { reports = on }
            if mode == Self.sgrMode { sgr = on }
            if mode == Self.pasteMode { bracketsPaste = on }
        }
    }

    /// The bytes of `count` wheel presses at the zero-based cell `col`, `row`.
    /// Up scrolls toward older lines.
    public func wheel(up: Bool, count: Int, col: Int, row: Int) -> [UInt8] {
        guard reports, count > 0 else { return [] }
        let button = up ? 64 : 65
        let one: [UInt8]
        if sgr {
            one = Array("\u{1b}[<\(button);\(col + 1);\(row + 1)M".utf8)
        } else {
            // The X10 encoding has one byte per value, 32 plus the 1-based cell, at most 255.
            let cell = { (n: Int) in UInt8(min(32 + n + 1, 255)) }
            one = [0x1b, UInt8(ascii: "["), UInt8(ascii: "M"), UInt8(32 + button), cell(col), cell(row)]
        }
        return Array(Array(repeating: one, count: count).joined())
    }
}

/// Finger travel as whole lines of wheel presses, keeping the rest for the next move.
public struct WheelDrag: Sendable {
    private var remainder: CGFloat = 0
    /// One drag never sends more presses than this at once, as SwiftTerm limits a flick.
    public static let maxPresses = 8

    public init() {}

    public mutating func reset() { remainder = 0 }

    /// Lines for `travel` points (positive: the finger moved down, toward older lines).
    public mutating func lines(travel: CGFloat, cellHeight: CGFloat) -> Int {
        guard cellHeight > 0 else { return 0 }
        remainder += travel
        let whole = Int((remainder / cellHeight).rounded(.towardZero))
        remainder -= CGFloat(whole) * cellHeight
        return max(-Self.maxPresses, min(Self.maxPresses, whole))
    }
}
