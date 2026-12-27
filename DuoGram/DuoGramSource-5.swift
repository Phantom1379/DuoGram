// MARK: - 9. Main Instagram-Style Feed Screen (iPhone Duo ArrangementView + Vertical Toolbar)

struct MainFeedScreen: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        // NavigationStack stays OUTSIDE ArrangementView per Apple's iPhone Duo guidelines.
        duoSplitCapableBody
            .navigationTitle(store.layoutMode == .visualOnly ? "" : "DuoGram")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Clean, uncrowded 3 primary actions + 1 consolidated filter menu
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(FeedLayoutMode.allCases) { mode in
                            Button {
                                store.layoutMode = mode
                            } label: {
                                Label(mode.rawValue, systemImage: mode.systemIcon)
                            }
                        }
                    } label: {
                        Label("Feed Layout", systemImage: store.layoutMode.systemIcon)
                    }
                }
                .duoVerticalPreferred(highPriority: true)

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddWebsiteSheet = true
                    } label: {
                        Label("Add Website", systemImage: "plus.app")
                    }
                }
                .duoVerticalPreferred(highPriority: true)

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
                .duoVerticalPreferred(highPriority: true)

                ToolbarItem(placement: .secondaryAction) {
                    Menu {
                        Button {
                            store.showFavoritesOnly.toggle()
                        } label: {
                            Label(
                                store.showFavoritesOnly ? "Show All Items" : "Favorites Only",
                                systemImage: store.showFavoritesOnly ? "heart.fill" : "heart"
                            )
                        }

                        Button {
                            store.showBookmarksOnly.toggle()
                        } label: {
                            Label(
                                store.showBookmarksOnly ? "Include Unbookmarked" : "Bookmarks Only",
                                systemImage: store.showBookmarksOnly ? "bookmark.fill" : "bookmark"
                            )
                        }

                        Divider()

                        Button("All Media Types") { store.selectedKindFilter = nil }
                        ForEach(MediaKind.allCases) { kind in
                            Button {
                                store.selectedKindFilter = kind
                            } label: {
                                Label(kind.rawValue + "s", systemImage: kind.systemIcon)
                            }
                        }
                    } label: {
                        let hasFilter = store.showFavoritesOnly || store.showBookmarksOnly || store.selectedKindFilter != nil
                        Label(
                            "Filter Feed",
                            systemImage: hasFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                        )
                        .foregroundStyle(hasFilter ? .pink : .primary)
                    }
                }
                .duoVerticalPreferred()
            }
    }

    @ViewBuilder
    private var duoSplitCapableBody: some View {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *),
           horizontalSizeClass == .regular,
           let previewItem = store.selectedInspectorItem {
            ArrangementView {
                feedCanvas
            } secondary: {
                DuoSplitInspectorPane(item: previewItem)
            }
            .arrangementViewStyle(.split)
        } else {
            feedCanvas
        }
        #else
        feedCanvas
        #endif
    }

    private var feedCanvas: some View {
        GeometryReader { geo in
            let isRegularCanvas = horizontalSizeClass == .regular
            let isWiderThanTall = geo.size.width > geo.size.height
            let verticalCreaseRect = activeVerticalDivisionRect(in: geo)
            let topOcclusionInset = activeTopOcclusionHeight(in: geo)

            VStack(spacing: 0) {
                if store.crawlProgress.isScanning {
                    CrawlStatusBanner()
                }

                // Subtle live posture banner when iPhone Duo is partially folded (Book/Tabletop)
                if store.foldPosture == .partiallyOpen && store.layoutMode != .visualOnly {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.caption2)
                        Text("iPhone Duo Folded Mode • Crease-Aware Layout Active")
                            .font(.caption2.weight(.medium))
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(Color(.tertiarySystemBackground))
                }

                if store.filteredItems.isEmpty {
                    EmptyFeedPlaceholder(showAddWebsiteSheet: $showAddWebsiteSheet)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            if store.layoutMode != .visualOnly {
                                WebsiteStoriesStrip(showAddWebsiteSheet: $showAddWebsiteSheet)
                                    .padding(.vertical, 8)
                                Divider()
                            } else if topOcclusionInset > 0 {
                                Color.clear.frame(height: topOcclusionInset)
                            }

                            switch store.layoutMode {
                            case .classic:
                                ClassicInstagramFeed(
                                    items: store.filteredItems,
                                    containerSize: geo.size,
                                    isRegularCanvas: isRegularCanvas,
                                    verticalCreaseRect: verticalCreaseRect
                                )
                            case .grid:
                                AdaptiveGridFeed(
                                    items: store.filteredItems,
                                    containerWidth: geo.size.width,
                                    isRegularCanvas: isRegularCanvas
                                )
                            case .visualOnly:
                                PureVisualFeed(
                                    items: store.filteredItems,
                                    containerSize: geo.size,
                                    isRegularCanvas: isRegularCanvas,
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
        }
    }

    /// Reads the exact local `CGRect` of any vertical fold crease in `feedCanvas`
    /// so cards avoid the hinge even when the sidebar shifts the canvas off-center.
    private func activeVerticalDivisionRect(in proxy: GeometryProxy) -> CGRect? {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            let divisions = proxy.reservedRegions(kind: .division)
            return divisions.first(where: { $0.height > $0.width })
        }
        #endif
        return nil
    }

    private func activeTopOcclusionHeight(in proxy: GeometryProxy) -> CGFloat {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            let occlusions = proxy.reservedRegions(kind: .occlusion)
            if let topCamera = occlusions.first(where: { $0.minY < 60 }) {
                return topCamera.maxY
            }
        }
        #endif
        return 0
    }
}

