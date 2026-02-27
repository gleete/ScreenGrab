import SwiftUI
import AppKit
import Combine

@main
struct ScreenGrabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The menu bar is managed entirely by AppDelegate via NSStatusItem.
        // A Settings placeholder scene is required so SwiftUI doesn't complain
        // about an empty App on macOS — it's never shown.
        Settings { EmptyView() }
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let recorder = ScreenRecorder.shared

        // ── Status item ──────────────────────────────────────────────────────
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = statusItem.button!
        button.image = templateIcon("record.circle")
        button.target = self
        button.action = #selector(togglePopover)

        // ── Popover ──────────────────────────────────────────────────────────
        let host = NSHostingController(
            rootView: MenuBarView()
                .environmentObject(recorder)
                .environmentObject(RecordingSettings.shared)
        )
        // Let SwiftUI drive the popover size as the content changes
        // (e.g. switching between main view and settings view).
        host.sizingOptions = .preferredContentSize

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = host

        // ── Icon: react to recording / error state ───────────────────────────
        // NSStatusBarButton.contentTintColor + isTemplate=false is the AppKit-
        // idiomatic way to show a genuinely coloured icon in the menu bar.
        // SwiftUI's MenuBarExtra label treats its content as a template image,
        // so foregroundStyle(.red) has no effect there.
        recorder.$isRecording
            .combineLatest(recorder.$errorMessage)
            .receive(on: RunLoop.main)
            .sink { [weak self] isRecording, errorMsg in
                self?.updateIcon(isRecording: isRecording, hasError: errorMsg != nil)
            }
            .store(in: &cancellables)

        // ── Hotkey ──────────────────────────────────────────────────────────
        HotkeyManager.shared.onToggleRecording = {
            Task {
                do {
                    if recorder.isRecording { try await recorder.stopRecording() }
                    else { try await recorder.startRecording() }
                } catch {
                    await MainActor.run { recorder.errorMessage = error.localizedDescription }
                }
            }
        }
        HotkeyManager.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.stop()

        let rec = ScreenRecorder.shared
        if rec.isRecording {
            let sema = DispatchSemaphore(value: 0)
            Task { try? await rec.stopRecording(); sema.signal() }
            _ = sema.wait(timeout: .now() + 5)
        }
    }

    // MARK: - Popover

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Icon

    private func updateIcon(isRecording: Bool, hasError: Bool) {
        guard let button = statusItem.button else { return }
        button.contentTintColor = nil
        if hasError {
            button.image = coloredIcon("exclamationmark.circle.fill", color: .orange)
        } else if isRecording {
            button.image = coloredIcon("record.circle", color: .red)
        } else {
            button.image = templateIcon("record.circle")
        }
    }

    /// Bakes colour directly into the NSImage via palette configuration so the
    /// status item renders it in the chosen colour regardless of template treatment.
    private func coloredIcon(_ name: String, color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(paletteColors: [color])
        let img = (NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)) ?? NSImage()
        img.isTemplate = false
        return img
    }

    /// Template icon — adapts automatically to light / dark menu bar.
    private func templateIcon(_ name: String) -> NSImage {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        img.isTemplate = true
        return img
    }
}
