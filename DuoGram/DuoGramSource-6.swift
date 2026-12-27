// MARK: - 12. Adaptive Masonry & Visual-Only Feed (Instagram Explorer Style)

struct AdaptiveGridFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { geo in
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                hingeArrangementGrid(containerWidth: geo.size.width, isRegularCanvas: horizontalSizeClass == .regular)
            } else {
                masonryGrid(containerWidth: geo.size.width, isRegularCanvas: horizontalSizeClass == .regular)
            }
            #else
            masonryGrid(containerWidth: geo.size.width, isRegularCanvas: horizontalSizeClass == .regular)
            #endif
        }
        .overlay(alignment: .top) {
            CrawlBannerView()
        }
    }

    #if compiler(>=6.2) && !LEGACY_IOS_SDK
    @available(iOS 27.1, *)
    private func hingeArrangementGrid(containerWidth: CGFloat, isRegularCanvas: Bool) -> some View {
        ArrangementView(
            content: {
                masonryGrid(containerWidth: containerWidth, isRegularCanvas: isRegularCanvas)
            },
            arrangement: .primaryLeading
        )
    }
    #endif

    private func masonryGrid(containerWidth: CGFloat, isRegularCanvas: Bool) -> some View {
        ScrollView {
            MasonryLayout(
                items: store.filteredItems,
                containerWidth: containerWidth,
                isRegularCanvas: isRegularCanvas
            ) { item in
                GridTile(item: item)
            }
        }
    }
}

struct VisualOnlyFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                MasonryLayout(
                    items: store.filteredItems,
                    containerWidth: geo.size.width,
                    isRegularCanvas: horizontalSizeClass == .regular
                ) { item in
                    GridTile(item: item)
                }
            }
        }
        .overlay(alignment: .top) {
            CrawlBannerView()
        }
    }
}

/// Pure-Swift masonry engine (no third-party dependency)
struct MasonryLayout<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let containerWidth: CGFloat
    let isRegularCanvas: Bool
    let tile: (Item) -> Tile

    private var columns: Int {
        guard containerWidth > 0 else { return 2 }
        if isRegularCanvas {
            if containerWidth >= 1280 { return 5 }
            if containerWidth >= 980 { return 4 }
            return 3
        } else {
            if containerWidth >= 700 { return 3 }
            return 2
        }
    }

    private var spacing: CGFloat {
        isRegularCanvas ? 2 : 1
    }

    var body: some View {
        let resolvedColumns = max(1, columns)
        let tileWidth = (containerWidth - spacing * CGFloat(resolvedColumns - 1)) / CGFloat(resolvedColumns)

        var buckets: [[Item]] = Array(repeating: [], count: resolvedColumns)
        var heights: [CGFloat] = Array(repeating: 0, count: resolvedColumns)

        for item in items {
            let shortest = heights.enumerated().min(by: { $0.element < $1.element })?.offset ?? 0
            buckets[shortest].append(item)
            heights[shortest] += tileWidth
        }

        HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<resolvedColumns, id: \.self) { col in
                VStack(spacing: spacing) {
                    ForEach(buckets[col]) { item in
                        tile(item)
                    }
                }
                .frame(width: tileWidth, alignment: .top)
            }
        }
        .frame(width: containerWidth, alignment: .top)
    }
}

