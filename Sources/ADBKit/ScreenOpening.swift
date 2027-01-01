import Foundation
import MTPKit

/// Opening the phone's debug interface over USB: the one way MacCopy's own stack does it,
/// in one place so the app and the command-line tool scan the bus and say the same things.
public enum ScreenOpening {

    /// The first phone on the bus with USB debugging switched on, connected and authorized.
    ///
    /// What stands in the way is explained by throwing: a phone that's there with debugging
    /// switched off says so through `ScreenAccess`, and anything on the bus that isn't a
    /// phone with the debug interface says that no such phone was seen.
    public static func openSession(
        keys: ADBKeyStore = .standard,
        log: DiagnosticsLog = .shared,
        progress: ADBSession.Progress? = nil
    ) async throws -> ADBSession {
        let devices = try USBDevice.list()
        guard let phone = ScreenAccess.phone(in: devices) else {
            if let blocker = ScreenAccess.blocker(in: devices) { throw blocker }
            throw ScreenAccessError(headline: "The Mac can't see a phone with USB debugging switched on.", advice: nil)
        }
        return try await ADBSession.open(device: phone, keys: keys, log: log, progress: progress)
    }
}
