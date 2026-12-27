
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
    let containerWidth: CGFloat
    let isUnfoldedDuo: Bool

    var body: some View {
        // On unfolded iPhone Duo, center cards nicely with generous visual breathing room.
        let cardMaxWidth: CGFloat = isUnfoldedDuo ? min(containerWidth - 32, 620) : containerWidth

        LazyVStack(spacing: 20) {
            ForEach(items) { item in
                ClassicInstagramCard(item: item, mediaHeight: min(cardMaxWidth * 1.05, 520))
                    .frame(maxWidth: cardMaxWidth)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: isUnfoldedDuo ? 16 : 0))
                    .shadow(color: isUnfoldedDuo ? .black.opacity(0.08) : .clear, radius: 8, y: 4)
            }
        }
        .padding(.vertical, isUnfoldedDuo ? 16 : 0)
        .frame(maxWidth: .infinity)
    }
}

struct ClassicInstagramCard: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem
    let mediaHeight: CGFloat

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
            MediaThumbnailCanvas(item: item, showVideoOverlay: true)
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
    let containerWidth: CGFloat

    var body: some View {
        // Two-column pure visual wall when unfolded on iPhone Duo; full-bleed single column when folded.
        let columnsCount = containerWidth >= 560 ? 2 : 1
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: columnsCount)
        let itemHeight: CGFloat = columnsCount == 2 ? 320 : min(containerWidth * 1.15, 520)

        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(items) { item in
                MediaThumbnailCanvas(item: item, showVideoOverlay: false)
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

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)

            switch item.kind {
            case .image:
                AsyncImage(url: item.mediaURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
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
                        colors: [Color.black.opacity(0.85), Color.indigo.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.white)
                            .shadow(radius: 6)
                        if showVideoOverlay {
                            Text("Tap to play in VLCKit • \(item.fileExtension.uppercased())")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: Capsule())
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 15. Full-Screen Lightbox & iPhone Duo Tabletop VLCKit Player

struct MediaLightboxViewer: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.dismiss) private var dismiss

    let item: ScrapedMediaItem

    @StateObject private var videoController = UniversalVideoController()
    @State private var zoomScale: CGFloat = 1.0
    @State private var duoTabletopMode: Bool = false

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    Color.black.ignoresSafeArea()

                    if item.kind == .video {
                        if duoTabletopMode {
                            // MARK: iPhone Duo Poseable Tabletop Mode
                            // Top half displays the video; bottom half holds tactile VLCKit controls.
                            VStack(spacing: 0) {
                                VLCVideoSurface(controller: videoController)
                                    .frame(height: geo.size.height * 0.52)

                                Divider().background(Color.white.opacity(0.2))

                                TabletopControlsDeck(
                                    controller: videoController,
                                    item: item
                                )
                                .frame(maxHeight: .infinity)
                            }
                        } else {
                            // Fullscreen VLCKit Player
                            ZStack(alignment: .bottom) {
                                VLCVideoSurface(controller: videoController)
                                    .ignoresSafeArea()

                                VideoOverlayControls(controller: videoController)
                                    .padding()
                            }
                        }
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
                                duoTabletopMode.toggle()
                            }
                        } label: {
                            Image(systemName: duoTabletopMode ? "rectangle.split.1x2.fill" : "rectangle.split.1x2")
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Toggle iPhone Duo Tabletop Pose")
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