// MARK: - 4. Media Downloader (MIME-Aware Photos Library + Files Fallback)

enum DownloadResultMessage: Equatable {
    case savedToPhotos
    case savedToFiles(URL)
    case failed(String)
}

final class MediaDownloadService {
    static let shared = MediaDownloadService()

    func download(_ item: ScrapedMediaItem) async -> DownloadResultMessage {
        do {
            let (tempLocalURL, response) = try await URLSession.shared.download(from: item.mediaURL)

            // Infer a reliable file extension from MIME type for extensionless CDN/pictrs URLs
            let resolvedExt = inferExtension(for: item, response: response)
            let baseName = "duogram_\(item.id.uuidString.prefix(8))"
            let fileName = "\(baseName).\(resolvedExt)"

            let downloadsDir = try ensureDownloadsDirectory()
            let destinationURL = downloadsDir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempLocalURL, to: destinationURL)

            let photosCompatibleVideoExts: Set<String> = ["mp4", "mov", "m4v"]
            let canSaveToPhotos = (item.kind != .video) || photosCompatibleVideoExts.contains(resolvedExt)

            if canSaveToPhotos {
                let authStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                if authStatus == .authorized || authStatus == .limited {
                    try await PHPhotoLibrary.shared().performChanges {
                        if item.kind == .video {
                            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: destinationURL)
                        } else {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: destinationURL)
                        }
                    }
                    // Clean up temporary copy after successful Photos Library save to avoid double storage
                    try? FileManager.default.removeItem(at: destinationURL)
                    return .savedToPhotos
                }
            }

            return .savedToFiles(destinationURL)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func inferExtension(for item: ScrapedMediaItem, response: URLResponse) -> String {
        if let mime = response.mimeType,
           let utType = UTType(mimeType: mime),
           let preferred = utType.preferredFilenameExtension,
           !preferred.isEmpty {
            return preferred.lowercased()
        }
        if !item.fileExtension.isEmpty {
            return item.fileExtension
        }
        switch item.kind {
        case .image: return "jpg"
        case .gif:   return "gif"
        case .video: return "mp4"
        }
    }

    private func ensureDownloadsDirectory() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent("DuoGramDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder
    }
}

// MARK: - 4b. iCloud Drive Folder Auto Backup & Restore Service (Eviction-Safe)

enum CloudBackupReadOutcome {
    case found(DuoGramBackupPayload)
    case notFound
    case evictedDownloadTimedOut
}

