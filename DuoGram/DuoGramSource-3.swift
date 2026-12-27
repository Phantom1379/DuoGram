// MARK: - 5. App State Store

@MainActor
final class MediaFeedStore: ObservableObject {

    // User-added websites
    @Published var sources: [WebsiteSource] = [] {
        didSet {
            persistSources()
            scheduleAutoBackup()
        }
    }

    // Scraped feed items (current session + restored favorites)
    @Published var items: [ScrapedMediaItem] = []

    // Persisted favorite media items (survive restarts & sync via iCloud folder)
    @Published var favoriteItems: [ScrapedMediaItem] = [] {
        didSet {
            persistFavorites()
            scheduleAutoBackup()
        }
    }

    // UI Controls & Filters
    @Published var layoutMode: FeedLayoutMode = .classic
    @Published var selectedKindFilter: MediaKind? = nil
    @Published var selectedSourceID: UUID? = nil // nil = All Websites
    @Published var showBookmarksOnly: Bool = false
    @Published var showFavoritesOnly: Bool = false

    // Crawler Configuration (Broad scan defaults to 12 subsequent pages >= 10, uncensored by default)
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

        // Seed feed with persisted favorites so user immediately sees their saved media.
        if !favoriteItems.isEmpty {
            items = favoriteItems
        }

        if sources.isEmpty {
            // Starter public media-rich websites so the user can test immediately.
            sources = [
                WebsiteSource(rawURLString: "https://commons.wikimedia.org/wiki/Main_Page", displayName: "Wikimedia Commons"),
                WebsiteSource(rawURLString: "https://www.nasa.gov/images/", displayName: "NASA Images")
            ]
        }

        // Mark initialization complete BEFORE enabling auto-backup so startup loads
        // never accidentally overwrite a newer iCloud backup.
        isInitializing = false

        // Auto-restore from linked iCloud Drive folder on launch if enabled.
        if cloudManager.hasLinkedFolder && autoCloudSyncEnabled {
            Task {
                await autoRestoreOnLaunchIfAvailable()
            }
        }
    }

    /// Sources sorted with favorited websites pinned first.
    var sortedSources: [WebsiteSource] {
        sources.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite {
                return lhs.isFavorite && !rhs.isFavorite
            }
            return false
        }
    }

    /// Filtered media items respecting active site, media kind, favorites, and bookmark toggles.
    var filteredItems: [ScrapedMediaItem] {
        items.filter { item in
            if let siteID = selectedSourceID, item.sourceSiteID != siteID {
                return false
            }
            if let kind = selectedKindFilter, item.kind != kind {
                return false
            }
            if showBookmarksOnly && !item.isBookmarked {
                return false
            }
            if showFavoritesOnly && !item.isFavorite {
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

        let existingURLs = Set(items.map { $0.mediaURL.absoluteString })
        var seenInSession = existingURLs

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
                    let favoriteURLs = Set(self.favoriteItems.map { $0.mediaURL.absoluteString })
                    var uniqueToAppend: [ScrapedMediaItem] = []
                    for var item in freshBatch {
                        if seenInSession.insert(item.mediaURL.absoluteString).inserted {
                            if favoriteURLs.contains(item.mediaURL.absoluteString) {
                                item.isFavorite = true
                            }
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
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isBookmarked.toggle()
        if activeLightboxItem?.id == item.id {
            activeLightboxItem = items[idx]
        }
    }

    func toggleFavorite(for item: ScrapedMediaItem) {
        let targetURL = item.mediaURL.absoluteString
        let willBeFavorite: Bool

        if let existingFavIdx = favoriteItems.firstIndex(where: { $0.mediaURL.absoluteString == targetURL }) {
            favoriteItems.remove(at: existingFavIdx)
            willBeFavorite = false
        } else {
            var favorited = item
            favorited.isFavorite = true
            favoriteItems.insert(favorited, at: 0)
            willBeFavorite = true
        }

        // Sync flag across the active feed items & lightbox.
        for idx in items.indices where items[idx].mediaURL.absoluteString == targetURL {
            items[idx].isFavorite = willBeFavorite
        }
        if activeLightboxItem?.mediaURL.absoluteString == targetURL {
            activeLightboxItem?.isFavorite = willBeFavorite
        }

        showToast(willBeFavorite ? "Added to Favorites" : "Removed from Favorites")
    }

    // MARK: iCloud Drive Folder Auto Backup & Restore

    /// Builds a snapshot of the current backup payload.
    func makeCurrentBackupPayload() -> DuoGramBackupPayload {
        DuoGramBackupPayload(
            updatedAt: Date(),
            sources: sources,
            favoriteItems: favoriteItems,
            subsequentPagesPerSite: subsequentPagesPerSite,
            allowCrossDomainCrawl: allowCrossDomainCrawl,
            uncensoredMode: uncensoredMode
        )
    }

    /// Called when the user selects an iCloud Drive folder from the document picker.
    /// Automatically restores if a backup already exists there; otherwise creates the first backup.
    func handleSelectedICloudFolder(_ url: URL) {
        lastCloudError = nil
        isCloudSyncing = true
        Task {
            do {
                let folderName = try await cloudManager.linkFolder(url)
                iCloudFolderName = folderName
                showToast("Linked folder: \(folderName)")

                if let existingBackup = try await cloudManager.readBackup() {
                    applyRestoredBackup(existingBackup)
                    lastCloudError = nil
                    showToast("Auto-restored \(existingBackup.sources.count) sites & \(existingBackup.favoriteItems.count) favorites")
                } else {
                    await performCloudBackupNow(silent: false)
                }
            } catch {
                lastCloudError = error.localizedDescription
                showToast("Folder link failed: \(error.localizedDescription)")
            }
            isCloudSyncing = false
        }
    }

    /// Imports a standalone DuoGram JSON backup file directly.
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
            // Debounce rapid changes by 1.2 seconds before writing to iCloud Drive.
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
            if let backup = try await cloudManager.readBackup() {
                applyRestoredBackup(backup)
                lastCloudError = nil
                showToast("Restored \(backup.sources.count) sites & \(backup.favoriteItems.count) favorites")
            } else {
                lastCloudError = "No DuoGramBackup.json found in this folder yet."
                showToast("No DuoGram backup found in this folder yet.")
            }
        } catch {
            lastCloudError = error.localizedDescription
            showToast("Restore failed: \(error.localizedDescription)")
        }
    }

    private func autoRestoreOnLaunchIfAvailable() async {
        do {
            guard let backup = try await cloudManager.readBackup() else { return }
            let localLastBackup = cloudManager.lastBackupDate ?? .distantPast
            // Auto-restore if the iCloud backup is newer than our last local write or if local favorites are empty.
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
        subsequentPagesPerSite = max(10, backup.subsequentPagesPerSite)
        allowCrossDomainCrawl = backup.allowCrossDomainCrawl
        uncensoredMode = backup.uncensoredMode
        lastCloudBackupDate = backup.updatedAt

        // Merge restored favorites into the live feed without duplicates.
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
    }
}