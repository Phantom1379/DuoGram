//
//  DuoGramScraperApp.swift
//  DuoGram — Web Media Scraper & Universal VLCKit Feed for iPhone Duo
//
//  ============================================================================
//  XCODE & iPHONE DUO SETUP GUIDE:
//  ============================================================================
//  1. Create a new iOS App project in Xcode (iOS 17+ / iOS 27.1+ SDK for
//     native iPhone Duo unfolded & right-edge safe-area support).
//  2. Replace the generated App file with this single self-contained file.
//  3. Add MobileVLCKit via Swift Package Manager or CocoaPods:
//       - CocoaPods: pod 'MobileVLCKit', '~> 3.6.0'
//       - Or SPM binary target wrapping MobileVLCKit.xcframework
//     (Note: This file uses `#if canImport(MobileVLCKit)` so it compiles and
//      runs immediately with an AVKit fallback until you link MobileVLCKit.)
//  4. Add the following keys to Info.plist:
//       - NSPhotoLibraryAddUsageDescription:
//           "DuoGram saves scraped images, GIFs, and videos to your Photos."
//       - NSAppTransportSecurity -> NSAllowsArbitraryLoads = YES
//           (Optional, allows scanning older HTTP-only websites.)
//  5. Enable "iCloud" -> "iCloud Documents" in Xcode Signing & Capabilities
//     so the user can select any iCloud Drive folder for Auto Backup & Restore.
//  ============================================================================

import SwiftUI
import AVKit
import Photos
import ImageIO
import UniformTypeIdentifiers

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

/// Supported media categories extracted by the web crawler.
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

/// The three Instagram-inspired feed layouts requested.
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

/// Represents a user-supplied website source to crawl.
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

    // Backward-compatible decoder so existing saved sources upgrade seamlessly.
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

    /// Ensures user input like "example.com" becomes "https://example.com".
    static func normalizeURL(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }
}

/// Represents a single scraped image, GIF, or video item.
struct ScrapedMediaItem: Identifiable, Codable, Hashable {
    let id: UUID
    let mediaURL: URL
    let sourcePageURL: URL
    let sourceSiteID: UUID
    let sourceDomain: String
    let pageTitle: String
    let kind: MediaKind
    let discoveredAt: Date
    var isBookmarked: Bool = false
    var isFavorite: Bool = false

    init(
        id: UUID = UUID(),
        mediaURL: URL,
        sourcePageURL: URL,
        sourceSiteID: UUID,
        sourceDomain: String,
        pageTitle: String,
        kind: MediaKind,
        discoveredAt: Date = Date(),
        isBookmarked: Bool = false,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.mediaURL = mediaURL
        self.sourcePageURL = sourcePageURL
        self.sourceSiteID = sourceSiteID
        self.sourceDomain = sourceDomain
        self.pageTitle = pageTitle
        self.kind = kind
        self.discoveredAt = discoveredAt
        self.isBookmarked = isBookmarked
        self.isFavorite = isFavorite
    }

    var fileExtension: String {
        mediaURL.pathExtension.lowercased()
    }
}

/// Complete backup payload serialized into the user's chosen iCloud Drive folder.
struct DuoGramBackupPayload: Codable {
    var version: Int = 1
    var updatedAt: Date
    var sources: [WebsiteSource]
    var favoriteItems: [ScrapedMediaItem]
    var subsequentPagesPerSite: Int
    var allowCrossDomainCrawl: Bool
    var uncensoredMode: Bool
}

/// FileDocument wrapper enabling one-tap JSON backup export as a guaranteed fallback.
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

/// Real-time progress snapshot emitted by the crawler.
struct CrawlProgress: Equatable {
    var isScanning: Bool = false
    var activeDomain: String = ""
    var pagesVisited: Int = 0
    var targetPagesPerSite: Int = 12
    var mediaDiscovered: Int = 0
}

// MARK: - 3. Broad-Range Concurrent Web Crawler Engine

