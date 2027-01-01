import Foundation
import MTPKit

/// Finding the phone whose screen can be read among what's on the USB bus, and saying what
/// stands in the way when there isn't one.
public enum ScreenAccess {
    /// The first phone on the bus with USB debugging switched on, which is the one whose
    /// screen the Mac can read.
    public static func phone(in devices: [USBDevice]) -> USBDevice? {
        devices.first { $0.adbInterface != nil }
    }

    /// Why no phone's screen can be read, when `phone(in:)` found none: usually a phone that's
    /// there but has USB debugging switched off. Nil when there's nothing phone-like to say
    /// it about.
    public static func blocker(in devices: [USBDevice]) -> ScreenAccessError? {
        guard let phone = devices.first(where: { $0.isUsablePhone || $0.isProbablyPhoneWithoutFileTransfer }) else { return nil }
        return ScreenAccessError(
            headline: "\(phone.name) has USB debugging switched off, so its screen can't be read from here.",
            advice: .enableUSBDebugging
        )
    }
}

/// What stands between the Mac and a phone's screen, phrased for the person at the Mac.
public struct ScreenAccessError: Error, LocalizedError, Sendable, Equatable {
    public let headline: String
    public let advice: ADBAdvice?

    public init(headline: String, advice: ADBAdvice?) {
        self.headline = headline
        self.advice = advice
    }

    public var errorDescription: String? { headline }
}
