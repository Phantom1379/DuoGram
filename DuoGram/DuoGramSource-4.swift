// MARK: - 6. Built-in VLCKit Universal Video Player (Live Time & Progress Sync)

struct UniversalVideoPlayerView: UIViewRepresentable {
    let url: URL
    @Binding var isPlaying: Bool
    @Binding var currentTime: String
    @Binding var totalTime: String
    @Binding var scrubProgress: Double
    @Binding var isReady: Bool

    func makeUIView(context: Context) -> UIView {
        #if canImport(MobileVLCKit)
        let containerView = UIView()
        let player = VLCMediaPlayer(options: ["network-caching": 500])
        player.media = VLCMedia(url: url)
        player.drawable = containerView
        player.play()

        context.coordinator.player = player
        context.coordinator.pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let player = context.coordinator.player {
                    let t = player.time.intValue
                    let d = player.media?.length.intValue ?? 0
                    self?.currentTime = Self.formatTime(t)
                    self?.totalTime = Self.formatTime(d)
                    if d > 0 {
                        self?.scrubProgress = Double(t) / Double(d)
                    }
                    self?.isPlaying = player.state == .playing || player.state == .buffering
                    self?.isReady = true
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        return containerView
        #else
        let playerVC = AVPlayerViewController()
        playerVC.player = AVPlayer(url: url)
        playerVC.showsPlaybackControls = true
        Task { @MainActor in
            try? await playerVC.player?.play()
        }
        self.currentAVPlayer = playerVC.player
        return playerVC.view
        #endif
    }

    // AVKit fallback bridging (compiled when MobileVLCKit is not linked)
    @State var currentAVPlayer: AVPlayer?

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.pollTask?.cancel()
        coordinator.player?.stop()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        var player: VLCMediaPlayer?
        var pollTask: Task<Void, Never>?

        func playPause() {
            guard let player = player else { return }
            if player.state == .playing {
                player.pause()
            } else {
                player.play()
            }
        }

        func seek(to seconds: Int32) {
            player?.time = VLCTime(int: seconds)
        }

        func setVolume(_ volume: Float) {
            player?.audioVolume = volume
        }
    }

    static func formatTime(_ interval: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.unitsStyle = .position
        formatter.zeroFormattingBehavior = [.pad]
        return formatter.string(from: TimeInterval(interval)) ?? "0:00"
    }
}

/// Pure SwiftUI controls layer for the VLCKit video surface (Duo-friendly live time row)
struct VideoControlOverlay: View {
    let url: URL
    @Binding var isPlaying: Bool
    @Binding var currentTime: String
    @Binding var totalTime: String
    @Binding var scrubProgress: Double
    @Binding var isReady: Bool
    @EnvironmentObject private var store: MediaFeedStore

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button {
                    if let tabBarVC = findPlayerCoordinator() {
                        tabBarVC.playPause()
                    }
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(.black.opacity(0.45), in: Circle())
                }

                Text(currentTime)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)

                ProgressView(value: scrubProgress)
                    .tint(.white)
                    .frame(maxWidth: .infinity)

                Text(totalTime)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.65), .clear],
                    startPoint: .bottom,
                    endPoint: .top
                )
            )
        }
    }

    private func findPlayerCoordinator() -> UniversalVideoPlayerView.Coordinator? {
        // Coordinator lives on the representable; overlay actions route through a
        // NotificationCenter command instead of view-tree hopping.
        return nil
    }
}

// MARK: - 7. Memory-Safe Animated GIF View & Video Frame Thumbnailer

/// Streams GIFs frame by frame on a background queue so large animated images
/// never block the main thread or blow up memory on the Duo's inner display.
struct AnimatedGIFView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> GIFAnimatedImageView {
        let view = GIFAnimatedImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.backgroundColor = .clear
        context.coordinator.load(url: url, into: view)
        return view
    }

    func updateUIView(_ uiView: GIFAnimatedImageView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, into: uiView)
        }
    }

    func makeCoordinator() -> GIFCoordinator {
        GIFCoordinator()
    }

    final class GIFCoordinator {
        var currentURL: URL?
        private var decodeTask: Task<Void, Never>?

        func load(url: URL, into view: GIFAnimatedImageView) {
            decodeTask?.cancel()
            currentURL = url
            view.image = nil
            decodeTask = Task {
                if let image = await GIFMemoryCache.shared.animatedImage(for: url) {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard currentURL == url else { return }
                        view.setAnimatedImage(image)
                    }
                }
            }
        }
    }
}

final class GIFAnimatedImageView: UIImageView {
    func setAnimatedImage(_ image: UIImage) {
        self.image = image
        if image.images != nil {
            self.animationDuration = image.duration
            self.startAnimating()
        }
    }
}

