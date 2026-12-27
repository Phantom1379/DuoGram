// MARK: - 4. Media Downloader (Photos Library + Files Fallback)

enum DownloadResultMessage: Equatable {
    case savedToPhotos
    case savedToFiles(URL)
    case failed(String)
}

/// Downloads images, GIFs, and videos to the iOS Photos Library—or falls back
/// to the app's Documents/DuoGramDownloads folder for exotic VLCKit formats (MKV, WebM, AVI).
final class MediaDownloadService {
    static let shared = MediaDownloadService()

    func download(_ item: ScrapedMediaItem) async -> DownloadResultMessage {
        do {
            let (tempLocalURL, response) = try await URLSession.shared.download(from: item.mediaURL)
            let suggestedName = response.suggestedFilename ?? "duogram_\(item.id.uuidString.prefix(8)).\(item.fileExtension.isEmpty ? "dat" : item.fileExtension)"

            // Copy to a stable file path with the proper extension.
            let downloadsDir = try ensureDownloadsDirectory()
            let destinationURL = downloadsDir.appendingPathComponent(suggestedName)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempLocalURL, to: destinationURL)

            // Photos supports standard images, GIFs, and MP4/MOV videos.
            let photosCompatibleVideoExts: Set<String> = ["mp4", "mov", "m4v"]
            let canSaveToPhotos = (item.kind != .video) || photosCompatibleVideoExts.contains(item.fileExtension)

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
                    return .savedToPhotos
                }
            }

            // For MKV/WebM/AVI or if Photos permission was declined, keep in Files.
            return .savedToFiles(destinationURL)
        } catch {
            return .failed(error.localizedDescription)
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

// MARK: - 4b. iCloud Drive Folder Auto Backup & Restore Service

/// Actor that persists a security-scoped bookmark to a user-selected iCloud Drive folder
/// and performs all NSFileCoordinator I/O strictly off the MainActor to prevent iOS deadlocks
/// and properly trigger downloads of evicted `.icloud` placeholder files.
actor ICloudFolderBackupManager {
    static let shared = ICloudFolderBackupManager()

    private let bookmarkKey = "duogram_icloud_folder_bookmark_v1"
    private let folderNameKey = "duogram_icloud_folder_name_v1"
    private let lastBackupKey = "duogram_icloud_last_backup_v1"
    private let backupFileName = "DuoGramBackup.json"

    // Keeps the active security-scoped URL in memory for the current session even if
    // a provider restricts persistent bookmark creation.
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

    /// Saves a persistent security-scoped bookmark for the selected iCloud Drive folder.
    func linkFolder(_ folderURL: URL) throws -> String {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        activeSessionFolderURL = folderURL

        // On iOS, `.minimalBookmark` is the most reliable option for iCloud Drive folders.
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

    /// Clears the linked iCloud Drive folder bookmark.
    func disconnectFolder() {
        activeSessionFolderURL = nil
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
        UserDefaults.standard.removeObject(forKey: lastBackupKey)
    }

    /// Resolves the stored security-scoped bookmark back to an accessible folder URL.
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

    /// Writes `DuoGramBackup.json` atomically into the linked iCloud Drive folder off the main thread.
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

    /// Reads and decodes `DuoGramBackup.json` from the linked iCloud Drive folder.
    /// Automatically triggers download if the file is evicted in iCloud Drive.
    func readBackup() throws -> DuoGramBackupPayload? {
        let folderURL = try resolveLinkedFolder()
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }

        let targetURL = folderURL.appendingPathComponent(backupFileName)

        // Trigger iCloud download if the file exists only as an evicted `.icloud` placeholder.
        try? FileManager.default.startDownloadingUbiquitousItem(at: targetURL)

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
            // Treat "file does not exist yet" as nil rather than a hard failure.
            if nsErr.domain == NSCocoaErrorDomain &&
                (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError) {
                return nil
            }
            if nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOENT) {
                return nil
            }
            throw err
        }
        return readResult
    }
}