// MARK: - 12. Feed Mode 2: Adaptive Instagram Grid View

struct AdaptiveGridFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerWidth: CGFloat
    var isRegularCanvas: Bool = false

    private var columnCount: Int {
        if isRegularCanvas && containerWidth >= 680 { return 5 }
        if isRegularCanvas || containerWidth >= 500 { return 4 }
        return 3
    }

    var body: some View {
        let spacing: CGFloat = 2
        let tileSize = (containerWidth - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount)
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)

        LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(items) { item in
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
        }
    }
}

// MARK: - 13. Feed Mode 3: Pure Visual Feed (Zero Text)

struct PureVisualFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerSize: CGSize
    let isRegularCanvas: Bool
    let isWiderThanTall: Bool

    var body: some View {
        let columnsCount = (isRegularCanvas && containerSize.width >= 720) ? 3 : ((isRegularCanvas || isWiderThanTall) ? 2 : 1)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: columnsCount)
        let itemHeight: CGFloat = columnsCount >= 2
            ? min(containerSize.height * 0.48, 340)
            : min(containerSize.width * 1.15, containerSize.height * 0.72)

        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(items) { item in
                let fav = store.isFavorite(item)

                MediaThumbnailCanvas(
                    item: item,
                    showVideoOverlay: false,
                    preferFit: isWiderThanTall && columnsCount == 1
                )
                .frame(maxWidth: .infinity)
                .frame(height: itemHeight)
                .clipped()
                .modifier(DuoBackgroundExtensionModifier())
                .contentShape(Rectangle())
                .onTapGesture {
                    store.activeLightboxItem = item
                }
                .draggable(item.mediaURL)
                .contextMenu {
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
                }
            }
        }
    }
}

// MARK: - 14. Reusable Media Thumbnail Renderer

struct MediaThumbnailCanvas: View {
    let item: ScrapedMediaItem
    let showVideoOverlay: Bool
    var preferFit: Bool = false

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)

            switch item.kind {
            case .image:
                AsyncImage(url: item.mediaURL) { phase in
                    switch phase {
                    case .success(let image):
                        if preferFit {
                            image
                                .resizable()
                                .scaledToFit()
                        } else {
                            image
                                .resizable()
                                .scaledToFill()
                        }
                    case .failure:
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    default:
                        ProgressView()
                    }
                }

            case .gif:
                AnimatedGIFView(url: item.mediaURL, contentMode: preferFit ? .scaleAspectFit : .scaleAspectFill)

            case .video:
                VideoPosterThumbnailView(
                    url: item.mediaURL,
                    showVideoOverlay: showVideoOverlay,
                    fileExtension: item.fileExtension
                )
            }
        }
    }
}

// MARK: - 15. Full-Screen Lightbox & iPhone Duo Fold-Aware VLCKit Player