struct GridTile: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem

    var body: some View {
        GeometryReader { geo in
            let tileSize = geo.size.width
            let fav = store.isFavorite(item)
            let bookmarked = store.isBookmarked(item)

            ZStack(alignment: .topTrailing) {
                MediaThumbnailCanvas(item: item, showVideoOverlay: false)
                    .frame(width: tileSize, height: tileSize)
                    .clipped()

                HStack(spacing: 4) {
                    if fav {
                        Image(systemName: "heart.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.pink)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    if item.kind != .image {
                        Image(systemName: item.kind == .video ? "play.fill" : "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                }
                .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                store.activeLightboxItem = item
            }
            .draggable(item.mediaURL)
            .contextMenu {
                if isRegularCanvas {
                    Button {
                        withAnimation { store.selectedInspectorItem = item }
                    } label: {
                        Label("Open in Split Preview", systemImage: "sidebar.right")
                    }
                }
                Button {
                    store.toggleFavorite(for: item)
                } label: {
                    Label(fav ? "Remove Favorite" : "Add to Favorites", systemImage: fav ? "heart.slash" : "heart")
                }
                Button {
                    store.downloadItem(item)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Button {
                    store.toggleBookmark(for: item)
                } label: {
                    Label(bookmarked ? "Remove Bookmark" : "Bookmark", systemImage: "bookmark")
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var isRegularCanvas: Bool {
        true
    }
}

// MARK: - 13. Universal Media Thumbnail Canvas (image renderer)

struct MediaThumbnailCanvas: View {
    let item: ScrapedMediaItem
    let showVideoOverlay: Bool

    var body: some View {
        ZStack {
            switch item.kind {
            case .video:
                VideoPosterThumbnailView(url: item.mediaURL)
            default:
                CachedImageView(url: item.mediaURL)
            }

            if showVideoOverlay && item.kind != .image {
                Image(systemName: item.kind == .video ? "play.circle.fill" : "sparkles.rectangle.stack")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.5), radius: 6)
            }
        }
    }
}

/// Downsampled async image loader: decodes at display size, never loads
/// multi-megapixel originals into RAM on the Duo's inner display.
struct CachedImageView: View {
    let url: URL
    @State private var image: UIImage?
    @State private var loadFailed: Bool = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.08))

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if loadFailed {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .tint(.secondary)
            }
        }
        .task(id: url) {
            if let decoded = await DownsampleedImageCache.shared.image(for: url) {
                image = decoded
                loadFailed = false
            } else {
                loadFailed = true
            }
        }
    }
}

actor DownsampleedImageCache {
    static let shared = DownsampleedImageCache()

    private let memory = NSCache<NSURL, UIImage>()

    init() {
        memory.countLimit = 140
        memory.totalCostLimit = 220 * 1024 * 1024
    }

    func image(for url: URL, targetPixelSize: CGFloat = 900) async -> UIImage? {
        if let cached = memory.object(forKey: url as NSURL) {
            return cached
        }

        guard let (data, _) = try? await URLSession.shared.data(from: url) else {
            return nil
        }

        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixelSize
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let image = UIImage(cgImage: cgImage)
        memory.setObject(image, forKey: url as NSURL, cost: cgImage.bytesPerRow * cgImage.height)
        return image
    }
}

// MARK: - 14. Item Meta Strip (Dual-Domain Breadcrumb)

struct ItemMetaStrip: View {
    let item: ScrapedMediaItem

    var body: some View {
        HStack(spacing: 8) {
            Text(item.sourceDomain)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)

            Image(systemName: "chevron.right")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)

            Text(item.sourcePageURL.path.isEmpty ? "/" : item.sourcePageURL.path)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
    }
}

// MARK: - 15. Media Lightbox Viewer (Immersive Tab-Top Playback + Tabletop Controls Deck)

struct MediaLightboxViewer: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss
    let item: ScrapedMediaItem

    @State private var isPlaying: Bool = true
    @State private var currentTime: String = "0:00"
    @State private var totalTime: String = "0:00"
    @State private var scrubProgress: Double = 0
    @State private var isReady: Bool = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    Spacer()

                    #if compiler(>=6.2) && !LEGACY_IOS_SDK
                    if #available(iOS 27.1, *) {
                        TabletopControlsDeck()
                    } else {
                        EmptyView()
                    }
                    #else
                    EmptyView()
                    #endif
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Spacer()

                Group {
                    switch item.kind {
                    case .video:
                        #if canImport(MobileVLCKit)
                        UniversalVideoPlayerView(
                            url: item.mediaURL,
                            isPlaying: $isPlaying,
                            currentTime: $currentTime,
                            totalTime: $totalTime,
                            scrubProgress: $scrubProgress,
                            isReady: $isReady
                        )
                        .overlay(alignment: .bottom) {
                            VideoControlOverlay(
                                url: item.mediaURL,
                                isPlaying: $isPlaying,
                                currentTime: $currentTime,
                                totalTime: $totalTime,
                                scrubProgress: $scrubProgress,
                                isReady: $isReady
                            )
                        }
                        #else
                        AVKitFallbackPlayer(url: item.mediaURL)
                        #endif
                    case .gif:
                        AnimatedGIFView(url: item.mediaURL)
                            .aspectRatio(contentMode: .fit)
                    case .image:
                        CachedImageView(url: item.mediaURL)
                            .aspectRatio(contentMode: .fit)
                    }
                }
                .frame(maxWidth: .infinity)

                Spacer()

                VStack(alignment: .leading, spacing: 10) {
                    ItemMetaStrip(item: item)

                    HStack(spacing: 12) {
                        Button {
                            store.toggleFavorite(for: item)
                        } label: {
                            Label(store.isFavorite(item) ? "Favorited" : "Favorite", systemImage: store.isFavorite(item) ? "heart.fill" : "heart")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(.white.opacity(0.14), in: Capsule())
                        }

                        Button {
                            store.downloadItem(item)
                        } label: {
                            Label("Save", systemImage: "square.and.arrow.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(.white, in: Capsule())
                        }

                        Spacer()

                        ShareLink(item: item.mediaURL) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
                .padding(.top, 6)
            }
        }
    }
}

