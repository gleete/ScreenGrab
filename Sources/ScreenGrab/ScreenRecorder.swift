import ScreenCaptureKit
import AVFoundation
import AppKit

// MARK: - RecordingError

enum RecordingError: LocalizedError {
    case noDisplaySelected
    case setupFailed(String)
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .noDisplaySelected:
            return "No display found. Try clicking the menu bar icon to refresh."
        case .setupFailed(let m):
            return "Recording setup failed: \(m)"
        case .permissionDenied:
            return "Screen recording permission is required.\n\nOpen System Settings → Privacy & Security → Screen Recording and enable ScreenGrab."
        }
    }
}

// MARK: - ScreenRecorder

// @unchecked Sendable: thread safety is manually enforced — writerQueue serialises
// all AVAssetWriter state; @Published properties are only mutated on the main thread.
final class ScreenRecorder: NSObject, ObservableObject, @unchecked Sendable {

    static let shared = ScreenRecorder()

    // MARK: Published (main thread only)

    @Published var isRecording = false
    @Published var recordingDuration: TimeInterval = 0
    @Published var lastSavedURL: URL?
    @Published var errorMessage: String?
    @Published var hasPermission = false
    @Published var availableDisplays: [SCDisplay] = []
    @Published var selectedDisplay: SCDisplay?
    @Published var availableWindows: [SCWindow] = []
    @Published var selectedWindow: SCWindow?
    @Published var availableApplications: [SCRunningApplication] = []
    @Published var selectedApplication: SCRunningApplication?

    // MARK: Writer-queue owned (never touch from another queue)

    private let writerQueue = DispatchQueue(label: "com.screengrab.writer", qos: .userInitiated)
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var sessionStarted = false

    // MARK: Main-thread owned

    private var captureStream: SCStream?
    private var durationTimer: Timer?
    private var recordingStartTime: Date?

    private override init() {
        super.init()
        Task { await checkPermissions() }
    }

    // MARK: - Permissions

    func checkPermissions() async { await refreshContent() }

    func refreshContent() async {
        do {
            let content = try await SCShareableContent.current
            let myBundle = Bundle.main.bundleIdentifier ?? ""
            await MainActor.run {
                hasPermission = true
                availableDisplays = content.displays

                availableWindows = content.windows
                    .filter { $0.isOnScreen
                        && ($0.owningApplication?.bundleIdentifier ?? "") != myBundle
                        && $0.frame.width >= 100 && $0.frame.height >= 100 }
                    .sorted { ($0.owningApplication?.applicationName ?? "") < ($1.owningApplication?.applicationName ?? "") }

                let visibleBundles = Set(availableWindows.compactMap { $0.owningApplication?.bundleIdentifier })
                availableApplications = content.applications
                    .filter { $0.bundleIdentifier != myBundle && visibleBundles.contains($0.bundleIdentifier) }
                    .sorted { $0.applicationName < $1.applicationName }

                // validate / restore display
                if let cur = selectedDisplay,
                   !content.displays.contains(where: { $0.displayID == cur.displayID }) {
                    selectedDisplay = content.displays.first
                } else if selectedDisplay == nil {
                    selectedDisplay = content.displays.first
                }

                // validate window/app selections
                if let w = selectedWindow,
                   !availableWindows.contains(where: { $0.windowID == w.windowID }) {
                    selectedWindow = nil
                }
                if let a = selectedApplication,
                   !availableApplications.contains(where: { $0.bundleIdentifier == a.bundleIdentifier }) {
                    selectedApplication = nil
                }
            }
        } catch {
            NSLog("[ScreenGrab] refreshContent error: %@", error.localizedDescription)
            await MainActor.run { hasPermission = false }
        }
    }

    // MARK: - Recording Control

    func startRecording() async throws {
        guard !isRecording else { return }
        await refreshContent()
        guard hasPermission else { throw RecordingError.permissionDenied }
        try await _startRecording()
    }

    private func _startRecording() async throws {
        let settings = RecordingSettings.shared
        let outputURL = settings.generateOutputURL()

        // ── 1. Build filter and output dimensions from capture mode ──────────
        let filter: SCContentFilter
        let outW: Int
        let outH: Int

        switch settings.captureMode {
        case .display:
            guard let display = await MainActor.run(body: { selectedDisplay }) else {
                throw RecordingError.noDisplaySelected
            }
            (outW, outH) = outputDimensions(display: display, preset: settings.preset)
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])

        case .window:
            if let window = await MainActor.run(body: { selectedWindow }) {
                let scale = await MainActor.run {
                    NSScreen.screens.first(where: { $0.frame.intersects(window.frame) })?.backingScaleFactor ?? 2.0
                }
                (outW, outH) = windowOutputDimensions(window: window, scale: scale, preset: settings.preset)
                filter = SCContentFilter(desktopIndependentWindow: window)
            } else {
                // No window selected — fall back to full display
                guard let display = await MainActor.run(body: { selectedDisplay }) else { throw RecordingError.noDisplaySelected }
                (outW, outH) = outputDimensions(display: display, preset: settings.preset)
                filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            }

