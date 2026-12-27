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

    func updateUIView(_ uiView: UIImageView, context: Context) {
        if uiView.accessibilityIdentifier != url.absoluteString {
            loadGIF(into: uiView)
        }
    }

    private func loadGIF(into imageView: UIImageView) {
        let targetURL = url
        imageView.accessibilityIdentifier = targetURL.absoluteString
        Task.detached(priority: .userInitiated) {
            guard let (data, _) = try? await URLSession.shared.data(from: targetURL),
                  let animated = Self.decodeAnimatedGIF(data: data) else {
                return
            }
            await MainActor.run {
                if imageView.accessibilityIdentifier == targetURL.absoluteString {
                    imageView.image = animated
                }
            }
        }
    }

    private static func decodeAnimatedGIF(data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var frames: [UIImage] = []
        var totalDuration: Double = 0

        for i in 0..<count {
            if let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) {
                frames.append(UIImage(cgImage: cgImage))
                totalDuration += frameDuration(at: i, source: source)
            }
        }

        if totalDuration <= 0 { totalDuration = Double(frames.count) * 0.1 }
        return UIImage.animatedImage(with: frames, duration: totalDuration)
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