struct AVKitFallbackPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player ?? AVPlayer(url: url))
            .onAppear {
                if player == nil {
                    let p = AVPlayer(url: url)
                    player = p
                    p.play()
                }
            }
    }
}

/// iOS 27.1 vertical floating control deck that hugs the right toolbar edge
#if compiler(>=6.2) && !LEGACY_IOS_SDK
@available(iOS 27.1, *)
struct TabletopControlsDeck: View {
    var body: some View {
        VStack(spacing: 14) {
            Button {
            } label: {
                Image(systemName: "square.and.arrow.down")
            }

            Button {
            } label: {
                Image(systemName: "heart")
            }

            Button {
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .backgroundExtensionEffect()
    }
}
#endif

// MARK: - 16. Sources Manager (Settings Tab: favorite, sync, import/export)

struct SourcesManagerView: View {
    @EnvironmentObject private var store: MediaFeedStore
    @State private var showDocumentPicker: Bool = false
    @State private var showICloudPicker: Bool = false
    @State private var showFileExporter: Bool = false
    @State private var exportedDocument: DuoGramBackupDocument?

    var body: some View {
        List {
            Section("Crawler Settings") {
                Stepper(value: $store.subsequentPagesPerSite, in: 10...40) {
                    HStack {
                        Text("Subsequent Pages")
                        Spacer()
                        Text("\(store.subsequentPagesPerSite)")
                            .foregroundStyle(.secondary)
                            .font(.system(.subheadline, design: .monospaced))
                    }
                }

                Toggle("Allow Cross-Domain Crawl", isOn: $store.allowCrossDomainCrawl)

                Toggle("Uncensored Mode", isOn: $store.uncensoredMode)
            }

            Section("iCloud Folder Auto Backup") {
                if let folderName = store.iCloudFolderName {
                    LabeledContent("Folder", value: folderName)

                    if let lastBackup = store.lastCloudBackupDate {
                        LabeledContent("Last Backup", value: lastBackup.formatted(date: .abbreviated, time: .shortened))
                    }

                    Toggle("Auto Sync", isOn: $store.autoCloudSyncEnabled)

                    Button {
                        Task {
                            await store.performCloudBackupNow(silent: false)
                        }
                    } label: {
                        if store.isCloudSyncing {
                            HStack {
                                Text("Backing Up…")
                                Spacer()
                                ProgressView()
                            }
                        } else {
                            Label("Back Up Now", systemImage: "icloud.and.arrow.up")
                        }
                    }

                    Button {
                        Task {
                            await store.restoreFromICloudFolderNow()
                        }
                    } label: {
                        Label("Restore From iCloud", systemImage: "icloud.and.arrow.down")
                    }

                    Button(role: .destructive) {
                        store.disconnectICloudFolder()
                    } label: {
                        Label("Disconnect Folder", systemImage: "icloud.slash")
                    }
                } else {
                    Button {
                        showICloudPicker = true
                    } label: {
                        if store.isCloudSyncing {
                            HStack {
                                Text("Linking Folder…")
                                Spacer()
                                ProgressView()
                            }
                        } else {
                            Label("Choose iCloud Folder", systemImage: "folder.badge.plus")
                        }
                    }
                }

                if let error = store.lastCloudError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Manual Import / Export") {
                Button {
                    exportedDocument = DuoGramBackupDocument(payload: store.makeCurrentBackupPayload())
                    showFileExporter = true
                } label: {
                    Label("Export Backup (.json)", systemImage: "square.and.arrow.up")
                }

                Button {
                    showDocumentPicker = true
                } label: {
                    Label("Import Backup (.json)", systemImage: "square.and.arrow.down")
                }
            }

            Section("Websites (\(store.sources.count))") {
                ForEach(store.sortedSources) { source in
                    SourceRow(source: source)
                }
                .onDelete { offsets in
                    for offset in offsets {
                        if offset < store.sortedSources.count {
                            store.removeSource(store.sortedSources[offset])
                        }
                    }
                }
            }
        }
        .navigationTitle("Websites & Backup")
        .fileImporter(
            isPresented: $showDocumentPicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.importBackupFile(from: url)
            }
        }
        .fileImporter(
            isPresented: $showICloudPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.handleSelectedICloudFolder(url)
            }
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportedDocument,
            contentType: .json,
            defaultFilename: "DuoGramBackup"
        ) { _ in }
    }
}

