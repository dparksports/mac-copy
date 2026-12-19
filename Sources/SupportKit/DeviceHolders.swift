import AppKit
import Foundation

import MTPKit

/// A process that has a device open, which is how macOS records "another app is using it".
public struct DeviceHolder: Sendable, Equatable, Hashable, Identifiable {
    public let pid: Int32
    /// The process name the kernel recorded, such as "ptpcamera".
    public let processName: String

    public var id: Int32 { pid }

    public init(pid: Int32, processName: String) {
        self.pid = pid
        self.processName = processName
    }

    /// From the kernel's own spelling: "pid 431, ptpcamera".
    public init?(creator: String) {
        let parts = creator.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, parts[0].hasPrefix("pid ") else { return nil }
        let number = parts[0].dropFirst(4).trimmingCharacters(in: .whitespaces)
        guard let pid = Int32(number), !parts[1].isEmpty else { return nil }
        self.init(pid: pid, processName: parts[1])
    }

    /// Process names a person wouldn't recognise, with what they would call the app. These come
    /// first, because the app's own name for itself can be just as unhelpful.
    static let familiarNames = [
        "ptpcamera": "Image Capture",
        "PTPCamera": "Image Capture",
        "ptpcamerad": "Apple's photo-import service",
    ]

    /// Whether this is one of Apple's photo-import processes, which wake up as a phone is
    /// plugged in and claim it before anything else can open it. Their kernel spelling differs
    /// across macOS versions: "ptpcamera" and "ptpcamerad".
    public var isApplePhotoImporter: Bool {
        processName.lowercased().hasPrefix("ptpcamera")
    }

    /// Asks the process to stop, the way pressing stop would: a polite termination signal, and
    /// launchd starts it again if something needs it.
    @discardableResult
    public func stop() -> Bool {
        kill(pid, SIGTERM) == 0
    }

    /// Whether a process with this pid exists right now, asked with signal 0. Unlike
    /// `isRunning`, this sees daemons too: a service like the photo importer has no running
    /// app to ask about.
    public var isAlive: Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// The one signal no process may decline.
    @discardableResult
    public func forceStop() -> Bool {
        kill(pid, SIGKILL) == 0
    }

    /// Makes the process let go, escalating until it is gone: a polite termination first,
    /// and if it is still there `grace` seconds later — an import service finishing a scan,
    /// say — the one signal it cannot sit out. Returns whether the process was seen to
    /// leave, checked rather than assumed: a signal is a request even when it is a strong
    /// one.
    public func stopUntilGone(grace: TimeInterval = 2, killGrace: TimeInterval = 2) async -> Bool {
        stop()
        if await gone(within: grace) { return true }
        forceStop()
        return await gone(within: killGrace)
    }

    /// Waits for the process to leave, looking every tenth of a second.
    private func gone(within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isAlive { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !isAlive
    }

    /// Whether this holder is a regular running app — Brave, Android File Transfer, Photos —
    /// which can be asked to quit the way a person would. Importers are services, not apps:
    /// they get the stand-down, not a quit.
    public var isQuittableApp: Bool {
        !isApplePhotoImporter && NSRunningApplication(processIdentifier: pid) != nil
    }

    /// Asks the app to quit the normal way, as if from its own menu: the regular termination
    /// path, so it can save what it needs to first. False when there is no such app, or
    /// macOS turned the request down.
    @discardableResult
    public func quit() -> Bool {
        NSRunningApplication(processIdentifier: pid)?.terminate() ?? false
    }

    /// What to call it in a sentence: a familiar name if it has one, else the app's name if it's
    /// an app that's running, else the process name.
    public var displayName: String {
        if let familiar = Self.familiarNames[processName] { return familiar }
        if let application = NSRunningApplication(processIdentifier: pid),
           let name = application.localizedName, !name.isEmpty {
            return name
        }
        return processName
    }

    public var isRunning: Bool {
        NSRunningApplication(processIdentifier: pid) != nil
    }
}

public extension USBDevice {
    /// The processes with this device open, in the kernel's spelling.
    var deviceHolders: [DeviceHolder] {
        holders.compactMap(DeviceHolder.init(creator:))
    }

    /// The same, leaving out this app. A device it has open itself isn't being kept from it.
    var otherHolders: [DeviceHolder] {
        let own = ProcessInfo.processInfo.processIdentifier
        return deviceHolders.filter { $0.pid != own }
    }
}