        case .application:
            guard let display = await MainActor.run(body: { selectedDisplay ?? availableDisplays.first }) else {
                throw RecordingError.noDisplaySelected
            }
            (outW, outH) = outputDimensions(display: display, preset: settings.preset)
            if let app = await MainActor.run(body: { selectedApplication }) {
                filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            } else {
                // No application selected — fall back to full display
                filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            }
        }

        // ── 2. Create AVAssetWriter ──────────────────────────────────────────
        try setupWriter(outputURL: outputURL, width: outW, height: outH, settings: settings)

        // ── 3. Configure SCStream ────────────────────────────────────────────
        // NOTE: startWriting() + startSession() are deferred to the first
        // *complete* frame callback (see handleVideoBuffer). This matches
        // Apple's recommended pattern and avoids the FigAssetWriter -16122
        // error that occurs when encoding is started before valid pixel data.
        let config = SCStreamConfiguration()
        config.width  = outW
        config.height = outH
        config.minimumFrameInterval = CMTime(
            value: 1, timescale: CMTimeScale(settings.frameRate)
        )
        // YUV 4:2:0 — native for H.264/HEVC; allows a zero-copy path into VideoToolbox
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = settings.showCursor
        config.scalesToFit = false

        if settings.captureAudio {
            config.capturesAudio = true
            config.sampleRate    = 48_000
            config.channelCount  = 2
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writerQueue)
        if settings.captureAudio {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: writerQueue)
        }

        // ── 4. Start capture — this is where permission errors surface ────────
        do {
            try await newStream.startCapture()
        } catch {
            cleanupWriter()
            // Surface the full error domain/code so the user (and logs) can see exactly what failed
            let ns = error as NSError
            NSLog("[ScreenGrab] startCapture failed: %@ (domain=%@ code=%d)",
                  error.localizedDescription, ns.domain, ns.code)
            throw error
        }

        // ── 5. Update UI ──────────────────────────────────────────────────────
        await MainActor.run {
            self.captureStream      = newStream
            self.isRecording        = true
            self.recordingStartTime = Date()
            self.startDurationTimer()
        }
    }

    func stopRecording() async throws {
        guard isRecording else { return }

        let cs = await MainActor.run { captureStream }
        try await cs?.stopCapture()

        await finishWriting()

        await MainActor.run {
            self.captureStream     = nil
            self.isRecording       = false
            self.stopDurationTimer()
            self.recordingDuration = 0
        }
    }

    // MARK: - Writer Setup

    private func setupWriter(
        outputURL: URL,
        width w: Int,
        height h: Int,
        settings: RecordingSettings
    ) throws {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        // Moov atom at front = instantly streamable on X.com / YouTube / social CDNs
        writer.shouldOptimizeForNetworkUse = true

        // Social Media: average bitrate for predictable upload sizes.
        // HEVC presets: constant quality — static frames cost almost nothing;
        // complex frames get the bits they need. Produces smaller files than
        // ABR for typical screen content which has many static intervals.
        var compressionProps: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey:    settings.frameRate,
            AVVideoMaxKeyFrameIntervalKey:        settings.frameRate * settings.preset.keyFrameIntervalSeconds,
            AVVideoMaxKeyFrameIntervalDurationKey: settings.preset.keyFrameIntervalSeconds,
            AVVideoAllowFrameReorderingKey:       settings.preset.allowsFrameReordering,
        ]

        if settings.preset == .socialMedia {
            compressionProps[AVVideoAverageBitRateKey] = settings.preset.averageBitRate
        } else {
            compressionProps[AVVideoQualityKey] = settings.preset.quality
        }

        switch settings.preset.codec {
        case .h264:
            compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        default:
            break
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey:   settings.preset.codec,
            AVVideoWidthKey:   w,
            AVVideoHeightKey:  h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey:   AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:      AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compressionProps,
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw RecordingError.setupFailed("AVAssetWriter rejected the video input settings.")
        }
        writer.add(vInput)

        var aInputRef: AVAssetWriterInput?
        if settings.captureAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey:         kAudioFormatMPEG4AAC,
                AVSampleRateKey:       48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey:   256_000,
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            if writer.canAdd(aInput) { writer.add(aInput); aInputRef = aInput }
        }

        writerQueue.sync {
            self.assetWriter    = writer
            self.videoInput     = vInput
            self.audioInput     = aInputRef
            self.sessionStarted = false
        }
    }

    /// Cancels any in-progress write and resets all writer-queue state.
    /// Call this whenever `startCapture()` or `startWriting()` fails.
    private func cleanupWriter() {
        writerQueue.sync {
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()
            self.assetWriter?.cancelWriting()
            self.assetWriter    = nil
            self.videoInput     = nil
            self.audioInput     = nil
            self.sessionStarted = false
        }
    }

    // MARK: - Finish Writing

    private func finishWriting() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writerQueue.async {
                guard let writer = self.assetWriter else {
                    DispatchQueue.main.async { cont.resume() }
                    return
                }

                // If no complete frame ever arrived, the writer is still in .unknown
                // state (startWriting was never called).  Cancel cleanly rather than
                // calling finishWriting on an unstarted writer (causes -16122).
                if writer.status == .unknown || writer.status == .failed || !self.sessionStarted {
                    writer.cancelWriting()
                    self.assetWriter    = nil
                    self.videoInput     = nil
                    self.audioInput     = nil
                    self.sessionStarted = false
                    DispatchQueue.main.async {
                        if writer.status == .failed, let err = writer.error {
                            self.errorMessage = err.localizedDescription
                        } else if !self.sessionStarted {
                            self.errorMessage = "No screen content was captured. Make sure Screen Recording permission is granted."
                        }
                        cont.resume()
                    }
                    return
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()

                writer.finishWriting {
                    let savedURL = writer.outputURL
                    let writeErr = writer.error

                    self.assetWriter    = nil
                    self.videoInput     = nil
                    self.audioInput     = nil
                    self.sessionStarted = false

                    DispatchQueue.main.async {
                        if writeErr == nil { self.lastSavedURL = savedURL }
                        if let err = writeErr { self.errorMessage = err.localizedDescription }
                        cont.resume()
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func outputDimensions(display: SCDisplay, preset: VideoPreset) -> (Int, Int) {
        let nW = Int(display.width)
        let nH = Int(display.height)

        guard let maxW = preset.maxWidth, nW > maxW else {
            return (nW & ~1, nH & ~1)
        }
        let scale = Double(maxW) / Double(nW)
        return (Int(Double(nW) * scale) & ~1, Int(Double(nH) * scale) & ~1)
    }

    private func windowOutputDimensions(window: SCWindow, scale: CGFloat, preset: VideoPreset) -> (Int, Int) {
        let nW = Int(window.frame.width  * scale)
        let nH = Int(window.frame.height * scale)
        guard let maxW = preset.maxWidth, nW > maxW else { return (nW & ~1, nH & ~1) }
        let s = Double(maxW) / Double(nW)
        return (Int(Double(nW) * s) & ~1, Int(Double(nH) * s) & ~1)
    }

    private func startDurationTimer() {
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartTime else { return }
            self.recordingDuration = Date().timeIntervalSince(start)
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
    }
}

// MARK: - SCStreamOutput

extension ScreenRecorder: SCStreamOutput {
    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .screen: handleVideoBuffer(sampleBuffer)
        case .audio:  handleAudioBuffer(sampleBuffer)
        default:      break
        }
    }

    nonisolated private func handleVideoBuffer(_ buffer: CMSampleBuffer) {
        guard let writer = assetWriter, let vInput = videoInput else { return }

        // SCStream delivers idle, blank, suspended and partial frames in addition
        // to complete ones.  Passing anything other than a .complete frame to the
        // H.264/HEVC encoder causes FigAssetWriter to fail internally (err -16122).
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                buffer, createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let statusRaw = first[SCStreamFrameInfo.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete
        else { return }

        // Start writing lazily on the first complete frame — per Apple's
        // recommended pattern from WWDC 2022 ScreenCaptureKit session.
        if writer.status == .unknown {
            guard writer.startWriting() else {
                let msg = writer.error?.localizedDescription ?? "AVAssetWriter.startWriting() failed"
                NSLog("[ScreenGrab] %@", msg)
                Task { @MainActor in self.errorMessage = msg }
                return
            }
        }

        if !sessionStarted {
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
        }

        if writer.status == .failed {
            let msg = writer.error?.localizedDescription ?? "AVAssetWriter entered failed state"
            NSLog("[ScreenGrab] Writer failed: %@", msg)
            Task { @MainActor in self.errorMessage = msg }
            return
        }

        guard writer.status == .writing, vInput.isReadyForMoreMediaData else { return }
        vInput.append(buffer)
    }

    nonisolated private func handleAudioBuffer(_ buffer: CMSampleBuffer) {
        guard sessionStarted,
              let writer = assetWriter,
              let aInput = audioInput,
              writer.status == .writing,
              aInput.isReadyForMoreMediaData
        else { return }
        aInput.append(buffer)
    }
}

// MARK: - SCStreamDelegate

extension ScreenRecorder: SCStreamDelegate {
    nonisolated func stream(_ scStream: SCStream, didStopWithError error: Error) {
        NSLog("[ScreenGrab] Stream stopped with error: %@", error.localizedDescription)
        Task { @MainActor in
            self.isRecording       = false
            self.errorMessage      = error.localizedDescription
            self.stopDurationTimer()
            self.recordingDuration = 0
        }
    }
}
