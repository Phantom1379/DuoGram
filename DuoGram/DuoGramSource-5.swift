// MARK: - 8. Root Adaptive Container (iPhone Duo Native Optimization)

/// Optimized natively for iPhone Duo (iOS 27.1+):
/// - Uses a single persistent `TabView` with `.tabViewStyle(.sidebarAdaptable)` so tabs
///   automatically integrate into the iPhone Duo's right-edge vertical bar when folded
///   and expand cleanly into a sidebar when unfolded—preserving scroll & crawl state.
/// - Respects asymmetric safe areas (84 pt trailing vertical bar inset) automatically.
/// - Applies `.toolbarVerticalCompressionBehavior(.prefersTabBar)` on iOS 27.1+.
struct RootAdaptiveContainer: View {
    @EnvironmentObject private var store: MediaFeedStore

    @State private var selectedTab: Int = 0
    @State private var showAddWebsiteSheet: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            adaptiveTabShell
                .modifier(DuoVerticalToolbarCompressionModifier())

            // Floating Toast Banner (automatically respects iPhone Duo safe areas)
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .shadow(radius: 10)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showAddWebsiteSheet) {
            AddWebsiteSheet()
                .environmentObject(store)
        }
        .fullScreenCover(item: $store.activeLightboxItem) { item in
            MediaLightboxViewer(item: item)
                .environmentObject(store)
        }
    }

    @ViewBuilder
    private var adaptiveTabShell: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab) {
                Tab("Feed", systemImage: "house.fill", value: 0) {
                    NavigationStack {
                        MainFeedScreen(showAddWebsiteSheet: $showAddWebsiteSheet)
                    }
                }

                Tab("Sources", systemImage: "globe", value: 1) {
                    NavigationStack {
                        SourcesManagerView(showAddSheet: $showAddWebsiteSheet)
                            .navigationTitle("Websites")
                    }
                }

                Tab("Favorites", systemImage: "heart.fill", value: 2) {
                    NavigationStack {
                        SavedMediaView()
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    MainFeedScreen(showAddWebsiteSheet: $showAddWebsiteSheet)
                }
                .tabItem { Label("Feed", systemImage: "house.fill") }
                .tag(0)

                NavigationStack {
                    SourcesManagerView(showAddSheet: $showAddWebsiteSheet)
                        .navigationTitle("Websites")
                }
                .tabItem { Label("Sources", systemImage: "globe") }
                .tag(1)

                NavigationStack {
                    SavedMediaView()
                }
                .tabItem { Label("Favorites", systemImage: "heart.fill") }
                .tag(2)
            }
        }
    }
}

/// Applies iOS 27.1 iPhone Duo vertical toolbar preferences when running on iOS 27.1+.
struct DuoVerticalToolbarCompressionModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if swift(>=6.2)
        if #available(iOS 27.1, *) {
            content.toolbarVerticalCompressionBehavior(.prefersTabBar)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Allows compact custom toolbar items to join the iPhone Duo's right-edge vertical bar.