struct DuoSplitInspectorPane: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.sourceDomain)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(item.pageTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    store.activeLightboxItem = item
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                Button {
                    withAnimation { store.selectedInspectorItem = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground))

            MediaThumbnailCanvas(item: item, showVideoOverlay: true, preferFit: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .onTapGesture {
                    store.activeLightboxItem = item
                }

            HStack(spacing: 22) {
                Button {
                    store.toggleFavorite(for: item)
                } label: {
                    Image(systemName: store.isFavorite(item) ? "heart.fill" : "heart")
                        .foregroundStyle(store.isFavorite(item) ? .pink : .primary)
                }
                Button {
                    store.downloadItem(item)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                ShareLink(item: item.mediaURL) {
                    Image(systemName: "paperplane")
                }
                Spacer()
                Button {
                    store.toggleBookmark(for: item)
                } label: {
                    Image(systemName: store.isBookmarked(item) ? "bookmark.fill" : "bookmark")
                }
            }
            .font(.title3)
            .padding(14)
            .background(Color(.systemBackground))
        }
    }
}

// MARK: - 10. Stories Strip & Crawl Banner

struct WebsiteStoriesStrip: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                StoryCircleItem(
                    title: "All",
                    initials: "ALL",
                    isSelected: store.selectedSourceID == nil,
                    gradientColors: [.purple, .pink, .orange]
                ) {
                    store.selectedSourceID = nil
                }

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

// MARK: - 11. Feed Mode 1: Classic Instagram Scrolling Feed (Asymmetric Crease-Aware)

struct ClassicInstagramFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    let items: [ScrapedMediaItem]
    let containerSize: CGSize
    let isRegularCanvas: Bool
    var verticalCreaseRect: CGRect? = nil

    var body: some View {
        let horizontalPadding: CGFloat = 16
        // Compute exact left/right pane widths when a vertical crease is present
        // (handles off-center creases cleanly when the sidebar is expanded)
        let creaseAwareSplit: (leftWidth: CGFloat, rightWidth: CGFloat, gutter: CGFloat)? = {
            guard let crease = verticalCreaseRect else { return nil }
            let left = crease.minX - horizontalPadding
            let right = containerSize.width - crease.maxX - horizontalPadding
            guard left >= 240, right >= 240 else { return nil }
            return (left, right, max(24, crease.width))
        }()

        let useTwoColumns = creaseAwareSplit != nil || (isRegularCanvas && containerSize.width >= 620 && verticalCreaseRect == nil)

        if let split = creaseAwareSplit {
            let mediaHeight = min(min(split.leftWidth, split.rightWidth), containerSize.height * 0.58)
            let columns = [
                GridItem(.fixed(split.leftWidth), spacing: split.gutter),
                GridItem(.fixed(split.rightWidth), spacing: split.gutter)
            ]
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(items) { item in
                    ClassicInstagramCard(
                        item: item,
                        mediaHeight: mediaHeight,
                        preferFitOnWide: true,
                        isRegularCanvas: isRegularCanvas
                    )
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 16)
        } else if useTwoColumns {
            let gutter: CGFloat = 24
            let cardWidth = (containerSize.width - (horizontalPadding * 2) - gutter) / 2
            let mediaHeight = min(cardWidth, containerSize.height * 0.60)
            let columns = [
                GridItem(.flexible(), spacing: gutter),
                GridItem(.flexible(), spacing: gutter)
            ]
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(items) { item in
                    ClassicInstagramCard(
                        item: item,
                        mediaHeight: mediaHeight,
                        preferFitOnWide: true,
                        isRegularCanvas: isRegularCanvas
                    )
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 16)
        } else {
            let cardWidth: CGFloat = isRegularCanvas ? min(containerSize.width - 32, 560) : containerSize.width
            let mediaHeight = min(cardWidth, containerSize.height * 0.62)

            LazyVStack(spacing: 20) {
                ForEach(items) { item in
                    ClassicInstagramCard(
                        item: item,
                        mediaHeight: mediaHeight,
                        preferFitOnWide: isRegularCanvas,
                        isRegularCanvas: isRegularCanvas
                    )
                    .frame(maxWidth: cardWidth)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: isRegularCanvas ? 16 : 0))
                    .shadow(color: isRegularCanvas ? .black.opacity(0.08) : .clear, radius: 8, y: 4)
                }
            }
            .padding(.vertical, isRegularCanvas ? 16 : 0)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ClassicInstagramCard: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem
    let mediaHeight: CGFloat
    var preferFitOnWide: Bool = false
    var isRegularCanvas: Bool = false

    var body: some View {
        let fav = store.isFavorite(item)
        let bookmarked = store.isBookmarked(item)

        VStack(alignment: .leading, spacing: 0) {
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

            HStack(spacing: 18) {
                Button {
                    store.toggleFavorite(for: item)
                } label: {
                    Image(systemName: fav ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(fav ? .pink : .primary)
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

                if isRegularCanvas {
                    Button {
                        withAnimation {
                            store.selectedInspectorItem = (store.selectedInspectorItem?.id == item.id) ? nil : item
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.title2)
                    }
                    .accessibilityLabel("Open in Split Preview")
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
                    Image(systemName: bookmarked ? "bookmark.fill" : "bookmark")
                        .font(.title2)
                        .foregroundStyle(bookmarked ? .primary : .secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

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