struct SourceRow: View {
    @EnvironmentObject private var store: MediaFeedStore
    let source: WebsiteSource
    @State private var confirmDelete: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(source.isEnabled ? Color.green.opacity(0.85) : Color.gray.opacity(0.4))
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                Text(source.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)

                Text(source.rawURLString)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    if let last = source.lastScannedDate {
                        Text(last, style: .relative)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    Text("\(source.mediaFoundCount) items")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                if let error = source.lastError {
                    Text(error)
                        .font(.system(size: 9))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            Spacer()

            Button {
                store.toggleFavoriteSource(source)
            } label: {
                Image(systemName: source.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(source.isFavorite ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)

            Menu {
                Button {
                    store.scanSingleSource(source)
                } label: {
                    Label("Scan Now", systemImage: "antenna.radiowaves.left.and.right")
                }

                Button {
                    store.toggleSourceEnabled(source)
                } label: {
                    Label(source.isEnabled ? "Disable" : "Enable", systemImage: source.isEnabled ? "pause.circle" : "play.circle")
                }

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
        .alert("Remove \(source.displayName)?", isPresented: $confirmDelete) {
            Button("Remove", role: .destructive) {
                store.removeSource(source)
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - 17. Add Website Sheet

struct AddWebsiteSheet: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlString: String = ""
    @State private var customName: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Website URL") {
                    TextField("example.com", text: $urlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Optional custom name", text: $customName)
                }

                Section {
                    Button {
                        store.addWebsite(urlString: urlString, customName: customName)
                        dismiss()
                    } label: {
                        Text("Add & Scan Now")
                            .frame(maxWidth: .infinity)
                            .font(.headline)
                    }
                    .disabled(urlString.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section("How crawling works") {
                    Text("DuoGram scans the homepage plus up to \(store.subsequentPagesPerSite) subsequent pages. PieFed, Lemmy and Reddit communities use their native JSON APIs; other sites are parsed from HTML, with a headless WebView fallback for JavaScript galleries.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Website")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Centered empty-state with a prominent Add Website CTA.
struct EmptyFeedPlaceholder: View {
    @EnvironmentObject private var store: MediaFeedStore
    @State private var showAddSheet: Bool = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.stack")
                .font(.system(size: 44))
                .foregroundStyle(.quaternary)

            Text("No media yet")
                .font(.title3.weight(.semibold))

            Text("Scan your favorite websites to fill your feed.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button {
                showAddSheet = true
            } label: {
                Label("Add Website", systemImage: "plus")
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)

            HStack(spacing: 12) {
                Button("Scan Websites") {
                    store.scanAllEnabledSources()
                }
                .buttonStyle(.borderedProminent)

                Button("Add Website") {
                    showAddWebsiteSheet = true
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAddSheet) {
            AddWebsiteSheet()
                .environmentObject(store)
        }
    }
}
