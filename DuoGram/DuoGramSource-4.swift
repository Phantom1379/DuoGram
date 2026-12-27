// MARK: - 6. Built-in VLCKit Universal Video Player (Live Time & Progress Sync)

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
    private var vlcPollTask: Task<Void, Never>?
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
        startVLCPolling()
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
        vlcPollTask?.cancel()
        vlcPollTask = nil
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

    #if canImport(MobileVLCKit)
    private func startVLCPolling() {
        vlcPollTask?.cancel()
        vlcPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self = self, !Task.isCancelled else { break }
                self.isPlaying = self.vlcPlayer.isPlaying
                let pos = Double(self.vlcPlayer.position)
                if pos.isFinite && pos >= 0 && pos <= 1 {
                    self.progress = pos
                }
                let currentMs = Double(self.vlcPlayer.time.intValue)
                if currentMs >= 0 {
                    self.currentTimeText = Self.formatTime(currentMs / 1000.0)
                }
                if let totalMs = self.vlcPlayer.media?.length.intValue, totalMs > 0 {
                    self.durationText = Self.formatTime(Double(totalMs) / 1000.0)
                }
            }
        }
    }
    #else
    private func attachAVTimeObserver() {
        if let obs = timeObserver {
            avPlayer.removeTimeObserver(obs)
        }
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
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
                self.isPlaying = (self.avPlayer.timeControlStatus == .playing)
            }
        }
    }
    #endif

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN && seconds >= 0 else { return "00:00" }
        let s = Int(seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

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

// MARK: - 7. Memory-Safe Animated GIF View & Video Frame Thumbnailer

final class GIFMemoryCache: @unchecked Sendable {
    static let shared: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 40
        cache.totalCostLimit = 60 * 1024 * 1024 // 60 MB cap prevents OOM crashes
        return cache
    }()
}

/// Renders remote animated GIFs with downsampling, NSCache, URL-change reloading,
/// and automatic task cancellation to prevent stale images and OOM crashes.
struct AnimatedGIFView: UIViewRepresentable {
    let url: URL
    var contentMode: UIView.ContentMode = .scaleAspectFill
    var maxPixelSize: CGFloat = 640

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        imageView.contentMode = contentMode
        imageView.clipsToBounds = true
        imageView.backgroundColor = UIColor.secondarySystemBackground
        context.coordinator.load(url: url, maxPixelSize: maxPixelSize, into: imageView)
        return imageView
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        uiView.contentMode = contentMode
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, maxPixelSize: maxPixelSize, into: uiView)
        }
    }

    static func dismantleUIView(_ uiView: UIImageView, coordinator: Coordinator) {
        coordinator.cancel()
        uiView.image = nil
    }

    final class Coordinator {
        var currentURL: URL?
        private var loadTask: Task<Void, Never>?

        func cancel() {
            loadTask?.cancel()
            loadTask = nil
        }

        func load(url: URL, maxPixelSize: CGFloat, into imageView: UIImageView) {
            cancel()
            currentURL = url

            if let cached = GIFMemoryCache.shared.object(forKey: url as NSURL) {
                imageView.image = cached
                return
            }

            imageView.image = nil
            loadTask = Task.detached(priority: .userInitiated) { [weak imageView] in
                guard !Task.isCancelled,
                      let (data, _) = try? await URLSession.shared.data(from: url),
                      !Task.isCancelled else { return }

                let animated = Self.decodeDownsampledGIF(from: data, maxPixelSize: maxPixelSize)
                if let animated {
                    let estimatedCost = data.count * 3
                    GIFMemoryCache.shared.setObject(animated, forKey: url as NSURL, cost: estimatedCost)
                }

                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    imageView?.image = animated
                }
            }
        }

        private static func decodeDownsampledGIF(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return UIImage(data: data)
            }
            let frameCount = CGImageSourceGetCount(source)
            guard frameCount > 1 else {
                return UIImage(data: data)
            }

            // Cap maximum decoded frames to keep memory bounded on long GIFs
            let maxFrames = 90
            let strideStep = max(1, frameCount / maxFrames)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]

            var images: [UIImage] = []
            var totalDuration: Double = 0

            for i in Swift.stride(from: 0, to: frameCount, by: strideStep) {
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, i, thumbOptions as CFDictionary) {
                    images.append(UIImage(cgImage: cgImage))
                    totalDuration += frameDuration(at: i, source: source) * Double(strideStep)
                }
            }

            if images.isEmpty { return UIImage(data: data) }
            if totalDuration < 0.1 { totalDuration = Double(images.count) * 0.1 }
            return UIImage.animatedImage(with: images, duration: totalDuration)
        }

        private static func frameDuration(at index: Int, source: CGImageSource) -> Double {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
                return 0.1
            }
            let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? Double
            let delay = unclamped ?? clamped ?? 0.1
            return delay < 0.02 ? 0.1 : delay
        }
    }
}

