// MARK: - 9. Main Instagram-Style Feed Screen (iPhone Duo ArrangementView + Vertical Toolbar)

struct MainFeedScreen: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showInspector: Bool = false

    var body: some View {
        NavigationStack {
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                duoSplitCapableBody
            } else {
                standardBody
            }
            #else
            standardBody
            #endif
        }
        .sheet(item: Binding(
            get: { store.selectedInspectorItem },
            set: { store.selectedInspectorItem = $0 }
        )) { item in
            MediaLightboxViewer(item: item)
                .environmentObject(store)
        }
    }

    // iOS 27.1+: ArrangementView keeps content inside the physical display bounds
    // and reserves the right-edge vertical bar strip for the toolbar.
    #if compiler(>=6.2) && !LEGACY_IOS_SDK
    @available(iOS 27.1, *)
    private var duoSplitCapableBody: some View {
        ArrangementView(
            content: {
                standardBody
            },
            arrangement: .primaryLeading
        )
    }
    #endif

    private var standardBody: some View {
        VStack(spacing: 0) {
            StoriesStrip()

            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                toolbarVerticalBehavior(.disabled) {
                    layoutSwitcher
                }
            } else {
                layoutSwitcher
            }
            #else
            layoutSwitcher
            #endif

            feedContent
        }
        .navigationTitle("DuoGram")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                ToolbarItem(placement: .topBarLeading) {
                    feedLayoutMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    crawlStateIndicator
                }
            } else {
                legacyToolbarItems
            }
            #else
            legacyToolbarItems
            #endif
        }
    }

    private var legacyToolbarItems: some ToolbarContent {
        Group {
            ToolbarItem(placement: .navigationBarLeading) {
                feedLayoutMenu
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                crawlStateIndicator
            }
        }
    }

    private var feedLayoutMenu: some View {
        Menu {
            ForEach(FeedLayoutMode.allCases) { mode in
                Button {
                    store.layoutMode = mode
                } label: {
                    Label(mode.rawValue, systemImage: mode.systemIcon)
                }
            }
        } label: {
            Image(systemName: store.layoutMode.systemIcon)
                .font(.system(size: 15, weight: .semibold))
        }
    }

    private var crawlStateIndicator: some View {
        Group {
            if store.crawlProgress.isScanning {
                VStack(spacing: 2) {
                    ProgressView()
                        .controlSize(.small)
                    Text("\(store.crawlProgress.pagesVisited)/\(store.crawlProgress.targetPagesPerSite)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } else {
                Menu {
                    Button {
                        store.scanAllEnabledSources()
                    } label: {
                        Label("Scan All Websites", systemImage: "antenna.radiowaves.left.and.right")
                    }
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
        }
    }

    private var layoutSwitcher: some View {
        Picker("Layout", selection: $store.layoutMode) {
            ForEach(FeedLayoutMode.allCases) { mode in
                Image(systemName: mode.systemIcon).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var feedContent: some View {
        switch store.layoutMode {
        case .classic:
            ClassicInstagramFeed()
        case .grid:
            AdaptiveGridFeed()
        case .visualOnly:
            VisualOnlyFeed()
        }
    }
}

struct StoriesStrip: View {
    @EnvironmentObject private var store: MediaFeedStore

    private var circleItems: [StoryCircleItem] {
        var circles: [StoryCircleItem] = []

        circles.append(
            StoryCircleItem(
                id: nil,
                title: "Add",
                isAddCircle: true
            )
        )

        let favoriteSources = store.sortedSources.prefix(9)
        for source in favoriteSources {
            circles.append(
                StoryCircleItem(
                    id: source.id,
                    title: source.displayName,
                    isAddCircle: false
                )
            )
        }

        return circles
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(circleItems) { circle in
                    Button {
                        if circle.isAddCircle {
                            showAddWebsite(store: store)
                        } else if let siteID = circle.id {
                            if let source = store.sources.first(where: { $0.id == siteID }) {
                                store.selectedSourceID = siteID
                                store.scanSingleSource(source)
                            }
                        }
                    } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                Circle()
                                    .stroke(
                                        circle.isAddCircle ? Color.gray.opacity(0.5) : Color.pink,
                                        lineWidth: 2
                                    )
                                    .frame(width: 62, height: 62)
                                Image(systemName: circle.isAddCircle ? "plus" : "photo.on.rectangle.angled")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(circle.isAddCircle ? Color.gray : Color.white)
                            }
                            Text(circle.title)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                                .frame(width: 64)
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func showAddWebsite(store: MediaFeedStore) {
        NotificationCenter.default.post(name: .duogramShowAddWebsite, object: nil)
    }
}

struct StoryCircleItem: Identifiable {
    let id: UUID?
    let title: String
    let isAddCircle: Bool

    var stableID: String {
        id?.uuidString ?? "add-circle"
    }

    var idKey: String { stableID }
}

extension Notification.Name {
    static let duogramShowAddWebsite = Notification.Name("duogramShowAddWebsite")
}

/// Collapsible crawl banner pinned above the feed (auto-hides when the scan is idle)
struct CrawlBannerView: View {
    @EnvironmentObject private var store: MediaFeedStore

    var body: some View {
        if store.crawlProgress.isScanning {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Scanning \(store.crawlProgress.activeDomain)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Page \(store.crawlProgress.pagesVisited) of ~\(store.crawlProgress.targetPagesPerSite) • \(store.crawlProgress.mediaDiscovered) items")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                }

                Spacer()

                Button {
                    store.cancelCrawl()
                } label: {
                    Text("Stop")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.black.opacity(0.78))
            .accessibilityIdentifier("crawl_banner")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - 11. Feed Mode 1: Classic Instagram Scrolling Feed (Asymmetric Crease-Aware)

struct ClassicInstagramFeed: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { proxy in
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *), horizontalSizeClass == .regular {
                arrangementFeed(proxy: proxy)
            } else {
                verticalFeed(proxy: proxy)
            }
            #else
            verticalFeed(proxy: proxy)
            #endif
        }
        .overlay(alignment: .top) {
            CrawlBannerView()
        }
    }

    #if compiler(>=6.2) && !LEGACY_IOS_SDK
    @available(iOS 27.1, *)
    private func arrangementFeed(proxy: GeometryProxy) -> some View {
        ArrangementView(
            content: {
                verticalFeed(proxy: proxy)
            },
            arrangement: .primaryLeading
        )
    }
    #endif

    private func verticalFeed(proxy: GeometryProxy) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let displayedItems = store.filteredItems

                if displayedItems.isEmpty {
                    EmptyFeedPlaceholder()
                } else {
                    ForEach(displayedItems) { item in
                        FeedCard(item: item)
                    }
                }
            }
        }
    }
}

struct FeedCard: View {
    @EnvironmentObject private var store: MediaFeedStore
    let item: ScrapedMediaItem

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Text(String(item.sourceDomain.prefix(1)).uppercased())
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.sourceDomain)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(item.pageTitle.isEmpty ? "\(item.kind.rawValue)" : item.pageTitle)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture {
                store.selectedInspectorItem = item
            }

            MediaThumbnailCanvas(item: item, showVideoOverlay: true)
                .frame(height: item.kind == .video ? 320 : 380)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture {
                    store.activeLightboxItem = item
                }

            HStack(spacing: 16) {
                Button {
                    store.toggleFavorite(for: item)
                } label: {
                    Image(systemName: store.isFavorite(item) ? "heart.fill" : "heart")
                        .foregroundStyle(store.isFavorite(item) ? .pink : .primary)
                }

                Button {
                    store.toggleBookmark(for: item)
                } label: {
                    Image(systemName: store.isBookmarked(item) ? "bookmark.fill" : "bookmark")
                }

                Spacer()

                Button {
                    store.downloadItem(item)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
            }
            .font(.system(size: 17))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(Color(uiColor: .systemBackground))
    }
}
