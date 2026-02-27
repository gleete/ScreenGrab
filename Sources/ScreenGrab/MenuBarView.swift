import SwiftUI
import AppKit
import ScreenCaptureKit

// MARK: - MenuBarView

struct MenuBarView: View {
    @EnvironmentObject private var recorder: ScreenRecorder
    @EnvironmentObject private var settings: RecordingSettings
    @State private var showSettings = false
    @State private var pulse = false

    var body: some View {
        // Inline navigation: swap main ↔ settings inside the same panel.
        // A sheet inside MenuBarExtra steals focus and closes the panel;
        // inline view switching keeps the panel open the whole time.
        Group {
            if showSettings {
                SettingsView(onDone: { showSettings = false })
                    .environmentObject(settings)
                    .environmentObject(recorder)
            } else {
                mainContent
            }
        }
        .alert(
            "Recording Error",
            isPresented: Binding(
                get: { recorder.errorMessage != nil },
                set: { if !$0 { recorder.errorMessage = nil } }
            )
        ) {
            Button("OK") { recorder.errorMessage = nil }
            if !recorder.hasPermission {
                Button("Open Privacy Settings") { openPrivacySettings() }
            }
        } message: {
            Text(recorder.errorMessage ?? "")
        }
    }

    // MARK: Main content

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusHeader
            Divider()
            recordButton
            Divider()
            if recorder.lastSavedURL != nil { lastRecordingButton; Divider() }
            settingsButton
            Divider()
            quitButton
        }
        .frame(width: 290)
    }

    // MARK: Sub-views

    private var statusHeader: some View {
        HStack(spacing: 8) {
            if recorder.isRecording {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                    .scaleEffect(pulse ? 1.3 : 0.7)
                    .opacity(pulse ? 1.0 : 0.5)
                    .animation(
                        .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                        value: pulse
                    )
                    .onAppear { pulse = true }
                    .onDisappear { pulse = false }

                Text(formatDuration(recorder.recordingDuration))
                    .font(.system(.body, design: .monospaced).bold())
                    .foregroundStyle(.red)

                Spacer()

                Text(settings.preset.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "record.circle")
                    .foregroundStyle(.secondary)
                Text("ScreenGrab")
                    .fontWeight(.medium)
                Spacer()
                Text(settings.preset.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var recordButton: some View {
        Button(action: toggleRecording) {
            HStack {
                Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle.fill")
                    .font(.title3)
                    .foregroundStyle(recorder.isRecording ? .red : .primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(recorder.isRecording ? "Stop Recording" : "Start Recording")
                        .fontWeight(.medium)
                    if !recorder.isRecording {
                        Text("⌃ ⌥ ⌘ R")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(recorder.isRecording ? Color.red.opacity(0.08) : Color.clear)
    }

    private var lastRecordingButton: some View {
        Button(action: revealLastRecording) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show Last Recording")
                    if let url = recorder.lastSavedURL {
                        Text(url.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var settingsButton: some View {
        Button(action: { showSettings = true }) {
            HStack(spacing: 8) {
                Image(systemName: "gear")
                    .foregroundStyle(.secondary)
                Text("Settings…")
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var quitButton: some View {
        Button(action: { NSApplication.shared.terminate(nil) }) {
            HStack {
                Text("Quit ScreenGrab")
                Spacer()
                Text("⌘ Q")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions

    private func toggleRecording() {
        Task {
            do {
                if recorder.isRecording {
                    try await recorder.stopRecording()
                } else {
                    try await recorder.startRecording()
                }
            } catch {
                await MainActor.run {
                    recorder.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func revealLastRecording() {
        guard let url = recorder.lastSavedURL else { return }
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Helpers

    private func formatDuration(_ t: TimeInterval) -> String {
        let h = Int(t) / 3600
        let m = (Int(t) % 3600) / 60
        let s = Int(t) % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}

// MARK: - SettingsView

struct SettingsView: View {
    /// Called when the user taps Done — switches back to the main menu view.
    let onDone: () -> Void

    @EnvironmentObject private var settings: RecordingSettings
    @EnvironmentObject private var recorder: ScreenRecorder

    var body: some View {
        VStack(spacing: 0) {
            // Title bar
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    onDone()
                }
                .keyboardShortcut(.return)
            }
            .padding()

            Divider()

            Form {
                // ── Video ──────────────────────────────────────────────
                Section {
                    Picker("Preset", selection: $settings.preset) {
                        ForEach(VideoPreset.allCases) { preset in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.rawValue)
                                    .fontWeight(.medium)
                                Text(preset.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(preset)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    Picker("Frame rate", selection: $settings.frameRate) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .pickerStyle(.segmented)

                    Toggle("Show cursor in recording", isOn: $settings.showCursor)

                } header: {
                    Label("Video", systemImage: "video")
                }

                // ── Audio ──────────────────────────────────────────────
                Section {
                    Toggle("Capture system audio", isOn: $settings.captureAudio)
                } header: {
                    Label("Audio", systemImage: "speaker.wave.2")
                }

                // ── Capture Target ─────────────────────────────────────
                Section {
                    Picker("Capture", selection: $settings.captureMode) {
                        Text("Display").tag(CaptureMode.display)
                        Text("Window").tag(CaptureMode.window)
                        Text("Application").tag(CaptureMode.application)
                    }
                    .pickerStyle(.segmented)

                    switch settings.captureMode {
                    case .display:
                        if recorder.availableDisplays.isEmpty {
                            Text("No displays found — check Screen Recording permission")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Display", selection: $recorder.selectedDisplay) {
                                ForEach(recorder.availableDisplays, id: \.displayID) { display in
                                    Text("Display \(display.displayID)  (\(display.width) × \(display.height) px)")
                                        .tag(Optional(display))
                                }
                            }
                        }
                    case .window:
                        if recorder.availableWindows.isEmpty {
                            Text("No windows found — make sure other apps are open")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Window", selection: $recorder.selectedWindow) {
                                Text("None").tag(Optional<SCWindow>.none)
                                ForEach(recorder.availableWindows, id: \.windowID) { w in
                                    Text(windowLabel(w)).tag(Optional(w))
                                }
                            }
                        }
                    case .application:
                        if recorder.availableApplications.isEmpty {
                            Text("No applications found — make sure other apps are open")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Application", selection: $recorder.selectedApplication) {
                                Text("None").tag(Optional<SCRunningApplication>.none)
                                ForEach(recorder.availableApplications, id: \.bundleIdentifier) { app in
                                    Text(app.applicationName).tag(Optional(app))
                                }
                            }
                        }
                    }
                } header: {
                    Label("Capture Target", systemImage: "rectangle.dashed")
                }

                // ── Output ─────────────────────────────────────────────
                Section {
                    HStack {
                        Text(settings.outputDirectory.path(percentEncoded: false))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Change…", action: chooseOutputDirectory)
                    }
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(settings.outputDirectory)
                    }
                } header: {
                    Label("Save recordings to", systemImage: "folder")
                }

                // ── Shortcuts ──────────────────────────────────────────
                Section {
                    LabeledContent("Start / Stop recording", value: "⌃ ⌥ ⌘ R")
                } header: {
                    Label("Keyboard Shortcuts", systemImage: "keyboard")
                }
            }
            .formStyle(.grouped)
            .onAppear { Task { await recorder.refreshContent() } }
        }
        .frame(width: 440, height: 620)
    }

    private func windowLabel(_ w: SCWindow) -> String {
        let app = w.owningApplication?.applicationName ?? "Unknown"
        guard let title = w.title, !title.isEmpty, title != app else { return app }
        return "\(app) — \(title)"
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories    = true
        panel.canChooseFiles          = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder for ScreenGrab recordings"
        panel.prompt  = "Choose"
        panel.directoryURL = settings.outputDirectory

        if panel.runModal() == .OK, let url = panel.url {
            settings.outputDirectory = url
        }
    }
}