extension ToolbarItem {
    @ToolbarContentBuilder
    func duoVerticalPreferred() -> some ToolbarContent {
        #if swift(>=6.2)
        if #available(iOS 27.1, *) {
            self.axisBehavior(.verticalPreferred)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

// MARK: - 9. Main Instagram-Style Feed Screen

struct MainFeedScreen: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        GeometryReader { geo in
            // Per Apple's iPhone Duo guidelines, base layout geometry on actual available
            // width & aspect ratio rather than assuming device idiom or static size classes.
            let isExpandedCanvas = geo.size.width >= 540
            let isWiderThanTall = geo.size.width > geo.size.height

            VStack(spacing: 0) {
                // Live Crawl Progress Bar
                if store.crawlProgress.isScanning {
                    CrawlStatusBanner()
                }

                // Compact Feed Mode Switcher + Media Type Filter
                FeedControlBar()

                // Main Content Area
                if store.filteredItems.isEmpty {
                    EmptyFeedPlaceholder(showAddWebsiteSheet: $showAddWebsiteSheet)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            // Instagram "Stories" Style Website Filter Strip
                            // Hidden in Visual-Only mode for pure zero-text immersion.
                            if store.layoutMode != .visualOnly {
                                WebsiteStoriesStrip(showAddWebsiteSheet: $showAddWebsiteSheet)
                                    .padding(.vertical, 8)
                                Divider()
                            }

                            switch store.layoutMode {
                            case .classic:
                                ClassicInstagramFeed(
                                    items: store.filteredItems,
                                    containerSize: geo.size,
                                    isExpandedCanvas: isExpandedCanvas
                                )
                            case .grid:
                                AdaptiveGridFeed(
                                    items: store.filteredItems,
                                    containerWidth: geo.size.width
                                )
                            case .visualOnly:
                                PureVisualFeed(
                                    items: store.filteredItems,
                                    containerSize: geo.size,
                                    isWiderThanTall: isWiderThanTall
                                )
                            }
                        }
                    }
                    .refreshable {
                        store.scanAllEnabledSources()
                    }
                }
            }
            .navigationTitle(store.layoutMode == .visualOnly ? "" : "DuoGram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.layoutMode != .visualOnly {
                        HStack(spacing: 6) {
                            Image(systemName: "camera.aperture")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [.purple, .pink, .orange],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            Text("DuoGram")
                                .font(.headline.weight(.bold))
                        }
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddWebsiteSheet = true
                    } label: {
                        Label("Add Website", systemImage: "plus.app")
                    }
                }
                .duoVerticalPreferred()

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if store.crawlProgress.isScanning {
                            store.cancelCrawl()
                        } else {
                            store.scanAllEnabledSources()
                        }
                    } label: {
                        Label(
                            store.crawlProgress.isScanning ? "Stop Scan" : "Scan Websites",
                            systemImage: store.crawlProgress.isScanning ? "stop.circle.fill" : "arrow.clockwise.circle"
                        )
                        .foregroundStyle(store.crawlProgress.isScanning ? .red : .primary)
                    }
                }
                .duoVerticalPreferred()
            }
        }
    }
}

// MARK: - 10. Feed Controls & Stories Strip

struct FeedControlBar: View {
    @EnvironmentObject private var store: MediaFeedStore

    var body: some View {
        HStack(spacing: 10) {
            // 3 Feed Layout Modes: Classic Insta | Grid | Zero-Text Visual
            Picker("Layout", selection: $store.layoutMode) {
                ForEach(FeedLayoutMode.allCases) { mode in
                    Image(systemName: mode.systemIcon)
                        .tag(mode)
                        .accessibilityLabel(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190)

            Spacer()

            // Favorites Quick Toggle
            Button {
                store.showFavoritesOnly.toggle()
            } label: {
                Image(systemName: store.showFavoritesOnly ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(store.showFavoritesOnly ? .pink : .primary)
                    .padding(7)
                    .background(Color(.secondarySystemBackground), in: Circle())
            }
            .accessibilityLabel("Filter Favorites")

            // Media Type Quick Filter
            Menu {
                Button("All Media") { store.selectedKindFilter = nil }
                ForEach(MediaKind.allCases) { kind in
                    Button {
                        store.selectedKindFilter = kind
                    } label: {
                        Label(kind.rawValue + "s", systemImage: kind.systemIcon)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.selectedKindFilter?.systemIcon ?? "line.3.horizontal.decrease.circle")
                    Text(store.selectedKindFilter?.rawValue ?? "All")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }
}

/// Horizontal Instagram "Stories" bar showing each added website.
struct WebsiteStoriesStrip: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                // "All Sites" ring
                StoryCircleItem(
                    title: "All",
                    initials: "ALL",
                    isSelected: store.selectedSourceID == nil,
                    gradientColors: [.purple, .pink, .orange]
                ) {
                    store.selectedSourceID = nil
                }
                // Each added website (Favorites pinned first)
                ForEach(store.sortedSources) { source in
                    StoryCircleItem(
                        title: source.displayName,
                        initials: String(source.displayName.prefix(2)).uppercased(),
                        isSelected: store.selectedSourceID == source.id,
                        isFavorite: source.isFavorite,
                        gradientColors: source.isEnabled ? [.pink, .orange, .yellow] : [.gray, .secondary]
                    ) {
                        store.selectedSourceID = (store.selectedSourceID == source.id) ? nil : source.id
                    }
                }

                // Quick "+ Add" ring
                Button {
                    showAddWebsiteSheet = true
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [4]))
                                .foregroundStyle(.secondary)
                                .frame(width: 60, height: 60)
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                        }
                        Text("Add Site")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
        }
    }
}

struct StoryCircleItem: View {
    let title: String
    let initials: String
    let isSelected: Bool
    var isFavorite: Bool = false
    let gradientColors: [Color]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .bottomTrailing) {
                    ZStack {
                        Circle()
                            .strokeBorder(
                                LinearGradient(colors: gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: isSelected ? 3.5 : 2
                            )
                            .frame(width: 62, height: 62)

                        Circle()
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground))
                            .frame(width: 54, height: 54)

                        Text(initials)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                    }

                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .padding(3)
                            .background(.black.opacity(0.75), in: Circle())
                    }
                }

                Text(title)
                    .font(.caption2.weight(isSelected ? .bold : .regular))
                    .lineLimit(1)
                    .frame(width: 66)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

