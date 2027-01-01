import Foundation

import CUSBTransport
import MTPKit

/// The ADB interface of a real phone, opened through IOKit.
///
/// Android exposes this beside the MTP one whenever USB debugging is on. It's a different USB
/// interface, so it can be open at the same time as the file-transfer one: MacCopy can be
/// copying files and still take a screenshot.
public final class IOKitADBTransport: ADBTransport, @unchecked Sendable {
    private var handle: OpaquePointer?
    public let maxPacketSize: Int
    private let lock = NSLock()

    /// Opens the phone's ADB interface exclusively.
    public init(device: USBDevice) throws {
        guard let interface = device.adbInterface else {
            throw ADBError.debuggingOff
        }
        var opened: OpaquePointer?
        let status = cusbx_open(&opened, device.registryID, Int32(interface.number))
        guard status == CUSBX_OK, let opened else {
            throw ADBTransportError.from(status)
        }
        handle = opened
        maxPacketSize = max(Int(cusbx_max_packet_size_in(opened)), 64)
    }

    deinit {
        close()
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer, timeout: TimeInterval) throws -> Int {
        let handle = try usableHandle()
        var size = UInt32(buffer.count)
        let status = cusbx_bulk_read(handle, buffer.baseAddress?.assumingMemoryBound(to: UInt8.self), &size, Self.milliseconds(timeout), 0)
        guard status == CUSBX_OK else { throw ADBTransportError.from(status) }
        return Int(size)
    }

    public func write(_ buffer: UnsafeRawBufferPointer, timeout: TimeInterval) throws {
        let handle = try usableHandle()
        let status = cusbx_bulk_write(handle, buffer.baseAddress?.assumingMemoryBound(to: UInt8.self), UInt32(buffer.count), Self.milliseconds(timeout))
        guard status == CUSBX_OK else { throw ADBTransportError.from(status) }
    }

    public func abort() {
        lock.lock()
        let current = handle
        lock.unlock()
        guard let current else { return }
        _ = cusbx_abort(current)
    }

    public func close() {
        lock.lock()
        let current = handle
        handle = nil
        lock.unlock()
        guard let current else { return }
        cusbx_close(current)
    }

    private func usableHandle() throws -> OpaquePointer {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ADBTransportError.closed }
        return handle
    }

    private static func milliseconds(_ seconds: TimeInterval) -> UInt32 {
        UInt32(max(1, (seconds * 1000).rounded()))
    }
}
