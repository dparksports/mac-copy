import ADBKit
import Foundation

/// The phone's screen over an open debug session, as something a scrolling capture can drive.
/// A frame is one `screencap`, a swipe is the one drag the capture asks for.
public struct ADBScrollingScreen: ScrollingScreen {
    public let session: ADBSession

    public init(session: ADBSession) {
        self.session = session
    }

    public func capture() async throws -> ScreenFrame {
        let image = try await session.screencap()
        do {
            return try ScreenFrame(png: image.png)
        } catch let error as StitchError {
            throw error
        } catch {
            throw StitchError.undecodable(error.localizedDescription)
        }
    }

    public func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        try await session.swipe(x1: x1, y1: y1, x2: x2, y2: y2, millis: millis)
    }

    public func pressKey(_ code: Int) async throws -> Bool {
        try await session.keyevent(code)
        return true
    }

    public func mouseScroll(x: Int, y: Int, vscroll: Int) async throws -> Bool {
        try await session.scroll(x: x, y: y, vscroll: vscroll)
        return true
    }
}