/// Asynchronously extracts a poster frame for AVFoundation-compatible videos (MP4/MOV/M3U8),
/// falling back cleanly to the VLCKit overlay for MKV/WebM/AVI streams.
struct VideoPosterThumbnailView: View {
    let url: URL
    let showVideoOverlay: Bool
    let fileExtension: String

    @State private var posterImage: UIImage? = nil

    var body: some View {
        ZStack {
            if let poster = posterImage {
                Image(uiImage: poster)
                    .resizable()
                    .scaledToFill()
                    .overlay(Color.black.opacity(0.22))
            } else {
                LinearGradient(
                    colors: [Color(white: 0.14), Color(white: 0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            VStack(spacing: 8) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: showVideoOverlay ? 52 : 28))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(radius: 6)

                if showVideoOverlay {
                    Text(fileExtension.isEmpty ? "VIDEO • VLCKit" : "\(fileExtension.uppercased()) • VLCKit")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                }
            }
        }
        .task(id: url) {
            let avFriendly: Set<String> = ["mp4", "m4v", "mov", "m3u8"]
            guard avFriendly.contains(fileExtension) || url.absoluteString.contains(".m3u8") else { return }
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            if let cgImage = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image {
                posterImage = UIImage(cgImage: cgImage)
            }
        }
    }
}

// MARK: - 8. iPhone Duo (iOS 27.1+) Modifiers & Root Adaptive Container

struct DuoRootPlatformModifier: ViewModifier {
    @Binding var foldPosture: DuoFoldPosture

    func body(content: Content) -> some View {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            content
                .defaultTabBarPlacement(.sidebar)
                .toolbarVerticalCompressionBehavior(.prefersTabBar)
                .onHingeChange(isEnabled: true) { _, context in
                    guard let hinge = context.hinge else { return }
                    switch hinge.status {
                    case .closed:
                        foldPosture = .closed
                    case .partiallyOpen:
                        foldPosture = .partiallyOpen
                    case .fullyOpen:
                        foldPosture = .fullyOpen
                    @unknown default:
                        foldPosture = .fullyOpen
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct DuoBackgroundExtensionModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            content.backgroundExtensionEffect()
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct DuoDisableVerticalBarsInSheetModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            content.toolbarVerticalBehavior(.disabled)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension ToolbarItem {
    @ToolbarContentBuilder
    func duoVerticalPreferred(highPriority: Bool = false) -> some ToolbarContent {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            if highPriority {
                self
                    .axisBehavior(.verticalPreferred)
                    .visibilityPriority(.high)
            } else {
                self.axisBehavior(.verticalPreferred)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

struct RootAdaptiveContainer: View {
    @EnvironmentObject private var store: MediaFeedStore

    @State private var selectedTab: Int = 0
    @State private var showAddWebsiteSheet: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            adaptiveTabShell
                .modifier(DuoRootPlatformModifier(foldPosture: $store.foldPosture))

            if let toast = store.toastMessage {
                DuoSafeToastBanner(message: toast)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showAddWebsiteSheet) {
            AddWebsiteSheet()
                .environmentObject(store)
                .modifier(DuoDisableVerticalBarsInSheetModifier())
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

struct DuoSafeToastBanner: View {
    let message: String

    #if compiler(>=6.2) && !LEGACY_IOS_SDK
    @available(iOS 27.1, *)
    private struct EdgeAwareBanner: View {
        @Environment(\.toolbarVerticalEdge) private var verticalEdge
        let message: String

        var body: some View {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.78), in: Capsule())
                .shadow(radius: 10)
                .padding(.leading, verticalEdge == .leading ? 12 : 0)
                .padding(.trailing, verticalEdge == .trailing ? 12 : 0)
        }
    }
    #endif

    var body: some View {
        #if compiler(>=6.2) && !LEGACY_IOS_SDK
        if #available(iOS 27.1, *) {
            EdgeAwareBanner(message: message)
        } else {
            fallbackBanner
        }
        #else
        fallbackBanner
        #endif
    }

    private var fallbackBanner: some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.78), in: Capsule())
            .shadow(radius: 10)
    }
}