struct MediaLightboxViewer: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss

    let item: ScrapedMediaItem

    @StateObject private var videoController = UniversalVideoController()
    @State private var zoomScale: CGFloat = 1.0
    @State private var manualTabletopOverride: Bool = false

    var body: some View {
        let fav = store.isFavorite(item)

        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    Color.black.ignoresSafeArea()

                    if item.kind == .video {
                        foldAwareVideoPlayer(containerSize: geo.size)
                    } else if item.kind == .gif {
                        AnimatedGIFView(url: item.mediaURL, contentMode: .scaleAspectFit, maxPixelSize: 1080)
                            .modifier(DuoBackgroundExtensionModifier())
                            .scaleEffect(zoomScale)
                            .gesture(pinchGesture)
                    } else {
                        AsyncImage(url: item.mediaURL) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .modifier(DuoBackgroundExtensionModifier())
                                    .scaleEffect(zoomScale)
                                    .gesture(pinchGesture)
                            } else {
                                ProgressView().tint(.white)
                            }
                        }
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        videoController.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white)
                    }
                }
                .duoVerticalPreferred(highPriority: true)

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.toggleFavorite(for: item)
                    } label: {
                        Image(systemName: fav ? "heart.fill" : "heart")
                            .foregroundStyle(fav ? .pink : .white)
                    }
                }
                .duoVerticalPreferred(highPriority: true)

                if item.kind == .video {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            withAnimation(.spring()) {
                                manualTabletopOverride.toggle()
                            }
                        } label: {
                            Image(systemName: manualTabletopOverride ? "rectangle.split.1x2.fill" : "rectangle.split.1x2")
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Toggle Tabletop Split Deck")
                    }
                    .duoVerticalPreferred()
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.downloadItem(item)
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.white)
                    }
                }
                .duoVerticalPreferred(highPriority: true)

                ToolbarItem(placement: .secondaryAction) {
                    ShareLink(item: item.mediaURL) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.white)
                    }
                }
                .duoVerticalPreferred()
            }
            .onAppear {
                if item.kind == .video {
                    videoController.load(url: item.mediaURL, autoPlay: true)
                }
            }
            .onDisappear {
                videoController.stop()
            }
        }
    }

    @ViewBuilder
    private func foldAwareVideoPlayer(containerSize: CGSize) -> some View {
        if manualTabletopOverride {
            VStack(spacing: 0) {
                VLCVideoSurface(controller: videoController)
                    .frame(height: containerSize.height * 0.52)

                Divider().background(Color.white.opacity(0.2))

                TabletopControlsDeck(controller: videoController, item: item)
                    .frame(maxHeight: .infinity)
            }
        } else {
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                ArrangementView {
                    VideoOverlayControls(controller: videoController)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } secondary: {
                    VLCVideoSurface(controller: videoController)
                        .modifier(DuoBackgroundExtensionModifier())
                        .ignoresSafeArea()
                }
                .arrangementViewStyle(.overlay)
            } else {
                ZStack(alignment: .bottom) {
                    VLCVideoSurface(controller: videoController)
                        .ignoresSafeArea()

                    VideoOverlayControls(controller: videoController)
                        .padding()
                }
            }
            #else
            ZStack(alignment: .bottom) {
                VLCVideoSurface(controller: videoController)
                    .ignoresSafeArea()

                VideoOverlayControls(controller: videoController)
                    .padding()
            }
            #endif
        }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                zoomScale = min(max(value, 1.0), 4.0)
            }
            .onEnded { _ in
                if zoomScale < 1.1 {
                    withAnimation { zoomScale = 1.0 }
                }
            }
    }
}

struct VideoOverlayControls: View {
    @ObservedObject var controller: UniversalVideoController

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(controller.isUsingVLCKit ? "VLCKit Engine" : "AVKit Fallback")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                Spacer()
                Text("\(controller.currentTimeText) / \(controller.durationText)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }

            Slider(
                value: Binding(
                    get: { controller.progress },
                    set: { controller.seek(to: $0) }
                ),
                in: 0...1
            )
            .tint(.orange)

            HStack(spacing: 28) {
                Button {
                    controller.seek(to: max(0, controller.progress - 0.05))
                } label: {
                    Image(systemName: "gobackward.10").font(.title3)
                }

                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                }

                Button {
                    controller.seek(to: min(1, controller.progress + 0.05))
                } label: {
                    Image(systemName: "goforward.10").font(.title3)
                }

                Button {
                    controller.toggleMute()
                } label: {
                    Image(systemName: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.title3)
                }
            }
            .foregroundStyle(.white)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct TabletopControlsDeck: View {
    @ObservedObject var controller: UniversalVideoController
    let item: ScrapedMediaItem

    var body: some View {
        VStack(spacing: 18) {
            Text("iPhone Duo Tabletop Deck")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.top, 12)

            Text(item.mediaURL.lastPathComponent)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal)

            VideoOverlayControls(controller: controller)
                .padding(.horizontal)

            Spacer()
        }
        .background(Color(white: 0.08))
    }
}

// MARK: - 16. Websites & Broad Crawl Manager (Direct UIKit iCloud Folder Picker)

