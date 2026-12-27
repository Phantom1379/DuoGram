
// MARK: - 6. Built-in VLCKit Universal Video Player

/// Controller bridging MobileVLCKit (or AVPlayer fallback if MobileVLCKit
/// has not yet been linked in Xcode) to SwiftUI controls.
@MainActor
final class UniversalVideoController: ObservableObject {
    @Published var isPlaying: Bool = true
    @Published var isMuted: Bool = false
    @Published var progress: Double = 0.0
    @Published var currentTimeText: String = "00:00"
    @Published var durationText: String = "--:--"
    @Published var isUsingVLCKit: Bool = false

    #if canImport(MobileVLCKit)
    let vlcPlayer = VLCMediaPlayer()
    #else
    let avPlayer = AVPlayer()
    private var timeObserver: Any?
    #endif

    init() {
        #if canImport(MobileVLCKit)
        isUsingVLCKit = true
        #else
        isUsingVLCKit = false
        #endif
    }

    func load(url: URL, autoPlay: Bool = true) {
        #if canImport(MobileVLCKit)
        let media = VLCMedia(url: url)
        media.addOptions([
            "network-caching": 1500,
            "avcodec-hw": "any"
        ])
        vlcPlayer.media = media
        if autoPlay {
            vlcPlayer.play()
            isPlaying = true
        }
        #else
        let item = AVPlayerItem(url: url)
        avPlayer.replaceCurrentItem(with: item)
        attachAVTimeObserver()
        if autoPlay {
            avPlayer.play()
            isPlaying = true
        }
        #endif
    }

    func togglePlayPause() {
        #if canImport(MobileVLCKit)
        if vlcPlayer.isPlaying {
            vlcPlayer.pause()
            isPlaying = false
        } else {
            vlcPlayer.play()
            isPlaying = true
        }
        #else
        if avPlayer.timeControlStatus == .playing {
            avPlayer.pause()
            isPlaying = false
        } else {
            avPlayer.play()
            isPlaying = true
        }
        #endif
    }

    func toggleMute() {
        isMuted.toggle()
        #if canImport(MobileVLCKit)
        vlcPlayer.audio?.isMuted = isMuted
        #else
        avPlayer.isMuted = isMuted
        #endif
    }

    func seek(to fraction: Double) {
        let clamped = min(max(fraction, 0), 1)
        progress = clamped
        #if canImport(MobileVLCKit)
        vlcPlayer.position = Float(clamped)
        #else
        if let duration = avPlayer.currentItem?.duration, duration.isNumeric {
            let targetSeconds = CMTimeGetSeconds(duration) * clamped
            avPlayer.seek(to: CMTime(seconds: targetSeconds, preferredTimescale: 600))
        }
        #endif
    }

    func stop() {
        #if canImport(MobileVLCKit)
        vlcPlayer.stop()
        #else
        avPlayer.pause()
        if let obs = timeObserver {
            avPlayer.removeTimeObserver(obs)
            timeObserver = nil
        }
        #endif
        isPlaying = false
    }

    #if !canImport(MobileVLCKit)
    private func attachAVTimeObserver() {
        if let obs = timeObserver {
            avPlayer.removeTimeObserver(obs)
        }
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self,
                  let duration = self.avPlayer.currentItem?.duration,
                  duration.isNumeric else { return }
            let total = CMTimeGetSeconds(duration)
            let current = CMTimeGetSeconds(time)
            if total > 0 {
                self.progress = current / total
                self.currentTimeText = Self.formatTime(current)
                self.durationText = Self.formatTime(total)
            }
        }
    }
    #endif

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN else { return "00:00" }
        let s = Int(seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// SwiftUI view wrapping VLCMediaPlayer's drawable UIView (or AVPlayerLayer fallback).
struct VLCVideoSurface: UIViewRepresentable {
    @ObservedObject var controller: UniversalVideoController

    func makeUIView(context: Context) -> UIView {
        #if canImport(MobileVLCKit)
        let view = UIView()
        view.backgroundColor = .black
        controller.vlcPlayer.drawable = view
        return view
        #else
        let view = PlayerLayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.player = controller.avPlayer
        view.playerLayer.videoGravity = .resizeAspect
        return view
        #endif
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        #if canImport(MobileVLCKit)
        if controller.vlcPlayer.drawable as? UIView !== uiView {
            controller.vlcPlayer.drawable = uiView
        }
        #else
        if let container = uiView as? PlayerLayerContainerView {
            container.playerLayer.player = controller.avPlayer
        }
        #endif
    }

    #if !canImport(MobileVLCKit)
    final class PlayerLayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    #endif
}

// MARK: - 7. Native Animated GIF View (ImageIO)

/// Renders remote animated GIFs at full frame rate using ImageIO.
struct AnimatedGIFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = UIColor.secondarySystemBackground
        loadGIF(into: imageView)
        return imageView
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {}

    private func loadGIF(into imageView: UIImageView) {
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard let animated = Self.decodeAnimatedGIF(from: data) else { return }
                await MainActor.run {
                    imageView.image = animated
                }
            } catch {
                // Silent fail; placeholder background remains visible.
            }
        }
    }

    private static func decodeAnimatedGIF(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var frames: [UIImage] = []
        var totalDuration: Double = 0

        for i in 0..<min(count, 120) {
            if let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) {
                frames.append(UIImage(cgImage: cgImage))
                let delay = frameDuration(from: source, at: i)
                totalDuration += delay
            }
        }
        return UIImage.animatedImage(with: frames, duration: max(totalDuration, 0.2))
    }

    private static func frameDuration(from source: CGImageSource, at index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.1
        }
        let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double
        let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? Double
        let duration = unclamped ?? clamped ?? 0.1
        return duration < 0.02 ? 0.1 : duration
    }
}