/// Actor responsible for fetching web pages, discovering at least 10 subsequent
/// linked pages per seed URL, and extracting images, GIFs, and videos.
actor MediaCrawlerEngine {

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 6
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        self.session = URLSession(configuration: config)
    }

    /// Crawls a website starting from its seed URL and automatically follows
    /// subsequent linked pages up to `minPagesToScan` (minimum 11 total pages:
    /// the seed page + at least 10 subsequent linked pages).
    func crawl(
        source: WebsiteSource,
        minSubsequentPages: Int = 10,
        allowCrossDomainLinks: Bool = false,
        uncensoredMode: Bool = true,
        onPageScanned: @Sendable @escaping (Int, [ScrapedMediaItem]) -> Void
    ) async throws -> (pagesVisited: Int, totalMedia: Int) {

        guard let seedURL = source.url else {
            throw URLError(.badURL)
        }

        // Enforce at least 10 subsequent pages in addition to the initial page.
        let maxPages = max(11, minSubsequentPages + 1)
        let seedHost = seedURL.host?.lowercased() ?? ""

        var visitedPages = Set<String>()
        var queuedPages: [URL] = [seedURL]
        var seenMediaURLs = Set<String>()
        var totalMediaFound = 0

        // Breadth-first crawl with bounded concurrency (batches of 4 pages).
        while !queuedPages.isEmpty && visitedPages.count < maxPages {
            try Task.checkCancellation()

            let remainingBudget = maxPages - visitedPages.count
            let batchSize = min(4, min(remainingBudget, queuedPages.count))
            var batch: [URL] = []

            while batch.count < batchSize && !queuedPages.isEmpty {
                let candidate = queuedPages.removeFirst()
                let key = canonicalPageKey(candidate)
                if !visitedPages.contains(key) {
                    visitedPages.insert(key)
                    batch.append(candidate)
                }
            }

            if batch.isEmpty { break }

            // Fetch the current batch of pages concurrently.
            await withTaskGroup(of: (URL, String, [ScrapedMediaItem], [URL]).self) { group in
                for pageURL in batch {
                    group.addTask { [weak self] in
                        guard let self = self else { return (pageURL, "", [], []) }
                        do {
                            let (html, finalURL) = try await self.fetchHTML(from: pageURL, uncensored: uncensoredMode)
                            let title = await self.extractTitle(from: html) ?? finalURL.host ?? source.displayName
                            let media = await self.extractMediaItems(
                                from: html,
                                baseURL: finalURL,
                                sourceSiteID: source.id,
                                sourceDomain: source.displayName,
                                pageTitle: title,
                                uncensored: uncensoredMode
                            )
                            let links = await self.extractSubsequentLinks(
                                from: html,
                                baseURL: finalURL,
                                seedHost: seedHost,
                                allowCrossDomain: allowCrossDomainLinks
                            )
                            return (finalURL, title, media, links)
                        } catch {
                            return (pageURL, "", [], [])
                        }
                    }
                }

                for await (_, _, discoveredMedia, discoveredLinks) in group {
                    var freshMedia: [ScrapedMediaItem] = []
                    for item in discoveredMedia {
                        let mediaKey = item.mediaURL.absoluteString
                        if !seenMediaURLs.contains(mediaKey) {
                            seenMediaURLs.insert(mediaKey)
                            freshMedia.append(item)
                        }
                    }

                    totalMediaFound += freshMedia.count

                    // Enqueue new subsequent links for broad scanning.
                    for link in discoveredLinks {
                        let linkKey = canonicalPageKey(link)
                        if !visitedPages.contains(linkKey) && queuedPages.count < maxPages * 4 {
                            queuedPages.append(link)
                        }
                    }

                    onPageScanned(visitedPages.count, freshMedia)
                }
            }
        }

        return (visitedPages.count, totalMediaFound)
    }

    // MARK: Network Fetch

    private func fetchHTML(from url: URL, uncensored: Bool) async throws -> (String, URL) {
        var request = URLRequest(url: url)
        if uncensored {
            // Standard unrestricted headers (no SafeSearch/content-filtering headers).
            request.setValue("over18=1; age_verified=1", forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        // Only parse HTML/text responses for links; skip huge binary files.
        let mime = http.mimeType?.lowercased() ?? ""
        if !mime.isEmpty && !mime.contains("html") && !mime.contains("xml") && !mime.contains("text") {
            return ("", http.url ?? url)
        }

        let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return (html, http.url ?? url)
    }

    // MARK: HTML Parsing & Extraction

    private func canonicalPageKey(_ url: URL) -> String {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: true)
        comps?.fragment = nil
        let str = comps?.string ?? url.absoluteString
        return str.hasSuffix("/") ? String(str.dropLast()) : str
    }

    private func extractTitle(from html: String) -> String? {
        let pattern = #"<title[^>]*>(.*?)</title>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let titleRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let raw = String(html[titleRange])
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    /// Extracts images, animated GIFs, and videos from HTML tags, attributes,
    /// OpenGraph metadata, and direct media anchors.
    private func extractMediaItems(
        from html: String,
        baseURL: URL,
        sourceSiteID: UUID,
        sourceDomain: String,
        pageTitle: String,
        uncensored: Bool
    ) -> [ScrapedMediaItem] {
        var results: [ScrapedMediaItem] = []
        var localSeen = Set<String>()

        func appendIfValid(_ rawPath: String, forcedKind: MediaKind? = nil) {
            let cleaned = rawPath
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "&amp;", with: "&")

            guard !cleaned.isEmpty,
                  !cleaned.hasPrefix("data:"),
                  !cleaned.hasPrefix("javascript:"),
                  !cleaned.hasPrefix("mailto:"),
                  let resolved = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return
            }

            let abs = resolved.absoluteString
            let lower = abs.lowercased()

            // Skip only non-media UI vector/icon chrome; never censor or block any content domains/keywords.
            if lower.contains("favicon") || lower.hasSuffix(".svg") || lower.hasSuffix(".ico") {
                return
            }
            if !uncensored && lower.contains("sprite") {
                return
            }

            let kind = forcedKind ?? classifyMediaURL(resolved)
            guard let finalKind = kind else { return }

            if localSeen.insert(abs).inserted {
                results.append(
                    ScrapedMediaItem(
                        mediaURL: resolved,
                        sourcePageURL: baseURL,
                        sourceSiteID: sourceSiteID,
                        sourceDomain: sourceDomain,
                        pageTitle: pageTitle,
                        kind: finalKind
                    )
                )
            }
        }

        // 1. Standard <img>, <video>, <source> src / data-src / data-original / poster attributes
        let mediaAttrPatterns: [(String, MediaKind?)] = [
            (#"<img[^>]+?(?:src|data-src|data-original|data-lazy-src)\s*=\s*["']([^"']+)["']"#, nil),
            (#"<video[^>]+?(?:src|data-src)\s*=\s*["']([^"']+)["']"#, .video),
            (#"<source[^>]+?(?:src|data-src)\s*=\s*["']([^"']+)["']"#, nil),
            (#"<meta[^>]+property\s*=\s*["']og:image["'][^>]+content\s*=\s*["']([^"']+)["']"#, nil),
            (#"<meta[^>]+property\s*=\s*["']og:video(?::url)?["'][^>]+content\s*=\s*["']([^"']+)["']"#, .video),
            (#"<a[^>]+href\s*=\s*["']([^"']+\.(?:jpg|jpeg|png|webp|heic|avif|gif|mp4|m4v|mov|webm|mkv|avi|flv|m3u8|ts)(?:\?[^"']*)?)["']"#, nil)
        ]

        for (pattern, forcedKind) in mediaAttrPatterns {
            for match in regexCaptureGroups(in: html, pattern: pattern) {
                appendIfValid(match, forcedKind: forcedKind)
            }
        }

        // 2. Responsive srcset attributes (pick highest-resolution candidate)
        let srcsetValues = regexCaptureGroups(
            in: html,
            pattern: #"srcset\s*=\s*["']([^"']+)["']"#
        )
        for srcset in srcsetValues {
            let candidates = srcset
                .split(separator: ",")
                .compactMap { entry -> String? in
                    let parts = entry.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                    return parts.first.map(String.init)
                }
            if let highestRes = candidates.last {
                appendIfValid(highestRes)
            }
        }

        return results
    }

    /// Extracts `<a href="...">` links to power the broad 10+ page crawl.
    private func extractSubsequentLinks(
        from html: String,
        baseURL: URL,
        seedHost: String,
        allowCrossDomain: Bool
    ) -> [URL] {
        let rawLinks = regexCaptureGroups(
            in: html,
            pattern: #"<a[^>]+href\s*=\s*["']([^"'#]+)["']"#
        )

        var output: [URL] = []
        var seen = Set<String>()

        let skipExtensions: Set<String> = [
            "jpg", "jpeg", "png", "gif", "webp", "svg", "ico",
            "mp4", "mov", "webm", "mkv", "avi", "mp3", "wav",
            "pdf", "zip", "rar", "dmg", "exe", "css", "js", "json", "xml"
        ]

        for raw in rawLinks {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("javascript:"),
                  !trimmed.hasPrefix("mailto:"),
                  !trimmed.hasPrefix("tel:"),
                  let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }

            if skipExtensions.contains(resolved.pathExtension.lowercased()) {
                continue
            }

            if !allowCrossDomain {
                let candidateHost = resolved.host?.lowercased() ?? ""
                if !hostsMatch(candidateHost, seedHost) {
                    continue
                }
            }

            let key = canonicalPageKey(resolved)
            if seen.insert(key).inserted {
                output.append(resolved)
            }
        }

        return output
    }

    private func hostsMatch(_ hostA: String, _ hostB: String) -> Bool {
        let cleanA = hostA.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        let cleanB = hostB.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        return cleanA == cleanB || cleanA.hasSuffix(".\(cleanB)") || cleanB.hasSuffix(".\(cleanA)")
    }

    private func classifyMediaURL(_ url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        let full = url.absoluteString.lowercased()

        let gifExts: Set<String> = ["gif"]
        let videoExts: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "flv", "wmv", "m3u8", "ts", "ogv", "3gp"]
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "heif", "avif", "bmp", "tiff"]

        if gifExts.contains(ext) || full.contains("format=gif") {
            return .gif
        }
        if videoExts.contains(ext) || full.contains(".m3u8") || full.contains("video/") {
            return .video
        }
        if imageExts.contains(ext) || full.contains("format=jpg") || full.contains("format=png") || full.contains("format=webp") {
            return .image
        }
        return nil
    }

    private func regexCaptureGroups(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)
        return matches.compactMap { match in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }
}