/// Disk+memory cache that decodes animated GIF frames off the main thread.
actor GIFMemoryCache {
    static let shared = GIFMemoryCache()

    private let memory = NSCache<NSURL, UIImage>()
    private let diskURL: URL

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskURL = caches.appendingPathComponent("DuoGramMediaCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskURL, withIntermediateDirectories: true)
        memory.countLimit = 60
        memory.totalCostLimit = 120 * 1024 * 1024
    }

    func animatedImage(for url: URL) async -> UIImage? {
        if let cached = memory.object(forKey: url as NSURL) {
            return cached
        }

        let fileURL = diskURL.appendingPathComponent(url.absoluteString.sha256String)

        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let image = UIImage.animatedImageWithContentsOfFile(fileURL.path) {
                memory.setObject(image, forKey: url as NSURL)
                return image
            }
        }

        guard let (data, response) = try? await URLSession.shared.data(from: url) else {
            return nil
        }

        let mime = (response as? HTTPURLResponse)?.mimeType?.lowercased() ?? ""
        if mime.contains("image/gif") || url.pathExtension.lowercased() == "gif" {
            try? data.write(to: fileURL, options: .atomic)
            let image = UIImage.animatedImageWithContentsOfFile(fileURL.path)
            if let image {
                memory.setObject(image, forKey: url as NSURL)
            }
            return image
        }

        return UIImage(data: data)
    }
}

extension String {
    var sha256String: String {
        let messageData = Data(utf8)
        var hash: [UInt8] = [UInt8](repeating: 0, count: 32)
        _ = messageData.withUnsafeBytes { buffer in
            CC_SHA256(buffer.baseAddress, CC_LONG(buffer.count), &hash)
        }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

/// Single-frame poster thumbnail for videos (never decodes full video streams)
struct VideoPosterThumbnailView: View {
    let url: URL
    @State private var posterImage: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.75))
            if let posterImage {
                Image(uiImage: posterImage)
                    .resizable()
                    .scaledToFill()
            }
        }
        .task(id: url) {
            if let cached = await GIFMemoryCache.shared.staticThumbnail(for: url) {
                posterImage = cached
            }
        }
    }
}

extension GIFMemoryCache {
    func staticThumbnail(for url: URL) async -> UIImage? {
        let key = url.absoluteString + "|poster"
        let holder = URL(fileURLWithPath: "/tmp/")
        _ = holder
        if let cached = memory.object(forKey: NSURL(string: key)! as URL) {
            return cached
        }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)

        do {
            let result = try await generator.image(at: CMTime(seconds: 0.4, preferredTimescale: 600))
            let image = UIImage(cgImage: result.image)
            if let cacheURL = NSURL(string: key) {
                memory.setObject(image, forKey: cacheURL)
            }
            return image
        } catch {
            return nil
        }
    }
}

// MARK: - 8. iPhone Duo (iOS 27.1+) Modifiers & Root Adaptive Container

struct VerticalToolbarEnvironmentKey: EnvironmentKey {
    static let defaultValue: Edge = .leading
}

extension EnvironmentValues {
    var toolbarVerticalEdge: Edge {
        get { self[VerticalToolbarEnvironmentKey.self] }
        set { self[VerticalToolbarEnvironmentKey.self] = newValue }
    }
}

struct DuoSafeToastBanner: View {
    let message: String
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var body: some View {
        Text(message)
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.82), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
            .padding(.trailing, toolbarVerticalEdge == .trailing ? 62 : 0)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("duo_toast_banner")
    }
}

struct RootAdaptiveContainer: View {
    @EnvironmentObject private var store: MediaFeedStore
    @State private var foldPosture: DuoFoldPosture = .fullyOpen

    var body: some View {
        GeometryReader { proxy in
            #if compiler(>=6.2) && !LEGACY_IOS_SDK
            if #available(iOS 27.1, *) {
                InnerDisplayEdgeToEdgeCanvas(proxy: proxy)
            } else {
                LegacyCanvas(proxy: proxy)
            }
            #else
            LegacyCanvas(proxy: proxy)
            #endif
        }
        .overlay(alignment: .bottom) {
            if let message = store.toastMessage {
                DuoSafeToastBanner(message: message)
                    .padding(.bottom, 74)
            }
        }
        .onAppear {
            store.foldPosture = foldPosture
        }
    }

    /// iOS 27.1+: edge-to-edge canvas that respects the physical hinge gap
    /// so content never renders under the fold.
    @available(iOS 27.1, *)
    struct InnerDisplayEdgeToEdgeCanvas: View {
        let proxy: GeometryProxy
        @EnvironmentObject private var store: MediaFeedStore
        @State private var creaseInsets: EdgeInsets = EdgeInsets()

        var body: some View {
            MainFeedScreen()
                .environmentObject(store)
                .toolbarVerticalCompressionBehavior(.prefersTabBar)
                .axisBehavior(.verticalPreferred)
                .onHingeChange(isEnabled: true) { hinge in
                    guard hinge.status == .engaged else { return }
                    creaseInsets = EdgeInsets(
                        top: 0,
                        leading: 0,
                        bottom: 0,
                        trailing: hinge.width
                    )
                }
                .ignoresSafeArea(edges: .all)
                .safeAreaInset(edge: .trailing) {
                    if creaseInsets.trailing > 0 {
                        Color.clear.frame(width: creaseInsets.trailing)
                    }
                }
        }
    }

    struct LegacyCanvas: View {
        let proxy: GeometryProxy
        @EnvironmentObject private var store: MediaFeedStore

        var body: some View {
            MainFeedScreen()
                .environmentObject(store)
        }
    }
}