// MARK: - 8. Root Adaptive Container (iPhone Duo Folded & Unfolded Optimization)

/// Dynamically adapts between:
/// - **iPhone Duo Folded (5.4" outer screen / compact width):** Classic Instagram TabView.
/// - **iPhone Duo Unfolded (7.6" inner screen / regular width):** Full-bleed NavigationSplitView
///   with persistent Websites & Crawler sidebar on the left and expansive media canvas on the right.
struct RootAdaptiveContainer: View {
    @EnvironmentObject private var store: MediaFeedStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: Int = 0
    @State private var showAddWebsiteSheet: Bool = false
    @State private var splitVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        ZStack(alignment: .bottom) {
            if horizontalSizeClass == .regular {
                // MARK: Unfolded iPhone Duo (7.6" 1.41:1 Inner Display)
                NavigationSplitView(columnVisibility: $splitVisibility) {
                    SourcesManagerView(showAddSheet: $showAddWebsiteSheet)
                        .navigationTitle("Websites")
                } detail: {
                    MainFeedScreen(
                        isUnfoldedDuo: true,
                        showAddWebsiteSheet: $showAddWebsiteSheet
                    )
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                // MARK: Folded iPhone Duo (5.4" Outer Display) & Standard iPhones
                TabView(selection: $selectedTab) {
                    NavigationStack {
                        MainFeedScreen(
                            isUnfoldedDuo: false,
                            showAddWebsiteSheet: $showAddWebsiteSheet
                        )
                    }
                    .tabItem {
                        Label("Feed", systemImage: "house.fill")
                    }
                    .tag(0)

                    NavigationStack {
                        SourcesManagerView(showAddSheet: $showAddWebsiteSheet)
                            .navigationTitle("Websites")
                    }
                    .tabItem {
                        Label("Sources", systemImage: "globe")
                    }
                    .tag(1)

                    NavigationStack {
                        SavedMediaView()
                    }
                    .tabItem {
                        Label("Favorites", systemImage: "heart.fill")
                    }
                    .tag(2)
                }
            }

            // Floating Toast Banner
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .shadow(radius: 10)
                    .padding(.bottom, horizontalSizeClass == .regular ? 24 : 64)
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
}

// MARK: - 9. Main Instagram-Style Feed Screen

struct MainFeedScreen: View {
    @EnvironmentObject private var store: MediaFeedStore
    let isUnfoldedDuo: Bool
    @Binding var showAddWebsiteSheet: Bool

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // Live Crawl Progress Bar
                if store.crawlProgress.isScanning {
                    CrawlStatusBanner()
                }

                // Feed Mode Switcher + Media Type Filter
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
                                    containerWidth: geo.size.width,
                                    isUnfoldedDuo: isUnfoldedDuo
                                )
                            case .grid:
                                AdaptiveGridFeed(
                                    items: store.filteredItems,
                                    containerWidth: geo.size.width
                                )
                            case .visualOnly:
                                PureVisualFeed(
                                    items: store.filteredItems,
                                    containerWidth: geo.size.width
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

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showAddWebsiteSheet = true
                    } label: {
                        Image(systemName: "plus.app")
                    }
                    .accessibilityLabel("Add Website")

                    Button {
                        if store.crawlProgress.isScanning {
                            store.cancelCrawl()
                        } else {
                            store.scanAllEnabledSources()
                        }
                    } label: {
                        Image(systemName: store.crawlProgress.isScanning ? "stop.circle.fill" : "arrow.clockwise.circle")
                            .foregroundStyle(store.crawlProgress.isScanning ? .red : .primary)
                    }
                    .accessibilityLabel(store.crawlProgress.isScanning ? "Stop Scan" : "Scan All Websites")
                }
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