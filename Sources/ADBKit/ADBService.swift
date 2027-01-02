import Foundation

/// The two things MacCopy ever asks the phone's debug service to run, as cases rather than
/// strings. Nothing a caller could say reaches the phone as text: both commands are spelled
/// out here in full, and a swipe is made only of whole numbers. Public because the adb
/// command in StitchKit sends the same two commands, and this is the one place they're
/// spelled out.
public enum ADBService: Equatable {
    /// The screen, as a PNG on standard output.
    case screencap
    /// One finger drag across the screen. `millis` is how long the finger takes.
    case swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int)
    /// One Android key event (such as `KEYCODE_MOVE_HOME` = 122 or `KEYCODE_PAGE_UP` = 92).
    case keyevent(code: Int)
    /// One pointer-based mouse wheel scroll at `(x, y)` along `AXIS_VSCROLL`.
    /// Positive `vscroll` scrolls up toward the beginning; negative scrolls down.
    case scroll(x: Int, y: Int, vscroll: Int)

    /// What goes after "exec:" on the wire.
    public var name: String {
        switch self {
        case .screencap:
            return "exec:screencap -p"
        case .swipe(let x1, let y1, let x2, let y2, let millis):
            func word(_ value: Int) -> String {
                String(max(0, min(value, 99_999)))
            }
            return "exec:input swipe \(word(x1)) \(word(y1)) \(word(x2)) \(word(y2)) \(word(millis))"
        case .keyevent(let code):
            return "exec:input keyevent \(max(0, min(code, 99_999)))"
        case .scroll(let x, let y, let vscroll):
            let cx = max(0, min(x, 99_999))
            let cy = max(0, min(y, 99_999))
            let delta = max(-999, min(vscroll, 999))
            return "exec:input mouse scroll \(cx) \(cy) --axis VSCROLL,\(delta)"
        }
    }

    /// What the diagnostics log calls it.
    public var description: String {
        switch self {
        case .screencap: return "screencap"
        case .swipe: return "swipe"
        case .keyevent: return "keyevent"
        case .scroll: return "scroll"
        }
    }
}
