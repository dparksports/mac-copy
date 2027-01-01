import ADBKit
import Foundation

/// A phone's screen opened for reading, and how to let go of it again once the reading is
/// done. MacCopy's own stack holds a USB interface that has to be closed; the adb command
/// holds nothing, because every command it runs is a whole new one.
public protocol OpenedScreen: Sendable {
    /// The screen itself: a picture of it now, and a finger dragged across it.
    var screen: any ScrollingScreen { get }
    /// The phone, for whoever wants to say which phone is being read: the device the Mac's
    /// own stack saw on the USB bus, or the serial the adb command was told to talk to.
    var phoneDescription: String? { get }
    /// Lets go of whatever the opening held. Called once, when the reading is over.
    func close() async
}

/// MacCopy's own stack: an authorized `ADBSession` over the cable, closed with the session.
public struct ADBOpenedScreen: OpenedScreen {
    private let session: ADBSession

    public init(session: ADBSession) {
        self.session = session
    }

    public var screen: any ScrollingScreen { ADBScrollingScreen(session: session) }

    public var phoneDescription: String? { session.device?.name }

    public func close() async {
        await session.close()
    }
}

/// The adb command's kind: there was never anything to hold, so there's nothing to let go.
/// The adb server, if it was started along the way, is left running: it isn't MacCopy's to
/// stop, and Android Studio or a terminal may be using it.
public struct StockADBOpenedScreen: OpenedScreen {
    private let adbScreen: StockADBScreen

    public init(screen: StockADBScreen) {
        self.adbScreen = screen
    }

    public var screen: any ScrollingScreen { adbScreen }

    public var phoneDescription: String? { adbScreen.serial }

    public func close() async {}
}
