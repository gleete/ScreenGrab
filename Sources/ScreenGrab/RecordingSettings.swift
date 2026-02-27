import Foundation
import AVFoundation

// MARK: - CaptureMode

enum CaptureMode: String, CaseIterable {
    case display     = "Display"
    case window      = "Window"
    case application = "Application"
}

// MARK: - Video Preset

/// Recording quality presets. Social Media uses H.264 MP4 — universally accepted
/// by X.com, YouTube, Instagram, TikTok. High Quality and Near Lossless use HEVC
/// for excellent compression at higher fidelity.
enum VideoPreset: String, CaseIterable, Identifiable {
    case socialMedia  = "Social Media"
    case highQuality  = "High Quality"
    case nearLossless = "Near Lossless"

    var id: String { rawValue }

    var codec: AVVideoCodecType {
        switch self {
        case .socialMedia:              return .h264
        case .highQuality, .nearLossless: return .hevc
        }
    }

    /// Cap horizontal resolution. nil = use display's native pixel width.
    var maxWidth: Int? {
        switch self {
        case .socialMedia: return 1920   // 1080p — X.com sweet spot
        default:           return nil    // 4 K or whatever the display is
        }
    }

    /// VideoToolbox constant-quality factor (0 = worst, 1 = best).
    /// HEVC presets use constant quality rather than average bitrate: static
    /// frames cost almost nothing, active frames get the bits they need.
    /// Social Media uses average bitrate instead for predictable upload sizes.
    var quality: Float {
        switch self {
        case .socialMedia:  return 0.65  // unused — ABR used for social
        case .highQuality:  return 0.60  // excellent for screen content
        case .nearLossless: return 0.75  // visually lossless for screen
        }
    }

    /// Average bitrate cap used only for the Social Media preset.
    /// Predictable file size matters more than per-frame efficiency for uploads.
    var averageBitRate: Int { 4_000_000 }  // 4 Mbps → ~60 MB / 2 min

    /// Max seconds between keyframes. 10 s is fine for screen recordings —
    /// keyframes are 20–100× larger than inter-frames for screen content.
    var keyFrameIntervalSeconds: Int {
        switch self {
        case .socialMedia:  return 2   // shorter for CDN seek compatibility
        default:            return 10
        }
    }

    /// Disable B-frames only for social presets — CDNs (X.com, YouTube ingest)
    /// require baseline/main profiles without frame reordering. B-frames
    /// improve HEVC compression ~20 % with no quality cost for local files.
    var allowsFrameReordering: Bool {
        self != .socialMedia
    }

    var subtitle: String {
        switch self {
        case .socialMedia:
            return "1080p H.264 · ~60 MB/2 min · optimised for X, YouTube & social"
        case .highQuality:
            return "4K HEVC · constant quality · smaller files on static content"
        case .nearLossless:
            return "4K HEVC · visually lossless · minimal bitrate on static content"
        }
    }
}

// MARK: - RecordingSettings

final class RecordingSettings: ObservableObject {
    static let shared = RecordingSettings()

    // Each property auto-saves to UserDefaults the moment it changes.
    // The `loaded` flag prevents redundant saves during initialisation.
    @Published var captureMode: CaptureMode = .display       { didSet { autosave() } }
    @Published var preset: VideoPreset = .socialMedia        { didSet { autosave() } }
    @Published var frameRate: Int = 60                       { didSet { autosave() } }
    @Published var captureAudio: Bool = true                 { didSet { autosave() } }
    @Published var showCursor: Bool = true                   { didSet { autosave() } }
    @Published var outputDirectory: URL = RecordingSettings.defaultOutputDirectory() {
        didSet { ensureOutputDirectoryExists(); autosave() }
    }

    private var loaded = false

    private init() {
        load()
        ensureOutputDirectoryExists()
        loaded = true
    }

    // MARK: Persistence

    private func autosave() {
        guard loaded else { return }
        save()
    }

    func save() {
        let ud = UserDefaults.standard
        ud.set(captureMode.rawValue, forKey: Keys.captureMode)
        ud.set(preset.rawValue,      forKey: Keys.preset)
        ud.set(frameRate,            forKey: Keys.frameRate)
        ud.set(captureAudio,         forKey: Keys.captureAudio)
        ud.set(showCursor,           forKey: Keys.showCursor)
        ud.set(outputDirectory.path, forKey: Keys.outputDirectory)
    }

    private func load() {
        let ud = UserDefaults.standard

        if let raw = ud.string(forKey: Keys.captureMode),
           let cm = CaptureMode(rawValue: raw) {
            captureMode = cm
        }

        if let raw = ud.string(forKey: Keys.preset),
           let p = VideoPreset(rawValue: raw) {
            preset = p
        }

        let fr = ud.integer(forKey: Keys.frameRate)
        frameRate = fr > 0 ? fr : 60

        // captureAudio defaults to true — only override if explicitly saved
        if ud.object(forKey: Keys.captureAudio) != nil {
            captureAudio = ud.bool(forKey: Keys.captureAudio)
        }
        if ud.object(forKey: Keys.showCursor) != nil {
            showCursor = ud.bool(forKey: Keys.showCursor)
        }

        if let path = ud.string(forKey: Keys.outputDirectory) {
            outputDirectory = URL(fileURLWithPath: path)
        }
    }

    private func ensureOutputDirectoryExists() {
        try? FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )
    }

    // MARK: Helpers

    func generateOutputURL() -> URL {
        ensureOutputDirectoryExists()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "ScreenGrab_\(fmt.string(from: Date())).mp4"
        return outputDirectory.appendingPathComponent(name)
    }

    private static func defaultOutputDirectory() -> URL {
        let movies = FileManager.default
            .urls(for: .moviesDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies")
        return movies.appendingPathComponent("ScreenGrab")
    }

    private enum Keys {
        static let captureMode     = "captureMode"
        static let preset          = "preset"
        static let frameRate       = "frameRate"
        static let captureAudio    = "captureAudio"
        static let showCursor      = "showCursor"
        static let outputDirectory = "outputDirectory"
    }
}
