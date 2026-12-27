// MARK: - 3. Broad-Range Concurrent Web Crawler Engine (PieFed/Lemmy/Reddit + HTML + WKWebView)

actor MediaCrawlerEngine {

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 28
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

        let maxPages = max(11, minSubsequentPages + 1)
        let seedHost = seedURL.host?.lowercased() ?? ""

        var visitedPages = Set<String>()
        var queuedPages: [URL] = [seedURL]
        var seenMediaURLs = Set<String>()
        var totalMediaFound = 0

        // 1. Native Fediverse (PieFed / Lemmy) & Reddit JSON API Crawl
        if let apiResult = await crawlFediverseOrRedditAPI(
            seedURL: seedURL,
            source: source,
            maxPages: maxPages,
            uncensoredMode: uncensoredMode,
            seenMediaURLs: &seenMediaURLs,
            onPageScanned: onPageScanned
        ), apiResult.totalMedia > 0 {
            return apiResult
        }

        // 2. General Broad HTML + Isolated Per-Request Headless WKWebView Fallback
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

            await withTaskGroup(of: (URL, String, [ScrapedMediaItem], [URL]).self) { group in
                for pageURL in batch {
                    group.addTask { [weak self] in
                        guard let self = self else { return (pageURL, "", [], []) }
                        do {
                            let (html, finalURL) = try await self.fetchHTML(from: pageURL, uncensored: uncensoredMode)
                            let title = await self.extractTitle(from: html) ?? finalURL.host ?? source.displayName
                            var media = await self.extractMediaItems(
                                from: html,
                                baseURL: finalURL,
                                sourceSiteID: source.id,
                                sourceDomain: source.displayName,
                                pageTitle: title,
                                uncensored: uncensoredMode
                            )
                            var links = await self.extractSubsequentLinks(
                                from: html,
                                baseURL: finalURL,
                                seedHost: seedHost,
                                allowCrossDomain: allowCrossDomainLinks
                            )

                            // Dedicated per-page headless WKWebView instance (no singleton race condition)
                            if media.count < 3 {
                                let rendered = await HeadlessWebScraper.scrape(url: finalURL)
                                for rawURL in rendered.mediaURLs {
                                    if let resolved = URL(string: rawURL, relativeTo: finalURL)?.absoluteURL,
                                       !self.isLikelyUIOrSiteChrome(resolved) {
                                        let kind = self.classifyMediaURL(resolved, assumeImageFromImgTag: true) ?? .image
                                        media.append(
                                            ScrapedMediaItem(
                                                mediaURL: resolved,
                                                sourcePageURL: finalURL,
                                                sourceSiteID: source.id,
                                                sourceDomain: source.displayName,
                                                pageTitle: rendered.title ?? title,
                                                kind: kind
                                            )
                                        )
                                    }
                                }
                                for rawLink in rendered.pageLinks {
                                    if let resolved = URL(string: rawLink, relativeTo: finalURL)?.absoluteURL {
                                        if allowCrossDomainLinks || self.hostsMatch(resolved.host?.lowercased() ?? "", seedHost) {
                                            links.append(resolved)
                                        }
                                    }
                                }
                            }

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

    // MARK: Native Fediverse (PieFed / Lemmy) & Reddit API Crawler

    private func crawlFediverseOrRedditAPI(
        seedURL: URL,
        source: WebsiteSource,
        maxPages: Int,
        uncensoredMode: Bool,
        seenMediaURLs: inout Set<String>,
        onPageScanned: @Sendable @escaping (Int, [ScrapedMediaItem]) -> Void
    ) async -> (pagesVisited: Int, totalMedia: Int)? {
        guard let host = seedURL.host?.lowercased(),
              let scheme = seedURL.scheme?.lowercased() else { return nil }

        let pathComponents = seedURL.pathComponents.filter { $0 != "/" }

        // A. PieFed / Lemmy community URL: https://host/c/<community>
        if pathComponents.count >= 2 && pathComponents[0].lowercased() == "c" {
            let communityRaw = pathComponents[1]
            let encodedCommunity = communityRaw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? communityRaw
            let nsfwQuery = uncensoredMode ? "&show_nsfw=true" : ""

            let endpoints = [
                "\(scheme)://\(host)/api/alpha/post/list?community_name=\(encodedCommunity)&limit=30&sort=Hot\(nsfwQuery)&page=",
                "\(scheme)://\(host)/api/v3/post/list?community_name=\(encodedCommunity)&limit=30&sort=Hot\(nsfwQuery)&page="
            ]

            for baseEndpoint in endpoints {
                var pagesVisited = 0
                var totalFound = 0

                for pageNum in 1...maxPages {
                    if Task.isCancelled { break }
                    guard let apiURL = URL(string: "\(baseEndpoint)\(pageNum)") else { continue }
                    var req = URLRequest(url: apiURL)
                    req.setValue("application/json", forHTTPHeaderField: "Accept")
                    if uncensoredMode {
                        req.setValue("over18=1; age_verified=1", forHTTPHeaderField: "Cookie")
                    }

                    guard let (data, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let posts = json["posts"] as? [[String: Any]],
                          !posts.isEmpty else {
                        break
                    }

                    pagesVisited += 1
                    var batch: [ScrapedMediaItem] = []

                    for entry in posts {
                        let postDict = (entry["post"] as? [String: Any]) ?? entry
                        let title = (postDict["title"] as? String) ?? (postDict["name"] as? String) ?? communityRaw
                        let postID = postDict["id"]
                        let pageLinkStr = (postDict["ap_id"] as? String)
                            ?? (postID != nil ? "\(scheme)://\(host)/post/\(postID!)" : seedURL.absoluteString)
                        let postPageURL = URL(string: pageLinkStr) ?? seedURL

                        let candidateStrings: [String] = [
                            postDict["url"] as? String,
                            postDict["embed_video_url"] as? String,
                            postDict["image_url"] as? String,
                            postDict["thumbnail_url"] as? String
                        ].compactMap { $0 }

                        // Extract both extensioned media URLs and extensionless /pictrs/image/ URLs from post body
                        var bodyLinks: [String] = []
                        if let body = postDict["body"] as? String {
                            bodyLinks += regexCaptureGroups(
                                in: body,
                                pattern: #"(https?://[^\s\)\"']+\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov|m3u8)(?:\?[^\s\)\"']*)?)"#
                            )
                            bodyLinks += regexCaptureGroups(
                                in: body,
                                pattern: #"(https?://[^\s\)\"']+/pictrs/image/[^\s\)\"']+)"#
                            )
                        }

                        var addedPrimaryForPost = false
                        for raw in (candidateStrings + bodyLinks) {
                            guard let mediaURL = URL(string: raw, relativeTo: seedURL)?.absoluteURL else { continue }
                            if isLikelyUIOrSiteChrome(mediaURL) { continue }

                            let isThumb = (raw == (postDict["thumbnail_url"] as? String))
                            if isThumb && addedPrimaryForPost { continue }

                            if let kind = classifyMediaURL(mediaURL, assumeImageFromImgTag: isThumb) {
                                if seenMediaURLs.insert(mediaURL.absoluteString).inserted {
                                    batch.append(
                                        ScrapedMediaItem(
                                            mediaURL: mediaURL,
                                            sourcePageURL: postPageURL,
                                            sourceSiteID: source.id,
                                            sourceDomain: source.displayName,
                                            pageTitle: title,
                                            kind: kind
                                        )
                                    )
                                    if !isThumb { addedPrimaryForPost = true }
                                }
                            }
                        }
                    }

                    totalFound += batch.count
                    onPageScanned(pagesVisited, batch)
                }

                if totalFound > 0 {
                    return (pagesVisited, totalFound)
                }
            }
        }

        // B. Reddit JSON API: https://reddit.com/r/<subreddit>
        if host.contains("reddit.com") && pathComponents.count >= 2 && pathComponents[0].lowercased() == "r" {
            let subreddit = pathComponents[1]
            let encodedSub = subreddit.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? subreddit
            var afterToken: String? = nil
            var pagesVisited = 0
            var totalFound = 0

            for _ in 1...maxPages {
                if Task.isCancelled { break }
                var urlStr = "https://www.reddit.com/r/\(encodedSub).json?limit=50&raw_json=1"
                if let after = afterToken {
                    urlStr += "&after=\(after)"
                }
                guard let apiURL = URL(string: urlStr) else { break }
                var req = URLRequest(url: apiURL)
                // Unique app User-Agent prevents Reddit HTTP 403/429 rate-limiting
                req.setValue("ios:com.duogram.app:v1.1 (by /u/duogram_app)", forHTTPHeaderField: "User-Agent")

                guard let (data, resp) = try? await session.data(for: req),
                      let http = resp as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let dataObj = root["data"] as? [String: Any],
                      let children = dataObj["children"] as? [[String: Any]],
                      !children.isEmpty else {
                    break
                }

                pagesVisited += 1
                afterToken = dataObj["after"] as? String
                var batch: [ScrapedMediaItem] = []

                for child in children {
                    guard let post = child["data"] as? [String: Any] else { continue }
                    let title = (post["title"] as? String) ?? subreddit
                    let permalink = (post["permalink"] as? String).flatMap { URL(string: "https://www.reddit.com\($0)") } ?? seedURL

                    var candidates: [String] = []

                    // 1. Prefer HLS (.m3u8) stream with audio over silent fallback_url for Reddit videos
                    if let media = post["secure_media"] as? [String: Any],
                       let redditVideo = media["reddit_video"] as? [String: Any] {
                        if let hls = redditVideo["hls_url"] as? String {
                            candidates.append(hls)
                        } else if let fallbackVideo = redditVideo["fallback_url"] as? String {
                            candidates.append(fallbackVideo)
                        }
                    }

                    // 2. Multi-image Reddit galleries (`is_gallery == true`)
                    if let isGallery = post["is_gallery"] as? Bool, isGallery,
                       let metadata = post["media_metadata"] as? [String: Any] {
                        for (_, metaVal) in metadata {
                            if let metaDict = metaVal as? [String: Any],
                               let sourceObj = metaDict["s"] as? [String: Any] {
                                if let gifURL = sourceObj["gif"] as? String {
                                    candidates.append(gifURL)
                                } else if let imgURL = sourceObj["u"] as? String {
                                    candidates.append(imgURL.replacingOccurrences(of: "&amp;", with: "&"))
                                }
                            }
                        }
                    }

                    // 3. Direct post URL
                    if let direct = post["url_overridden_by_dest"] as? String ?? post["url"] as? String {
                        candidates.append(direct)
                    }

                    for raw in candidates {
                        guard let mediaURL = URL(string: raw),
                              let kind = classifyMediaURL(mediaURL, assumeImageFromImgTag: false),
                              seenMediaURLs.insert(mediaURL.absoluteString).inserted else { continue }
                        batch.append(
                            ScrapedMediaItem(
                                mediaURL: mediaURL,
                                sourcePageURL: permalink,
                                sourceSiteID: source.id,
                                sourceDomain: source.displayName,
                                pageTitle: title,
                                kind: kind
                            )
                        )
                    }
                }

                totalFound += batch.count
                onPageScanned(pagesVisited, batch)
                if afterToken == nil { break }
            }

            if totalFound > 0 {
                return (pagesVisited, totalFound)
            }
        }

        return nil
    }

    // MARK: Network Fetch & HTML Extraction

    private func fetchHTML(from url: URL, uncensored: Bool) async throws -> (String, URL) {
        var request = URLRequest(url: url)
        if uncensored {
            request.setValue("over18=1; age_verified=1", forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let mime = http.mimeType?.lowercased() ?? ""
        if !mime.isEmpty && !mime.contains("html") && !mime.contains("xml") && !mime.contains("text") {
            return ("", http.url ?? url)
        }

        let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return (html, http.url ?? url)
    }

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

        func appendIfValid(_ rawPath: String, forcedKind: MediaKind? = nil, fromImgTag: Bool = false) {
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

            if isLikelyUIOrSiteChrome(resolved) {
                return
            }
            if !uncensored && lower.contains("sprite") {
                return
            }

            let kind = forcedKind ?? classifyMediaURL(resolved, assumeImageFromImgTag: fromImgTag)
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

        let mediaAttrPatterns: [(String, MediaKind?, Bool)] = [
            (#"<img[^>]+?(?:src|data-src|data-original|data-lazy-src)\s*=\s*["']([^"']+)["']"#, nil, true),
            (#"<video[^>]+?(?:src|data-src)\s*=\s*["']([^"']+)["']"#, .video, false),
            (#"<source[^>]+?(?:src|data-src)\s*=\s*["']([^"']+)["']"#, nil, false),
            (#"<meta[^>]+property\s*=\s*["']og:image["'][^>]+content\s*=\s*["']([^"']+)["']"#, nil, true),
            (#"<meta[^>]+property\s*=\s*["']og:video(?::url)?["'][^>]+content\s*=\s*["']([^"']+)["']"#, .video, false),
            (#"<a[^>]+href\s*=\s*["']([^"']+\.(?:jpg|jpeg|png|webp|heic|avif|gif|mp4|m4v|mov|webm|mkv|avi|flv|m3u8|ts)(?:\?[^"']*)?)["']"#, nil, false),
            (#"background-image\s*:\s*url\(["']?([^"')]+)["']?\)"#, nil, true)
        ]

        for (pattern, forcedKind, isImgTag) in mediaAttrPatterns {
            for match in regexCaptureGroups(in: html, pattern: pattern) {
                appendIfValid(match, forcedKind: forcedKind, fromImgTag: isImgTag)
            }
        }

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
                appendIfValid(highestRes, fromImgTag: true)
            }
        }

        return results
    }

    nonisolated private func isLikelyUIOrSiteChrome(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        let chromeTokens = [
            "favicon", ".svg", ".ico", "apple-touch-icon",
            "site-logo", "/logo.", "/logos/", "brand-icon",
            "avatar", "emoji", "twemoji", "badge", "spinner", "loading"
        ]
        return chromeTokens.contains { lower.contains($0) }
    }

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

    nonisolated private func hostsMatch(_ hostA: String, _ hostB: String) -> Bool {
        let cleanA = hostA.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        let cleanB = hostB.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        return cleanA == cleanB || cleanA.hasSuffix(".\(cleanB)") || cleanB.hasSuffix(".\(cleanA)")
    }

    nonisolated private func classifyMediaURL(_ url: URL, assumeImageFromImgTag: Bool = false) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        let full = url.absoluteString.lowercased()

        let gifExts: Set<String> = ["gif"]
        let videoExts: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "flv", "wmv", "m3u8", "ts", "ogv", "3gp"]
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "heif", "avif", "bmp", "tiff"]

        if gifExts.contains(ext) || full.contains("format=gif") || full.contains(".gif?") {
            return .gif
        }
        if videoExts.contains(ext) || full.contains(".m3u8") || full.contains("video/") || full.contains("v.redd.it") {
            return .video
        }
        if imageExts.contains(ext)
            || full.contains("format=jpg")
            || full.contains("format=png")
            || full.contains("format=webp")
            || full.contains("/pictrs/image/")
            || full.contains("/media/")
            || full.contains("i.redd.it/")
            || full.contains("preview.redd.it/")
            || full.contains("i.imgur.com/") {
            return .image
        }
        if assumeImageFromImgTag && ext.isEmpty {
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

/// Per-request headless WKWebView DOM extractor (eliminates singleton continuation races).
@MainActor
final class HeadlessWebScraper: NSObject, WKNavigationDelegate {

    struct Result {
        let title: String?
        let mediaURLs: [String]
        let pageLinks: [String]
    }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Never>?

    static func scrape(url: URL) async -> Result {
        let session = HeadlessWebScraper()
        return await session.run(url: url)
    }

    private func run(url: URL) async -> Result {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1400), configuration: config)
        wv.navigationDelegate = self
        self.webView = wv

        var request = URLRequest(url: url)
        request.setValue("over18=1; age_verified=1", forHTTPHeaderField: "Cookie")

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
            wv.load(request)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.finishNavigationIfNeeded()
            }
        }

        try? await Task.sleep(nanoseconds: 850_000_000)

        let js = """
        (() => {
            const media = new Set();
            document.querySelectorAll('img').forEach(img => {
                const src = img.currentSrc || img.src || img.getAttribute('data-src');
                if (src && (img.naturalWidth === 0 || img.naturalWidth >= 100)) media.add(src);
            });
            document.querySelectorAll('video, source').forEach(el => {
                const src = el.currentSrc || el.src || el.getAttribute('data-src');
                if (src) media.add(src);
            });
            const links = new Set();
            document.querySelectorAll('a[href]').forEach(a => {
                if (a.href) links.add(a.href);
            });
            return { title: document.title || '', media: Array.from(media), links: Array.from(links) };
        })();
        """

        let rawResult = try? await wv.evaluateJavaScript(js) as? [String: Any]
        wv.navigationDelegate = nil
        self.webView = nil

        let title = (rawResult?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let media = (rawResult?["media"] as? [String]) ?? []
        let links = (rawResult?["links"] as? [String]) ?? []
        return Result(title: title, mediaURLs: media, pageLinks: links)
    }

    private func finishNavigationIfNeeded() {
        guard let pending = continuation else { return }
        continuation = nil
        pending.resume()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigationIfNeeded()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishNavigationIfNeeded()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishNavigationIfNeeded()
    }
}
