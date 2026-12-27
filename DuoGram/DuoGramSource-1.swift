//
//  DuoGramScraperApp.swift
//  DuoGram — Web Media Scraper & Universal VLCKit Feed for iPhone Duo (iOS 27.1+)
//
//  ============================================================================
//  XCODE & iPHONE DUO (iOS 27.1 SDK) BUILD CHECKLIST:
//  ============================================================================
//  1. Build with Xcode 27.1+ (iOS 27.1 SDK) to unlock edge-to-edge inner
//     display rendering, right-edge vertical bars, and ArrangementView.
//     (If compiling with Swift 6.2 on an older iOS SDK < 27.1, add
//      `LEGACY_IOS_SDK` to Active Compilation Conditions in Build Settings.)
//  2. In Info.plist:
//       - Ensure UIRequiresFullScreen is NOT set to YES.
//       - NSPhotoLibraryAddUsageDescription:
//           "DuoGram saves scraped images, GIFs, and videos to your Photos."
//       - NSAppTransportSecurity -> NSAllowsArbitraryLoads = YES
//  3. Optional VLCKit:
//       - pod 'MobileVLCKit', '~> 3.6.0' (compiles immediately with AVKit fallback).
//  4. Signing & Capabilities:
//       - Enable iCloud -> iCloud Documents for iCloud Drive folder Auto Backup.
//  ============================================================================

import SwiftUI
import AVKit
import Photos
import ImageIO
import UniformTypeIdentifiers
import WebKit

#if canImport(MobileVLCKit)
import MobileVLCKit
#endif

// MARK: - 1. App Entry Point

@main
struct DuoGramScraperApp: App {
    // Store lives at the App level so folding/unfolding the iPhone Duo
    // never resets the active crawl, scroll position, or playback state.
    @StateObject private var store = MediaFeedStore()

    var body: some Scene {
        WindowGroup {
            RootAdaptiveContainer()
                .environmentObject(store)
        }
    }
}

// MARK: - 2. Data Models

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case image = "Image"
    case gif = "GIF"
    case video = "Video"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .image: return "photo"
        case .gif:   return "sparkles.rectangle.stack"
        case .video: return "play.rectangle.fill"
        }
    }
}

enum FeedLayoutMode: String, CaseIterable, Identifiable {
    case classic = "Classic"
    case grid = "Grid"
    case visualOnly = "Visual"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .classic:    return "rectangle.grid.1x2"
        case .grid:       return "square.grid.3x3"
        case .visualOnly: return "photo.on.rectangle.angled"
        }
    }
}

enum DuoFoldPosture: String {
    case closed = "Outer"
    case partiallyOpen = "Folded"
    case fullyOpen = "Open"
}

struct WebsiteSource: Identifiable, Codable, Hashable {
    let id: UUID
    var rawURLString: String
    var displayName: String
    var isEnabled: Bool
    var isFavorite: Bool
    var lastScannedDate: Date?
    var pagesScannedCount: Int
    var mediaFoundCount: Int
    var lastError: String?

    init(
        id: UUID = UUID(),
        rawURLString: String,
        displayName: String? = nil,
        isEnabled: Bool = true,
        isFavorite: Bool = false
    ) {
        self.id = id
        let normalized = WebsiteSource.normalizeURL(rawURLString)
        self.rawURLString = normalized
        self.displayName = displayName ?? (URL(string: normalized)?.host ?? normalized)
        self.isEnabled = isEnabled
        self.isFavorite = isFavorite
        self.lastScannedDate = nil
        self.pagesScannedCount = 0
        self.mediaFoundCount = 0
        self.lastError = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        rawURLString = try container.decode(String.self, forKey: .rawURLString)
        displayName = try container.decode(String.self, forKey: .displayName)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastScannedDate = try container.decodeIfPresent(Date.self, forKey: .lastScannedDate)
        pagesScannedCount = try container.decodeIfPresent(Int.self, forKey: .pagesScannedCount) ?? 0
        mediaFoundCount = try container.decodeIfPresent(Int.self, forKey: .mediaFoundCount) ?? 0
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
    }

    var url: URL? { URL(string: rawURLString) }

    /// Normalizes scheme and strips trailing slashes so `example.com` and `example.com/`
    /// are never duplicated as separate websites.
    static func normalizeURL(_ input: String) -> String {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        while trimmed.hasSuffix("/") && trimmed.count > 8 {
            trimmed.removeLast()
        }
        return trimmed
    }
}

struct ScrapedMediaItem: Identifiable, Codable, Hashable {
    let id: UUID
    let mediaURL: URL
    let sourcePageURL: URL
    let sourceSiteID: UUID
    let sourceDomain: String
    let pageTitle: String
    let kind: MediaKind
    let discoveredAt: Date

    init(
        id: UUID = UUID(),
        mediaURL: URL,
        sourcePageURL: URL,
        sourceSiteID: UUID,
        sourceDomain: String,
        pageTitle: String,
        kind: MediaKind,
        discoveredAt: Date = Date()
    ) {
        self.id = id
        self.mediaURL = mediaURL
        self.sourcePageURL = sourcePageURL
        self.sourceSiteID = sourceSiteID
        self.sourceDomain = sourceDomain
        self.pageTitle = pageTitle
        self.kind = kind
        self.discoveredAt = discoveredAt
    }

    var fileExtension: String {
        mediaURL.pathExtension.lowercased()
    }
}

struct DuoGramBackupPayload: Codable {
    var version: Int = 2
    var updatedAt: Date
    var sources: [WebsiteSource]
    var favoriteItems: [ScrapedMediaItem]
    var bookmarkedItems: [ScrapedMediaItem]
    var subsequentPagesPerSite: Int
    var allowCrossDomainCrawl: Bool
    var uncensoredMode: Bool

    init(
        version: Int = 2,
        updatedAt: Date,
        sources: [WebsiteSource],
        favoriteItems: [ScrapedMediaItem],
        bookmarkedItems: [ScrapedMediaItem],
        subsequentPagesPerSite: Int,
        allowCrossDomainCrawl: Bool,
        uncensoredMode: Bool
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.sources = sources
        self.favoriteItems = favoriteItems
        self.bookmarkedItems = bookmarkedItems
        self.subsequentPagesPerSite = subsequentPagesPerSite
        self.allowCrossDomainCrawl = allowCrossDomainCrawl
        self.uncensoredMode = uncensoredMode
    }

    // Backward-compatible decoder for v1 backups that did not include `bookmarkedItems`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        sources = try container.decode([WebsiteSource].self, forKey: .sources)
        favoriteItems = try container.decodeIfPresent([ScrapedMediaItem].self, forKey: .favoriteItems) ?? []
        bookmarkedItems = try container.decodeIfPresent([ScrapedMediaItem].self, forKey: .bookmarkedItems) ?? []
        subsequentPagesPerSite = try container.decodeIfPresent(Int.self, forKey: .subsequentPagesPerSite) ?? 12
        allowCrossDomainCrawl = try container.decodeIfPresent(Bool.self, forKey: .allowCrossDomainCrawl) ?? false
        uncensoredMode = try container.decodeIfPresent(Bool.self, forKey: .uncensoredMode) ?? true
    }
}

struct DuoGramBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(payload: DuoGramBackupPayload) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.data = (try? encoder.encode(payload)) ?? Data()
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CrawlProgress: Equatable {
    var isScanning: Bool = false
    var activeDomain: String = ""
    var pagesVisited: Int = 0
    var targetPagesPerSite: Int = 12
    var mediaDiscovered: Int = 0
}