struct SourcesManagerView: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddSheet: Bool
    @State private var showBackupExporter: Bool = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: $store.uncensoredMode) {
                    VStack(alignment: .leading) {
                        Text("Uncensored Mode")
                            .font(.subheadline.weight(.medium))
                        Text("No content filters, SafeSearch blocks, or domain restrictions")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(
                    value: $store.subsequentPagesPerSite,
                    in: 10...50,
                    step: 2
                ) {
                    VStack(alignment: .leading) {
                        Text("Subsequent Pages: \(store.subsequentPagesPerSite)")
                            .font(.subheadline.weight(.medium))
                        Text("Automatically opens at least 10 linked pages per URL")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $store.allowCrossDomainCrawl) {
                    VStack(alignment: .leading) {
                        Text("Cross-Domain Discovery")
                            .font(.subheadline.weight(.medium))
                        Text("Follow links to external websites during broad scan")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Broad Scan & Uncensored Settings")
            }

            Section {
                Button {
                    NativeDocumentPickerPresenter.shared.pickFolder(
                        onPicked: { folderURL in
                            store.handleSelectedICloudFolder(folderURL)
                        },
                        onFailure: { errorMessage in
                            store.lastCloudError = errorMessage
                            store.showToast(errorMessage)
                        }
                    )
                } label: {
                    HStack {
                        Label(
                            store.iCloudFolderName == nil ? "Choose iCloud Folder" : "Folder: \(store.iCloudFolderName!)",
                            systemImage: "icloud.and.arrow.up"
                        )
                        Spacer()
                        if store.isCloudSyncing {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(store.iCloudFolderName == nil ? "Select" : "Change")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if store.iCloudFolderName != nil {
                    Toggle("Auto Backup & Restore", isOn: $store.autoCloudSyncEnabled)

                    if let lastDate = store.lastCloudBackupDate {
                        HStack {
                            Text("Last Synced")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(lastDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            Task { await store.performCloudBackupNow(silent: false) }
                        } label: {
                            Label("Backup Now", systemImage: "arrow.up.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Task { await store.restoreFromICloudFolderNow() }
                        } label: {
                            Label("Restore", systemImage: "arrow.down.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(role: .destructive) {
                        store.disconnectICloudFolder()
                    } label: {
                        Label("Disconnect iCloud Folder", systemImage: "icloud.slash")
                    }
                }

                if let err = store.lastCloudError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack(spacing: 12) {
                    Button {
                        showBackupExporter = true
                    } label: {
                        Label("Export JSON", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        NativeDocumentPickerPresenter.shared.pickJSONFile(
                            onPicked: { fileURL in
                                store.importBackupFile(from: fileURL)
                            },
                            onFailure: { errorMessage in
                                store.lastCloudError = errorMessage
                                store.showToast(errorMessage)
                            }
                        )
                    } label: {
                        Label("Import JSON", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            } header: {
                Text("iCloud Auto Backup & Restore")
            } footer: {
                Text("Once you choose an iCloud Drive folder, DuoGram automatically backs up your websites, favorites, bookmarks, and settings to DuoGramBackup.json off the main thread and safely downloads & restores it on launch.")
            }

            Section {
                ForEach(store.sortedSources) { source in
                    HStack(spacing: 12) {
                        Button {
                            store.toggleSourceEnabled(source)
                        } label: {
                            Image(systemName: source.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(source.isEnabled ? .green : .secondary)
                                .font(.title3)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if source.isFavorite {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                }
                                Text(source.displayName)
                                    .font(.headline)
                            }
                            Text(source.rawURLString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if source.pagesScannedCount > 0 {
                                Text("Scanned \(source.pagesScannedCount) pages • \(source.mediaFoundCount) media")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                            if let err = source.lastError {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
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

                        Button {
                            store.scanSingleSource(source)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.removeSource(source)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            store.toggleFavoriteSource(source)
                        } label: {
                            Label(source.isFavorite ? "Unfavorite" : "Favorite", systemImage: "star.fill")
                        }
                        .tint(.yellow)
                    }
                }
            } header: {
                Text("Websites (\(store.sources.count))")
            }
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: DuoGramBackupDocument(payload: store.makeCurrentBackupPayload()),
            contentType: .json,
            defaultFilename: "DuoGramBackup"
        ) { result in
            switch result {
            case .success:
                store.showToast("Exported DuoGramBackup.json")
            case .failure(let error):
                store.lastCloudError = error.localizedDescription
                store.showToast("Export failed: \(error.localizedDescription)")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Website", systemImage: "plus")
                }
            }
            .duoVerticalPreferred(highPriority: true)
        }
    }
}

/// Presents UIDocumentPickerViewController directly on the active UIWindow's top
/// UIViewController with explicit error reporting if presentation is blocked.
@MainActor
final class NativeDocumentPickerPresenter: NSObject, UIDocumentPickerDelegate {
    static let shared = NativeDocumentPickerPresenter()

    private var onPicked: ((URL) -> Void)?
    private var onCancel: (() -> Void)?

    func pickFolder(
        onPicked: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void = {},
        onFailure: @escaping (String) -> Void = { _ in }
    ) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        present(picker, onPicked: onPicked, onCancel: onCancel, onFailure: onFailure)
    }

    func pickJSONFile(
        onPicked: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void = {},
        onFailure: @escaping (String) -> Void = { _ in }
    ) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, onPicked: onPicked, onCancel: onCancel, onFailure: onFailure)
    }

    private func present(
        _ picker: UIDocumentPickerViewController,
        onPicked: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        guard let topVC = Self.topViewController(), !topVC.isBeingPresented, !topVC.isBeingDismissed else {
            onFailure("Unable to open folder picker right now. Please try again.")
            return
        }
        self.onPicked = onPicked
        self.onCancel = onCancel
        topVC.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let callback = onPicked
        onPicked = nil
        onCancel = nil
        if let url = urls.first {
            callback?(url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let callback = onCancel
        onPicked = nil
        onCancel = nil
        callback?()
    }

    private static func topViewController() -> UIViewController? {
        let allScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScenes = allScenes.filter { $0.activationState == .foregroundActive }
        let windows = (activeScenes.isEmpty ? allScenes : activeScenes).flatMap { $0.windows }
        let keyWindow = windows.first(where: { $0.isKeyWindow }) ?? windows.first

        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - 17. Add Website Sheet & Saved View

struct AddWebsiteSheet: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlInput: String = ""
    @State private var nameInput: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Website URL") {
                    TextField("https://example.com", text: $urlInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Custom Label (Optional)", text: $nameInput)
                }

                Section {
                    Label(
                        "DuoGram will automatically open this URL and scan at least \(store.subsequentPagesPerSite) subsequent linked pages to populate your feed.",
                        systemImage: "sparkles"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Website")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add & Scan") {
                        store.addWebsite(urlString: urlInput, customName: nameInput)
                        dismiss()
                    }
                    .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct SavedMediaView: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedSegment: Int = 0

    private var displayedItems: [ScrapedMediaItem] {
        if selectedSegment == 0 {
            return store.favoriteItems
        }
        return store.bookmarkedItems
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Picker("Collection", selection: $selectedSegment) {
                    Text("Favorites (\(store.favoriteItems.count))").tag(0)
                    Text("Bookmarks (\(store.bookmarkedItems.count))").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if displayedItems.isEmpty {
                    ContentUnavailableView(
                        selectedSegment == 0 ? "No Favorites Yet" : "No Bookmarks",
                        systemImage: selectedSegment == 0 ? "heart" : "bookmark",
                        description: Text(
                            selectedSegment == 0
                            ? "Tap the heart on any image, GIF, or video to save it to your persistent Favorites and sync it to iCloud."
                            : "Bookmark items from your feed to keep them saved and synced to iCloud."
                        )
                    )
                } else {
                    ScrollView {
                        AdaptiveGridFeed(
                            items: displayedItems,
                            containerWidth: geo.size.width,
                            isRegularCanvas: horizontalSizeClass == .regular
                        )
                    }
                }
            }
        }
        .navigationTitle("Favorites")
    }
}

struct EmptyFeedPlaceholder: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        ContentUnavailableView {
            Label("Your Feed is Empty", systemImage: "photo.stack")
        } description: {
            Text("Scan your websites to pull images, animated GIFs, and videos across 10+ linked pages per site.")
        } actions: {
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
    }
}

// Rebuild trigger 2026-12-27T14:10Z (prior run was cancelled before compiling)