actor ICloudFolderBackupManager {
    static let shared = ICloudFolderBackupManager()

    private let bookmarkKey = "duogram_icloud_folder_bookmark_v1"
    private let folderNameKey = "duogram_icloud_folder_name_v1"
    private let lastBackupKey = "duogram_icloud_last_backup_v1"
    private let backupFileName = "DuoGramBackup.json"

    private var activeSessionFolderURL: URL?

    nonisolated var savedFolderName: String? {
        UserDefaults.standard.string(forKey: folderNameKey)
    }

    nonisolated var lastBackupDate: Date? {
        UserDefaults.standard.object(forKey: lastBackupKey) as? Date
    }

    nonisolated var hasLinkedFolder: Bool {
        UserDefaults.standard.data(forKey: bookmarkKey) != nil
    }

    func linkFolder(_ folderURL: URL) throws -> String {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        activeSessionFolderURL = folderURL

        let bookmarkData: Data
        do {
            bookmarkData = try folderURL.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            bookmarkData = try folderURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        UserDefaults.standard.set(bookmarkData, forKey: bookmarkKey)
        let name = folderURL.lastPathComponent.isEmpty ? "iCloud Folder" : folderURL.lastPathComponent
        UserDefaults.standard.set(name, forKey: folderNameKey)
        return name
    }

    func disconnectFolder() {
        activeSessionFolderURL = nil
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
        UserDefaults.standard.removeObject(forKey: lastBackupKey)
    }

    private func resolveLinkedFolder() throws -> URL {
        if let data = UserDefaults.standard.data(forKey: bookmarkKey) {
            var isStale = false
            do {
                let url = try URL(
                    resolvingBookmarkData: data,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if isStale {
                    _ = try? linkFolder(url)
                }
                return url
            } catch {
                if let fallback = activeSessionFolderURL {
                    return fallback
                }
                throw error
            }
        }
        if let fallback = activeSessionFolderURL {
            return fallback
        }
        throw CocoaError(.fileNoSuchFile)
    }

    func writeBackup(_ payload: DuoGramBackupPayload) throws -> Date {
        let folderURL = try resolveLinkedFolder()
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        let targetURL = folderURL.appendingPathComponent(backupFileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)

        var coordinatorError: NSError?
        var writeError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            writingItemAt: targetURL,
            options: .forReplacing,
            error: &coordinatorError
        ) { coordinatedURL in
            do {
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let err = coordinatorError ?? writeError {
            throw err
        }

        let now = Date()
        UserDefaults.standard.set(now, forKey: lastBackupKey)
        return now
    }

    /// Reads `DuoGramBackup.json` safely, waiting for evicted `.icloud` placeholders
    /// so linking a folder on a new device never overwrites an existing cloud backup.
    func readBackup() async throws -> CloudBackupReadOutcome {
        let folderURL = try resolveLinkedFolder()
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        let targetURL = folderURL.appendingPathComponent(backupFileName)
        let placeholderURL = folderURL.appendingPathComponent(".\(backupFileName).icloud")
        let fm = FileManager.default

        let hasEvictedPlaceholder = fm.fileExists(atPath: placeholderURL.path)
        if hasEvictedPlaceholder {
            try? fm.startDownloadingUbiquitousItem(at: targetURL)
            // Poll briefly up to 6 seconds for iCloud Drive to hydrate the file locally
            for _ in 0..<12 {
                if fm.fileExists(atPath: targetURL.path) { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if !fm.fileExists(atPath: targetURL.path) {
                return .evictedDownloadTimedOut
            }
        } else {
            try? fm.startDownloadingUbiquitousItem(at: targetURL)
        }

        var coordinatorError: NSError?
        var readResult: DuoGramBackupPayload?
        var readError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: targetURL,
            options: [],
            error: &coordinatorError
        ) { coordinatedURL in
            do {
                let data = try Data(contentsOf: coordinatedURL)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                readResult = try decoder.decode(DuoGramBackupPayload.self, from: data)
            } catch {
                readError = error
            }
        }

        if let err = coordinatorError ?? readError {
            let nsErr = err as NSError
            if nsErr.domain == NSCocoaErrorDomain &&
                (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError) {
                return hasEvictedPlaceholder ? .evictedDownloadTimedOut : .notFound
            }
            if nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOENT) {
                return hasEvictedPlaceholder ? .evictedDownloadTimedOut : .notFound
            }
            throw err
        }

        if let payload = readResult {
            return .found(payload)
        }
        return .notFound
    }
}

// MARK: - 5. App State Store (Single Source of Truth for Favorites & Bookmarks)

@MainActor
final class MediaFeedStore: ObservableObject {

    @Published var sources: [WebsiteSource] = [] {
        didSet {
            persistSources()
            scheduleAutoBackup()
        }
    }

    @Published var items: [ScrapedMediaItem] = []

    // Single source of truth for Favorites & Bookmarks (both persisted + iCloud synced)
    @Published var favoriteItems: [ScrapedMediaItem] = [] {
        didSet {
            favoriteURLSet = Set(favoriteItems.map { $0.mediaURL.absoluteString })
            persistFavorites()
            scheduleAutoBackup()
        }
    }

    @Published var bookmarkedItems: [ScrapedMediaItem] = [] {
        didSet {
            bookmarkedURLSet = Set(bookmarkedItems.map { $0.mediaURL.absoluteString })
            persistBookmarks()
            scheduleAutoBackup()
        }
    }

    private var favoriteURLSet: Set<String> = []
    private var bookmarkedURLSet: Set<String> = []
    private var sessionSeenMediaURLs: Set<String> = []

    // UI Controls & Filters
    @Published var layoutMode: FeedLayoutMode = .classic
    @Published var selectedKindFilter: MediaKind? = nil
    @Published var selectedSourceID: UUID? = nil
    @Published var showBookmarksOnly: Bool = false
    @Published var showFavoritesOnly: Bool = false

    // iPhone Duo Live Fold Posture & Split Inspector Selection
    @Published var foldPosture: DuoFoldPosture = .fullyOpen
    @Published var selectedInspectorItem: ScrapedMediaItem? = nil

    // Crawler Configuration
    @Published var subsequentPagesPerSite: Int = 12 {
        didSet { scheduleAutoBackup() }
    }
    @Published var allowCrossDomainCrawl: Bool = false {
        didSet { scheduleAutoBackup() }
    }
    @Published var uncensoredMode: Bool = true {
        didSet {
            UserDefaults.standard.set(uncensoredMode, forKey: uncensoredStorageKey)
            scheduleAutoBackup()
        }
    }
    @Published var crawlProgress = CrawlProgress()

    // iCloud Folder Auto Backup & Restore State
    @Published var iCloudFolderName: String? = nil
    @Published var lastCloudBackupDate: Date? = nil
    @Published var lastCloudError: String? = nil
    @Published var autoCloudSyncEnabled: Bool = true {
        didSet { UserDefaults.standard.set(autoCloudSyncEnabled, forKey: autoSyncStorageKey) }
    }
    @Published var isCloudSyncing: Bool = false

    // Lightbox & Toast Feedback
    @Published var activeLightboxItem: ScrapedMediaItem? = nil
    @Published var toastMessage: String? = nil

    private let crawler = MediaCrawlerEngine()
    private let cloudManager = ICloudFolderBackupManager.shared
    private var activeCrawlTask: Task<Void, Never>?
    private var autoBackupTask: Task<Void, Never>?
    private var isInitializing: Bool = true
    private var isRestoringFromCloud: Bool = false

    private let sourcesStorageKey = "duogram_saved_sources_v1"
    private let favoritesStorageKey = "duogram_saved_favorites_v1"
    private let bookmarksStorageKey = "duogram_saved_bookmarks_v1"
    private let uncensoredStorageKey = "duogram_uncensored_mode_v1"
    private let autoSyncStorageKey = "duogram_auto_cloud_sync_v1"

    init() {
        if UserDefaults.standard.object(forKey: uncensoredStorageKey) != nil {
            uncensoredMode = UserDefaults.standard.bool(forKey: uncensoredStorageKey)
        }
        if UserDefaults.standard.object(forKey: autoSyncStorageKey) != nil {
            autoCloudSyncEnabled = UserDefaults.standard.bool(forKey: autoSyncStorageKey)
        }

        iCloudFolderName = cloudManager.savedFolderName
        lastCloudBackupDate = cloudManager.lastBackupDate

        loadSources()
        loadFavorites()
        loadBookmarks()

        if !favoriteItems.isEmpty {
            items = favoriteItems
        }

        if sources.isEmpty {
            sources = [
                WebsiteSource(rawURLString: "https://commons.wikimedia.org/wiki/Main_Page", displayName: "Wikimedia Commons"),
                WebsiteSource(rawURLString: "https://www.nasa.gov/images", displayName: "NASA Images")
            ]
        }

        isInitializing = false

        if cloudManager.hasLinkedFolder && autoCloudSyncEnabled {
            Task {
                await autoRestoreOnLaunchIfAvailable()
            }
        }
    }

    // MARK: Query Helpers

    func isFavorite(_ item: ScrapedMediaItem) -> Bool {
        favoriteURLSet.contains(item.mediaURL.absoluteString)
    }

    func isBookmarked(_ item: ScrapedMediaItem) -> Bool {
        bookmarkedURLSet.contains(item.mediaURL.absoluteString)
    }

    var sortedSources: [WebsiteSource] {
        sources.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite {
                return lhs.isFavorite && !rhs.isFavorite
            }
            return false
        }
    }

    var filteredItems: [ScrapedMediaItem] {
        items.filter { item in
            if let siteID = selectedSourceID, item.sourceSiteID != siteID {
                return false
            }
            if let kind = selectedKindFilter, item.kind != kind {
                return false
            }
            if showBookmarksOnly && !isBookmarked(item) {
                return false
            }
            if showFavoritesOnly && !isFavorite(item) {
                return false
            }
            return true
        }
    }

    // MARK: Website Management

    func addWebsite(urlString: String, customName: String = "") {
        let normalized = WebsiteSource.normalizeURL(urlString)
        guard !normalized.isEmpty, URL(string: normalized) != nil else {
            showToast("Please enter a valid website URL.")
            return
        }

        if sources.contains(where: { $0.rawURLString.lowercased() == normalized.lowercased() }) {
            showToast("Website is already in your list.")
            return
        }

        let cleanName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSource = WebsiteSource(
            rawURLString: normalized,
            displayName: cleanName.isEmpty ? nil : cleanName
        )
        sources.insert(newSource, at: 0)
        showToast("Added \(newSource.displayName). Scanning 10+ pages…")
        scanSingleSource(newSource)
    }

    func removeSource(_ source: WebsiteSource) {
        sources.removeAll { $0.id == source.id }
        items.removeAll { $0.sourceSiteID == source.id }
        if selectedSourceID == source.id {
            selectedSourceID = nil
        }
        if selectedInspectorItem?.sourceSiteID == source.id {
            selectedInspectorItem = nil
        }
        if activeLightboxItem?.sourceSiteID == source.id {
            activeLightboxItem = nil
        }
    }

    func toggleSourceEnabled(_ source: WebsiteSource) {
        guard let idx = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[idx].isEnabled.toggle()
    }

    func toggleFavoriteSource(_ source: WebsiteSource) {
        guard let idx = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[idx].isFavorite.toggle()
        showToast(sources[idx].isFavorite ? "Added \(source.displayName) to Favorite Sites" : "Removed from Favorite Sites")
    }

    // MARK: Scanning Operations

    func scanAllEnabledSources() {
        cancelCrawl()
        let enabled = sources.filter { $0.isEnabled }
        guard !enabled.isEmpty else {
            showToast("Add or enable at least one website first.")
            return
        }

        activeCrawlTask = Task {
            crawlProgress = CrawlProgress(
                isScanning: true,
                activeDomain: enabled.first?.displayName ?? "",
                pagesVisited: 0,
                targetPagesPerSite: max(10, subsequentPagesPerSite),
                mediaDiscovered: 0
            )

            for source in enabled {
                if Task.isCancelled { break }
                await runCrawl(for: source)
            }

            crawlProgress.isScanning = false
            showToast("Scan finished • \(items.count) media items ready")
        }
    }

    func scanSingleSource(_ source: WebsiteSource) {
        cancelCrawl()
        activeCrawlTask = Task {
            crawlProgress = CrawlProgress(
                isScanning: true,
                activeDomain: source.displayName,
                pagesVisited: 0,
                targetPagesPerSite: max(10, subsequentPagesPerSite),
                mediaDiscovered: 0
            )
            await runCrawl(for: source)
            crawlProgress.isScanning = false
        }
    }

    func cancelCrawl() {
        activeCrawlTask?.cancel()
        activeCrawlTask = nil
        crawlProgress.isScanning = false
    }

    private func runCrawl(for source: WebsiteSource) async {
        crawlProgress.activeDomain = source.displayName
        crawlProgress.pagesVisited = 0
        sessionSeenMediaURLs = Set(items.map { $0.mediaURL.absoluteString })

        do {
            let summary = try await crawler.crawl(
                source: source,
                minSubsequentPages: max(10, subsequentPagesPerSite),
                allowCrossDomainLinks: allowCrossDomainCrawl,
                uncensoredMode: uncensoredMode
            ) { [weak self] pagesVisited, freshBatch in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.crawlProgress.pagesVisited = pagesVisited
                    var uniqueToAppend: [ScrapedMediaItem] = []
                    for item in freshBatch {
                        if self.sessionSeenMediaURLs.insert(item.mediaURL.absoluteString).inserted {
                            uniqueToAppend.append(item)
                        }
                    }
                    if !uniqueToAppend.isEmpty {
                        self.items.insert(contentsOf: uniqueToAppend, at: 0)
                        self.crawlProgress.mediaDiscovered += uniqueToAppend.count
                    }
                }
            }

            if let idx = sources.firstIndex(where: { $0.id == source.id }) {
                sources[idx].lastScannedDate = Date()
                sources[idx].pagesScannedCount = summary.pagesVisited
                sources[idx].mediaFoundCount = summary.totalMedia
                sources[idx].lastError = nil
            }
        } catch {
            if let idx = sources.firstIndex(where: { $0.id == source.id }) {
                sources[idx].lastError = error.localizedDescription
            }
        }
    }

    // MARK: Item Interactions

    func toggleBookmark(for item: ScrapedMediaItem) {
        let targetURL = item.mediaURL.absoluteString
        if let existingIdx = bookmarkedItems.firstIndex(where: { $0.mediaURL.absoluteString == targetURL }) {
            bookmarkedItems.remove(at: existingIdx)
            showToast("Removed Bookmark")
        } else {
            bookmarkedItems.insert(item, at: 0)
            showToast("Bookmarked")
        }
    }

    func toggleFavorite(for item: ScrapedMediaItem) {
        let targetURL = item.mediaURL.absoluteString
        if let existingIdx = favoriteItems.firstIndex(where: { $0.mediaURL.absoluteString == targetURL }) {
            favoriteItems.remove(at: existingIdx)
            showToast("Removed from Favorites")
        } else {
            favoriteItems.insert(item, at: 0)
            showToast("Added to Favorites")
        }
    }

    // MARK: iCloud Drive Folder Auto Backup & Restore

    func makeCurrentBackupPayload() -> DuoGramBackupPayload {
        DuoGramBackupPayload(
            updatedAt: Date(),
            sources: sources,
            favoriteItems: favoriteItems,
            bookmarkedItems: bookmarkedItems,
            subsequentPagesPerSite: subsequentPagesPerSite,
            allowCrossDomainCrawl: allowCrossDomainCrawl,
            uncensoredMode: uncensoredMode
        )
    }

    func handleSelectedICloudFolder(_ url: URL) {
        lastCloudError = nil
        isCloudSyncing = true
        Task {
            do {
                let folderName = try await cloudManager.linkFolder(url)
                iCloudFolderName = folderName
                showToast("Linked folder: \(folderName)")

                switch try await cloudManager.readBackup() {
                case .found(let existingBackup):
                    applyRestoredBackup(existingBackup)
                    lastCloudError = nil
                    showToast("Auto-restored \(existingBackup.sources.count) sites & \(existingBackup.favoriteItems.count) favorites")
                case .notFound:
                    await performCloudBackupNow(silent: false)
                case .evictedDownloadTimedOut:
                    // Protect existing iCloud backup from being overwritten while iCloud Drive is still downloading
                    lastCloudError = "Existing iCloud backup is still downloading. Tap Restore in a moment."
                    showToast("Backup is downloading from iCloud — tap Restore shortly.")
                }
            } catch {
                lastCloudError = error.localizedDescription
                showToast("Folder link failed: \(error.localizedDescription)")
            }
            isCloudSyncing = false
        }
    }

    func importBackupFile(from url: URL) {
        Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let backup = try decoder.decode(DuoGramBackupPayload.self, from: data)
                applyRestoredBackup(backup)
                lastCloudError = nil
                showToast("Imported \(backup.sources.count) sites & \(backup.favoriteItems.count) favorites")
            } catch {
                lastCloudError = error.localizedDescription
                showToast("Import failed: \(error.localizedDescription)")
            }
        }
    }

    func disconnectICloudFolder() {
        Task {
            await cloudManager.disconnectFolder()
            iCloudFolderName = nil
            lastCloudBackupDate = nil
            lastCloudError = nil
            showToast("Disconnected iCloud backup folder")
        }
    }

    func scheduleAutoBackup() {
        guard !isInitializing,
              !isRestoringFromCloud,
              autoCloudSyncEnabled,
              cloudManager.hasLinkedFolder else { return }

        autoBackupTask?.cancel()
        autoBackupTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if Task.isCancelled { return }
            await performCloudBackupNow(silent: true)
        }
    }

    func performCloudBackupNow(silent: Bool = false) async {
        guard cloudManager.hasLinkedFolder || iCloudFolderName != nil else {
            if !silent { showToast("Choose an iCloud folder first.") }
            return
        }

        isCloudSyncing = true
        defer { isCloudSyncing = false }

        let payload = makeCurrentBackupPayload()

        do {
            let savedDate = try await cloudManager.writeBackup(payload)
            lastCloudBackupDate = savedDate
            lastCloudError = nil
            if !silent {
                showToast("Backed up to \(iCloudFolderName ?? "iCloud Folder")")
            }
        } catch {
            lastCloudError = error.localizedDescription
            if !silent {
                showToast("Backup failed: \(error.localizedDescription)")
            }
        }
    }

    func restoreFromICloudFolderNow() async {
        guard cloudManager.hasLinkedFolder || iCloudFolderName != nil else {
            showToast("Choose an iCloud folder first.")
            return
        }

        isCloudSyncing = true
        defer { isCloudSyncing = false }

        do {
            switch try await cloudManager.readBackup() {
            case .found(let backup):
                applyRestoredBackup(backup)
                lastCloudError = nil
                showToast("Restored \(backup.sources.count) sites & \(backup.favoriteItems.count) favorites")
            case .notFound:
                lastCloudError = "No DuoGramBackup.json found in this folder yet."
                showToast("No DuoGram backup found in this folder yet.")
            case .evictedDownloadTimedOut:
                lastCloudError = "iCloud is still downloading DuoGramBackup.json. Try again shortly."
                showToast("iCloud file still downloading — try again shortly.")
            }
        } catch {
            lastCloudError = error.localizedDescription
            showToast("Restore failed: \(error.localizedDescription)")
        }
    }

    private func autoRestoreOnLaunchIfAvailable() async {
        do {
            guard case .found(let backup) = try await cloudManager.readBackup() else { return }
            let localLastBackup = cloudManager.lastBackupDate ?? .distantPast
            if backup.updatedAt > localLastBackup || (favoriteItems.isEmpty && !backup.favoriteItems.isEmpty) {
                applyRestoredBackup(backup)
                lastCloudError = nil
                showToast("Synced latest backup from iCloud")
            }
        } catch {
            lastCloudError = error.localizedDescription
        }
    }

    private func applyRestoredBackup(_ backup: DuoGramBackupPayload) {
        isRestoringFromCloud = true
        defer { isRestoringFromCloud = false }

        sources = backup.sources
        favoriteItems = backup.favoriteItems
        bookmarkedItems = backup.bookmarkedItems
        subsequentPagesPerSite = max(10, backup.subsequentPagesPerSite)
        allowCrossDomainCrawl = backup.allowCrossDomainCrawl
        uncensoredMode = backup.uncensoredMode
        lastCloudBackupDate = backup.updatedAt

        let existingURLs = Set(items.map { $0.mediaURL.absoluteString })
        let missingFavs = backup.favoriteItems.filter { !existingURLs.contains($0.mediaURL.absoluteString) }
        if !missingFavs.isEmpty {
            items.insert(contentsOf: missingFavs, at: 0)
        }
    }

    func downloadItem(_ item: ScrapedMediaItem) {
        showToast("Downloading \(item.kind.rawValue.lowercased())…")
        Task {
            let result = await MediaDownloadService.shared.download(item)
            switch result {
            case .savedToPhotos:
                showToast("Saved to Photos Library")
            case .savedToFiles(let url):
                showToast("Saved to Files: \(url.lastPathComponent)")
            case .failed(let reason):
                showToast("Download failed: \(reason)")
            }
        }
    }

    func showToast(_ message: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toastMessage == message {
                withAnimation(.easeOut(duration: 0.25)) {
                    toastMessage = nil
                }
            }
        }
    }

    // MARK: Persistence

    private func persistSources() {
        if let encoded = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(encoded, forKey: sourcesStorageKey)
        }
    }

    private func loadSources() {
        guard let data = UserDefaults.standard.data(forKey: sourcesStorageKey),
              let decoded = try? JSONDecoder().decode([WebsiteSource].self, from: data) else {
            return
        }
        sources = decoded
    }

    private func persistFavorites() {
        if let encoded = try? JSONEncoder().encode(favoriteItems) {
            UserDefaults.standard.set(encoded, forKey: favoritesStorageKey)
        }
    }

    private func loadFavorites() {
        guard let data = UserDefaults.standard.data(forKey: favoritesStorageKey),
              let decoded = try? JSONDecoder().decode([ScrapedMediaItem].self, from: data) else {
            return
        }
        favoriteItems = decoded
        favoriteURLSet = Set(decoded.map { $0.mediaURL.absoluteString })
    }

    private func persistBookmarks() {
        if let encoded = try? JSONEncoder().encode(bookmarkedItems) {
            UserDefaults.standard.set(encoded, forKey: bookmarksStorageKey)
        }
    }

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: bookmarksStorageKey),
              let decoded = try? JSONDecoder().decode([ScrapedMediaItem].self, from: data) else {
            return
        }
        bookmarkedItems = decoded
        bookmarkedURLSet = Set(decoded.map { $0.mediaURL.absoluteString })
    }
}
