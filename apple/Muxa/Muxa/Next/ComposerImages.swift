import ImageIO
import MuxaV2
import SwiftUI
import UniformTypeIdentifiers

/// An image the user pasted, dropped or picked, before it is read.
enum ImageSource {
    case file(URL)
    case data(Data, name: String?)
}

/// Who gets a message with images. A Task has a place for them. A Workspace Bot
/// may not run yet, so its host keeps them until the message goes (ADR 0134).
enum ImageRecipient: Equatable {
    case task(String)
    case bot(HostRef)
}

/// The images that go with the next message of a field (ADR 0133). They stay on
/// this device until the user sends.
@MainActor
@Observable
final class ComposerImages {
    struct Picked: Identifiable {
        let id = UUID()
        let name: String
        let data: Data
        let thumbnail: CGImage?
    }

    private(set) var picked: [Picked] = []
    /// From the first upload until the message went, or did not.
    private(set) var sending = false
    /// A large photo is still being read: a send now would leave it behind.
    var reading: Bool { reads > 0 }
    private var reads = 0
    /// Nothing can be sent now.
    var busy: Bool { sending || reading }
    var error: String?
    /// What is on the host already: another try after a failure uploads nothing twice.
    @ObservationIgnored private var uploaded: [UUID: (recipient: ImageRecipient, name: String)] = [:]

    var isEmpty: Bool { picked.isEmpty }

    /// Reads what the user pasted, dropped or picked. It counts as `reading` at
    /// once, so that no send comes in between.
    func take(refusal: String? = nil, _ load: @escaping () async -> [ImageSource]) {
        guard !sending else { return }
        if let refusal { return error = refusal }
        reads += 1
        Task {
            defer { reads -= 1 }
            await add(load())
        }
    }

    private func add(_ sources: [ImageSource]) async {
        error = nil
        let now = Date.now
        for (n, source) in sources.enumerated() {
            let number = picked.count + 1
            let read = await Task.detached { Self.read(source, at: now, number: number) }.value
            switch read {
            case .success(let image): picked.append(image)
            case .failure(let unreadable): error = unreadable.message(of: n + 1)
            }
        }
    }

    func remove(_ id: UUID) {
        guard !sending else { return }
        picked.removeAll { $0.id == id }
        uploaded[id] = nil
        error = nil
    }

    /// Uploads the images, then `deliver`s one message: the text and the names a
    /// Bot's host asks for. False when anything failed: then nothing was sent,
    /// and the images stay for another try.
    func send(_ text: String, to recipient: ImageRecipient, model: NextModel, deliver: (String, [String]) async -> Bool) async -> Bool {
        guard !busy else { return false }
        // The field stays as it is: there is nothing to upload.
        if picked.isEmpty { return await deliver(text, []) }
        sending = true
        error = nil
        defer { sending = false }
        var sent: [String] = []
        for image in picked {
            if let known = uploaded[image.id], known.recipient == recipient {
                sent.append(known.name)
                continue
            }
            model.requestError = nil
            guard let name = await upload(image, to: recipient, model) else {
                error = "Not sent. \(image.name) could not be uploaded: \(model.requestError ?? "try again")"
                model.requestError = nil
                return false
            }
            uploaded[image.id] = (recipient, name)
            sent.append(name)
        }
        let went = switch recipient {
        case .task: await deliver(MessageImages.message(text, paths: sent), [])
        case .bot: await deliver(text, sent)
        }
        guard went else { return false }
        picked = []
        uploaded = [:]
        return true
    }

    private func upload(_ image: Picked, to recipient: ImageRecipient, _ model: NextModel) async -> String? {
        switch recipient {
        case .task(let terminal): await model.uploadFile(image.data, name: image.name, to: terminal)
        case .bot(let host): await model.keepImage(image.data, name: image.name, on: host)
        }
    }

    private struct Unreadable: Error {
        let name: String?
        func message(of number: Int) -> String { "\(name ?? "Image \(number)") is not an image that can be read." }
    }

    private nonisolated static func read(_ source: ImageSource, at date: Date, number: Int) -> Result<Picked, Unreadable> {
        let given: String?
        let data: Data?
        switch source {
        case .data(let d, let name): (data, given) = (d, name)
        case .file(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            (data, given) = (try? Data(contentsOf: url), url.lastPathComponent)
        }
        guard let data, let photo = UploadPhoto(data) else { return .failure(Unreadable(name: given)) }
        let name = MessageImages.name(given, ext: photo.ext, at: date, number: number)
        return .success(Picked(name: name, data: photo.data, thumbnail: thumbnail(photo.data)))
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// The images over a message field, each with a button that takes it out, and why they did not go.
struct ImageStrip: View {
    let images: ComposerImages

    var body: some View {
        if !images.isEmpty || images.reading {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(images.picked.enumerated()), id: \.element.id) { n, image in tile(image, n) }
                    if images.busy {
                        ProgressView().controlSize(.small)
                        Text(images.sending ? "Sending…" : "Reading…").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                    }
                }
                .padding(.top, 6)
            }
        }
        if let error = images.error {
            Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("image.error")
        }
    }

    private func tile(_ image: ComposerImages.Picked, _ n: Int) -> some View {
        Group {
            if let thumbnail = image.thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(width: 64, height: 64)
        .background(Palette.raised)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
        .opacity(images.sending ? 0.5 : 1)
        .accessibilityElement()
        .accessibilityLabel(image.name)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("image.\(n)")
        .overlay(alignment: .topTrailing) {
            Button { images.remove(image.id) } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Palette.text, Palette.raised)
                    .font(.system(size: 18))
                    // A finger's size, over the thumbnail's corner.
                    .frame(width: 32, height: 32, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .disabled(images.sending)
            .accessibilityLabel("Remove \(image.name)")
            .accessibilityIdentifier("image.remove.\(n)")
        }
        .help(image.name)
    }
}