struct CrawlStatusBanner: View {
    @EnvironmentObject private var store: MediaFeedStore

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Scanning \(store.crawlProgress.activeDomain)…")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("Page \(store.crawlProgress.pagesVisited)/\(store.crawlProgress.targetPagesPerSite + 1) • \(store.crawlProgress.mediaDiscovered) media found")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop") {
                store.cancelCrawl()
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.red)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }
}

// MARK: - 11. Feed Mode 1: Classic Instagram Scrolling Feed

struct ClassicInstagramFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerSize: CGSize
    let isExpandedCanvas: Bool

    var body: some View {
        // On iPhone Duo's 7.6" unfolded inner display (1.41:1), switch to a balanced 2-column
        // magazine feed when wide enough, keeping cards cleanly away from the center fold crease.
        let useTwoColumns = containerSize.width >= 680
        let cardWidth: CGFloat = useTwoColumns
            ? (containerSize.width - 56) / 2
            : (isExpandedCanvas ? min(containerSize.width - 32, 560) : containerSize.width)
        let mediaHeight = min(cardWidth * 1.0, containerSize.height * 0.62)

        if useTwoColumns {
            // 24 pt center gap respects the iPhone Duo's 40 pt fold division region cleanly.
            let columns = [
                GridItem(.flexible(), spacing: 24),
                GridItem(.flexible(), spacing: 24)
            ]
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(items) { item in
                    ClassicInstagramCard(
                        item: item,
                        mediaHeight: mediaHeight,
                        preferFitOnWide: true
                    )
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        } else {
            LazyVStack(spacing: 20) {
                ForEach(items) { item in
                    ClassicInstagramCard(
                        item: item,
                        mediaHeight: mediaHeight,
                        preferFitOnWide: isExpandedCanvas
                    )
                    .frame(maxWidth: cardWidth)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: isExpandedCanvas ? 16 : 0))
                    .shadow(color: isExpandedCanvas ? .black.opacity(0.08) : .clear, radius: 8, y: 4)
                }
            }
            .padding(.vertical, isExpandedCanvas ? 16 : 0)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ClassicInstagramCard: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem
    let mediaHeight: CGFloat
    var preferFitOnWide: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Card Header (Domain Avatar + Title + Media Badge)
            HStack(spacing: 10) {
                Circle()
                    .fill(
                        LinearGradient(colors: [.purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .frame(width: 34, height: 34)
                    .overlay(
                        Text(String(item.sourceDomain.prefix(1)).uppercased())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.sourceDomain)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(item.pageTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Label(item.kind.rawValue, systemImage: item.kind.systemIcon)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.secondarySystemBackground), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Main Media Canvas (Tap to open full-screen Lightbox / VLCKit)
            // Supports iOS 27 Split View Drag & Drop on iPhone Duo
            MediaThumbnailCanvas(
                item: item,
                showVideoOverlay: true,
                preferFit: preferFitOnWide
            )
                .frame(maxWidth: .infinity)
                .frame(height: mediaHeight)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture {
                    store.activeLightboxItem = item
                }
                .draggable(item.mediaURL)

            // Instagram-style Action Row
            HStack(spacing: 18) {
                Button {
                    store.toggleFavorite(for: item)
                } label: {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(item.isFavorite ? .pink : .primary)
                }

                Button {
                    store.downloadItem(item)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.title2)
                }

                ShareLink(item: item.mediaURL) {
                    Image(systemName: "paperplane")
                        .font(.title2)
                }

                Button {
                    store.activeLightboxItem = item
                } label: {
                    Image(systemName: item.kind == .video ? "play.circle" : "arrow.up.left.and.arrow.down.right")
                        .font(.title2)
                }

                Spacer()

                Button {
                    store.toggleBookmark(for: item)
                } label: {
                    Image(systemName: item.isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.title2)
                        .foregroundStyle(item.isBookmarked ? .primary : .secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // Caption / Metadata Footer
            VStack(alignment: .leading, spacing: 3) {
                Text(item.mediaURL.lastPathComponent)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                Text("Source: \(item.sourcePageURL.absoluteString)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }
}

// MARK: - 12. Feed Mode 2: Adaptive Instagram Grid View

struct AdaptiveGridFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerWidth: CGFloat

    private var columnCount: Int {
        // 3 columns on folded 5.4" outer screen; 4-5 columns on unfolded 7.6" Duo display.
        if containerWidth >= 700 { return 5 }
        if containerWidth >= 520 { return 4 }
        return 3
    }

    var body: some View {
        let spacing: CGFloat = 2
        let tileSize = (containerWidth - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount)
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)

        LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(items) { item in
                ZStack(alignment: .topTrailing) {
                    MediaThumbnailCanvas(item: item, showVideoOverlay: false)
                        .frame(width: tileSize, height: tileSize)
                        .clipped()

                    HStack(spacing: 4) {
                        if item.isFavorite {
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
                    Button {
                        store.toggleFavorite(for: item)
                    } label: {
                        Label(item.isFavorite ? "Remove Favorite" : "Add to Favorites", systemImage: item.isFavorite ? "heart.slash" : "heart")
                    }
                    Button {
                        store.downloadItem(item)
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    Button {
                        store.toggleBookmark(for: item)
                    } label: {
                        Label(item.isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: "bookmark")
                    }
                }
            }
        }
    }
}

// MARK: - 13. Feed Mode 3: Pure Visual Feed (Zero Text)

/// Pure edge-to-edge media stream with zero text, zero captions, and zero headers.
struct PureVisualFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerSize: CGSize
    let isWiderThanTall: Bool

    var body: some View {
        // Adapts column count dynamically to available canvas width & aspect ratio on iPhone Duo.
        let columnsCount = containerSize.width >= 760 ? 3 : (containerSize.width >= 500 || isWiderThanTall ? 2 : 1)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: columnsCount)
        let itemHeight: CGFloat = columnsCount >= 2
            ? min(containerSize.height * 0.48, 340)
            : min(containerSize.width * 1.15, containerSize.height * 0.72)

        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(items) { item in
                MediaThumbnailCanvas(
                    item: item,
                    showVideoOverlay: false,
                    preferFit: isWiderThanTall && columnsCount == 1
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: itemHeight)
                    .clipped()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.activeLightboxItem = item
                    }
                    .draggable(item.mediaURL)
                    .contextMenu {
                        Button {
                            store.toggleFavorite(for: item)
                        } label: {
                            Label(item.isFavorite ? "Remove Favorite" : "Add to Favorites", systemImage: item.isFavorite ? "heart.slash" : "heart")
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
                AnimatedGIFView(url: item.mediaURL)

            case .video:
                ZStack {
                    LinearGradient(
                        colors: [Color(white: 0.14), Color(white: 0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: showVideoOverlay ? 52 : 28))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(radius: 8)
                        if showVideoOverlay {
                            Text(item.fileExtension.isEmpty ? "VIDEO" : item.fileExtension.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                        }
                    }
                }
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
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    Color.black.ignoresSafeArea()

                    if item.kind == .video {
                        foldAwareVideoPlayer(containerSize: geo.size)
                    } else if item.kind == .gif {
                        AnimatedGIFView(url: item.mediaURL)
                            .scaledToFit()
                            .scaleEffect(zoomScale)
                            .gesture(pinchGesture)
                    } else {
                        AsyncImage(url: item.mediaURL) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .scaledToFit()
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
                ToolbarItem(placement: .topBarLeading) {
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

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        store.toggleFavorite(for: item)
                    } label: {
                        Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                            .foregroundStyle(item.isFavorite ? .pink : .white)
                    }
                    .accessibilityLabel("Toggle Favorite")

                    if item.kind == .video {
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

                    Button {
                        store.downloadItem(item)
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.white)
                    }

                    ShareLink(item: item.mediaURL) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.white)
                    }
                }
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

    /// On iOS 27.1+ (iPhone Duo), uses native `ArrangementView` with `.overlay` style:
    /// - Flat display: playback controls float cleanly over the bottom of the VLCKit surface.
    /// - Partially folded (Tabletop / Book pose): iOS automatically splits the video surface
    ///   and the playback deck cleanly across the physical hinge without needing manual toggles.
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
            #if swift(>=6.2)
            if #available(iOS 27.1, *) {
                ArrangementView {
                    VideoOverlayControls(controller: videoController)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } secondary: {
                    VLCVideoSurface(controller: videoController)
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

