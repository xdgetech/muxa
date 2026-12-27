import MuxaV2
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One Download All (ADR 0139): the zip is made in the temporary folder, then
/// the user picks where it goes, and the temporary file is removed.
@MainActor @Observable
final class OutputDownload {
    struct Ready: Identifiable {
        let id = UUID()
        let file: URL
    }

    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    /// Nil when none runs.
    private(set) var progress: Progress?
    private(set) var missing: [OutputZip.Missing] = []
    private(set) var error: String?
    /// iOS: the zip that the share sheet offers.
    var ready: Ready?
    private var work: Task<Void, Never>?

    func start(_ zip: OutputZip, read: @escaping @Sendable (OutputZip.Entry) async throws -> ReaderContent) {
        guard work == nil else { return }
        clearResult()
        progress = Progress(done: 0, total: zip.entries.count)
        work = Task {
            await make(zip, read: read)
            // A stopped one may end after the next began.
            if !Task.isCancelled { (work, progress) = (nil, nil) }
        }
    }

    /// The page shows it at once; the file being read ends on its own.
    func stop() {
        work?.cancel()
        (work, progress) = (nil, nil)
    }

    func clearResult() {
        missing = []
        error = nil
    }

    private func make(_ zip: OutputZip, read: @escaping @Sendable (OutputZip.Entry) async throws -> ReaderContent) async {
        var file: URL?
        do {
            // A folder of its own, as `ReaderFile.removeCopy` expects.
            let made = try ReaderFile(name: zip.name, data: Data()).writeCopy()
            file = made
            let written = try await zip.write(to: made, read: read) { @MainActor done in
                if !Task.isCancelled { self.progress?.done = done }
            }
            try Task.checkCancellation()
            missing = written.missing
            if written.saved == 0 {
                error = "No file could be read, so nothing was saved."
            } else {
                progress = nil
                #if os(macOS)
                try await Self.save(made)
                #else
                ready = Ready(file: made)
                return
                #endif
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = "Could not save the ZIP: \(error.localizedDescription) Try again." }
        }
        if let file { ReaderFile.removeCopy(file) }
    }

    #if os(macOS)
    private static func save(_ zip: URL) async throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = zip.lastPathComponent
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let response = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        guard response == .OK, let place = panel.url else { return }
        try await Task.detached {
            // The user agreed in the panel to replace a file of this name.
            try Data(contentsOf: zip, options: .mappedIfSafe).write(to: place, options: .atomic)
        }.value
    }
    #endif
}

/// Download All, or how far it is with Cancel.
struct OutputDownloadButton: View {
    let download: OutputDownload
    let start: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let progress = download.progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 48)
                Text("\(progress.done) of \(progress.total)")
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("thread.download.progress")
                Button("Cancel") { download.stop() }
                    .accessibilityIdentifier("thread.download.cancel")
            } else {
                Button("Download All", action: start)
                    .accessibilityIdentifier("thread.download")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.accent)
        .font(.system(size: 13))
        .onDisappear { download.stop() }
        #if os(iOS)
        .sheet(item: Bindable(download).ready) { ready in
            ShareSheet(file: ready.file) { download.ready = nil }
                .presentationDetents([.medium, .large])
                .onDisappear { ReaderFile.removeCopy(ready.file) }
        }
        #endif
    }
}

/// What the last download could not save, until the user closes it.
struct OutputDownloadResult: View {
    let download: OutputDownload

    var body: some View {
        if download.error != nil || !download.missing.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = download.error {
                        Text(error).foregroundStyle(Palette.text).accessibilityIdentifier("thread.download.error")
                    }
                    if !download.missing.isEmpty {
                        Text(download.missing.count == 1 ? "1 file is not in the ZIP:" : "\(download.missing.count) files are not in the ZIP:")
                            .foregroundStyle(Palette.text)
                            .accessibilityIdentifier("thread.download.missing")
                        ForEach(Array(download.missing.enumerated()), id: \.offset) { _, m in
                            // The host's own words often name the file.
                            Text(m.reason.contains(m.path) ? m.reason : "\(m.path): \(m.reason)").foregroundStyle(Palette.textSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)
                Button("Close", systemImage: "xmark") { download.clearResult() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("thread.download.close")
            }
            .font(.system(size: 13))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(radius: 10, border: true)
        }
    }
}

#if os(iOS)
/// `ShareLink` needs a tap of its own; this one opens when the zip is ready.
private struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in done() }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
#endif
