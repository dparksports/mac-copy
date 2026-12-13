import Foundation

import MTPKit

// Two ways to look at a phone. Most people want their photos, screenshots and downloads
// without learning the phone's folder layout, so the app leads with "places" — friendly names
// that point at the folders those things actually live in. People who want the whole device
// switch to browsing every folder.

/// Which of the two views is on screen.
public enum BrowseMode: String, Codable, CaseIterable, Sendable {
    /// Friendly places: Photos, Downloads, Documents and friends.
    case simple
    /// Every folder on the phone, from the storage's root.
    case advanced

    public var displayName: String {
        switch self {
        case .simple: return "Photos & files"
        case .advanced: return "All folders"
        }
    }
}

/// A friendly top-level destination in simple mode, pointing at a real folder on the phone.
public struct PhonePlace: Identifiable, Hashable, Sendable {
    public let category: PlaceCategory
    public let name: String
    public let subtitle: String
    public let icon: String
    /// The folder's chain of names from the storage's root, such as ["DCIM", "Camera"].
    public let route: [String]
    public let object: PhoneObject

    public var id: UInt32 { object.handle }
}

/// One level of the way in: the folder object, how to reach it from the storage's root, and
/// what the breadcrumb calls it — "Photos" for a place, otherwise the folder's own name.
public struct PathEntry: Equatable, Sendable {
    public let object: PhoneObject
    public let route: [String]
    public let displayName: String
}

/// The kinds of places MacCopy offers, with their default folders.
public enum PlaceCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case photos
    case screenshots
    case downloads
    case documents
    case music
    case movies

    public var name: String {
        switch self {
        case .photos: return "Photos"
        case .screenshots: return "Screenshots"
        case .downloads: return "Downloads"
        case .documents: return "Documents"
        case .music: return "Music"
        case .movies: return "Movies"
        }
    }

    public var subtitle: String {
        switch self {
        case .photos: return "Camera photos and videos"
        case .screenshots: return "Pictures of the phone's screen"
        case .downloads: return "Files downloaded on the phone"
        case .documents: return "Documents and PDFs"
        case .music: return "Songs and audio"
        case .movies: return "Videos you've added"
        }
    }

    public var icon: String {
        switch self {
        case .photos: return "photo.on.rectangle.angled"
        case .screenshots: return "photo.artframe"
        case .downloads: return "arrow.down.circle"
        case .documents: return "doc.text"
        case .music: return "music.note.list"
        case .movies: return "film"
        }
    }

    public var id: String { rawValue }

    /// Folders to try, in order: the first that exists on the phone becomes the place.
    public var defaultCandidates: [[String]] {
        switch self {
        case .photos: return [["DCIM", "Camera"], ["DCIM"]]
        case .screenshots: return [["Pictures", "Screenshots"]]
        case .downloads: return [["Download"]]
        case .documents: return [["Documents"]]
        case .music: return [["Music"]]
        case .movies: return [["Movies"]]
        }
    }
}

/// One row of the browser: a place in simple mode, or a real file or folder in the listing.
public enum BrowserEntry: Identifiable {
    case place(PhonePlace)
    case file(PhoneObject)

    public var id: UInt32 {
        switch self {
        case .place(let place): return place.id
        case .file(let object): return object.handle
        }
    }
}

/// Remembers the folder each place points at, per phone, for people who'd rather their
/// "Downloads" meant a folder of their own choosing. Routes are the folder's chain of names
/// from the storage's root, stored slash-joined.
public struct PlaceCatalog {
    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The user-chosen route for a category on this phone, if they picked one.
    public func route(for category: PlaceCategory, phone: String) -> [String]? {
        guard let joined = defaults.string(forKey: Self.key(phone: phone, category: category)) else { return nil }
        return joined.split(separator: "/").map(String.init)
    }

    public func setRoute(_ route: [String], for category: PlaceCategory, phone: String) {
        defaults.set(route.joined(separator: "/"), forKey: Self.key(phone: phone, category: category))
    }

    /// Forgets the choice for a category, returning the place to its default folder.
    public func clearRoute(for category: PlaceCategory, phone: String) {
        defaults.removeObject(forKey: Self.key(phone: phone, category: category))
    }

    public func clearAll(phone: String) {
        for category in PlaceCategory.allCases {
            clearRoute(for: category, phone: phone)
        }
    }

    private static func key(phone: String, category: PlaceCategory) -> String {
        "places.\(phone).\(category.rawValue)"
    }
}
