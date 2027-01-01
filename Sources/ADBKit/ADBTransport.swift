import Foundation
import IOKit

import CUSBTransport

/// How errors from the USB layer surface to the adb engine. The cases and wording follow
/// `MTPTransportError`, so the app can describe a dropped phone the same way whichever
/// interface it was talking over.
public enum ADBTransportError: Error, LocalizedError, Sendable, Equatable {
    case timeout
    case busy
    case stalled
    case disconnected
    case aborted
    case closed
    case system(code: Int32)

    public var errorDescription: String? {
        switch self {
        case .timeout: return "The phone did not respond in time."
        case .busy: return "Another app is using the phone's debug interface."
        case .stalled: return "The phone stalled a USB transfer."
        case .disconnected: return "The phone was disconnected."
        case .aborted: return "The USB transfer was aborted."
        case .closed: return "The USB connection is closed."
        case .system(let code): return "USB error \(String(UInt32(bitPattern: code), radix: 16))."
        }
    }

    static func from(_ status: Int32) -> ADBTransportError {
        switch status {
        case Int32(CUSBX_ERR_TIMEOUT): return .timeout
        case Int32(CUSBX_ERR_BUSY): return .busy
        case Int32(CUSBX_ERR_ABORTED): return .aborted
        case Int32(CUSBX_ERR_CLOSED): return .closed
        case Int32(kIOReturnNoDevice), Int32(kIOReturnNotResponding), Int32(kIOReturnNotAttached):
            return .disconnected
        default: return .system(code: status)
        }
    }
}

/// One bulk pipe pair to a phone's ADB interface. Every call may block; `abort` and `close`
/// never do.
public protocol ADBTransport: AnyObject {
    /// Largest single USB packet the phone sends on the bulk-in pipe.
    var maxPacketSize: Int { get }
    /// Receives up to `buffer.count` bytes and returns how many arrived.
    func read(into buffer: UnsafeMutableRawBufferPointer, timeout: TimeInterval) throws -> Int
    func write(_ buffer: UnsafeRawBufferPointer, timeout: TimeInterval) throws
    /// Unblocks a pending transfer from another thread, exactly once.
    func abort()
    func close()
}
