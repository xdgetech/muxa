import MuxaV2
import SwiftUI
import UniformTypeIdentifiers

/// What a Bot's field says: the Task that would need the image does not exist yet (ADR 0133).
let botTakesNoImages = "The Bot cannot take an image yet. Open a Task and add it to that Task's Chat."

extension View {
    /// An image pasted while the field is `focused`, or dropped on it, goes into
    /// `images`; text pastes as before. With a `refusal`, the user reads it and
    /// nothing is added. `others` gets dropped files that are no images.
    func pastesImages(into images: ComposerImages, focused: Bool, refusal: String? = nil, others: (([URL]) -> Void)? = nil) -> some View {
        modifier(ImagePaste(images: images, focused: focused, refusal: refusal, others: others))
    }

    /// Image files dropped here go into `images`, and other files to `others`.
    func dropsImages(into images: ComposerImages, refusal: String? = nil, others: (([URL]) -> Void)? = nil) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            images.drop(urls, refusal: refusal, others: others)
        }
    }
}

extension ComposerImages {
    /// False when none of the files was taken.
    @discardableResult
    func drop(_ urls: [URL], refusal: String?, others: (([URL]) -> Void)?) -> Bool {
        let isImage = { (url: URL) in UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
        let (files, rest) = (urls.filter(isImage), urls.filter { !isImage($0) })
        if !files.isEmpty { take(refusal: refusal) { files.map(ImageSource.file) } }
        if !rest.isEmpty {
            if let others { others(rest) } else { error = "Only images go with a message." }
        }
        return !files.isEmpty || others != nil
    }
}

#if os(macOS)
import AppKit

private struct ImagePaste: ViewModifier {
    let images: ComposerImages
    let focused: Bool
    let refusal: String?
    let others: (([URL]) -> Void)?
    @State private var keys = PasteKeys()

    func body(content: Content) -> some View {
        content
            .overlay { FileDropCover { images.drop($0, refusal: refusal, others: others) } }
            .onAppear { keys.start(images) }
            .onDisappear { keys.stop() }
            .onChange(of: focused, initial: true) { _, now in keys.focused = now }
            .onChange(of: refusal, initial: true) { _, now in keys.refusal = now }
    }
}

/// `⌘V` with an image on the clipboard. The text view under a SwiftUI field
/// handles `⌘V` itself and drops an image without a word.
@MainActor
private final class PasteKeys {
    var focused = false
    var refusal: String?
    private var monitor: Any?

    func start(_ images: ComposerImages) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.focused, Self.isPaste(event), event.window?.firstResponder is NSTextView,
                      let sources = NSPasteboard.general.imageSources else { return false }
                images.take(refusal: self.refusal) { sources }
                return true
            }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func isPaste(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "v"
    }
}

/// Takes files dropped on a field. The text view under it would write the
/// file's path on this Mac into the text, which means nothing on the host.
private struct FileDropCover: NSViewRepresentable {
    let drop: ([URL]) -> Bool

    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.registerForDraggedTypes([.fileURL])
        return view
    }

    func updateNSView(_ view: Target, context: Context) { view.drop = drop }

    final class Target: NSView {
        var drop: ([URL]) -> Bool = { _ in false }

        /// Clicks go to the field.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            return drop(files as? [URL] ?? [])
        }
    }
}

extension NSPasteboard {
    /// The images a paste takes; nil when the text goes in, or there is no image.
    var imageSources: [ImageSource]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        let files = readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if !files.isEmpty { return files.map(ImageSource.file) }
        // Another kind of file: its icon is on the clipboard too.
        if canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return nil }
        guard MessageImages.wins(files: false, text: string(forType: .string)) else { return nil }
        // An agent reads the first ones as they are.
        for type in [UTType.png, .jpeg, .gif, .webP, .heic, .tiff] {
            if let data = data(forType: PasteboardType(type.identifier)) { return [.data(data, name: nil)] }
        }
        return nil
    }
}
#else
import UIKit

private struct ImagePaste: ViewModifier {
    let images: ComposerImages
    let focused: Bool
    let refusal: String?
    let others: (([URL]) -> Void)?
    @State private var paste = FieldPaste()

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
                paste.editing = note.object as? UITextView
                // Focus can change after UIKit says the editing began.
                Task { if paste.focused { paste.attach() } }
            }
            .onChange(of: focused, initial: true) { _, now in
                paste.focused = now
                if now { paste.attach() }
            }
            .onChange(of: refusal, initial: true) { _, now in
                paste.images = images
                paste.refusal = now
            }
    }
}

/// Makes the text view under a SwiftUI field accept an image, by drop or paste.
@MainActor
private final class FieldPaste: NSObject, UITextPasteDelegate {
    weak var images: ComposerImages?
    weak var editing: UITextView?
    var focused = false
    var refusal: String?

    func attach() {
        guard let editing, editing.pasteDelegate !== self else { return }
        let accepted = UIPasteConfiguration(forAccepting: NSString.self)
        accepted.addAcceptableTypeIdentifiers([UTType.image.identifier])
        editing.pasteConfiguration = accepted
        editing.pasteDelegate = self
        PastingSubclass.apply(to: editing)
    }

    func pasteImages() {
        let providers = UIPasteboard.general.itemProviders
        images?.take(refusal: refusal) { await ImageItems.sources(of: providers) }
    }

    func textPasteConfigurationSupporting(_: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
        let provider = item.itemProvider
        guard ImageItems.isImage(provider),
              MessageImages.wins(files: false, text: provider.canLoadObject(ofClass: NSString.self) ? UIPasteboard.general.string : nil)
        else { return item.setDefaultResult() }
        item.setNoResult()
        images?.take(refusal: refusal) { await ImageItems.sources(of: [provider]) }
    }
}

/// A SwiftUI text view refuses Paste while the clipboard has an image and no
/// text, and has no API to change that. So this one view gets a subclass at run
/// time, as KVO does, which answers Paste for such a clipboard.
@MainActor
private enum PastingSubclass {
    private static let suffix = "_MuxaImagePaste"
    private static let canPerform = #selector(UIResponder.canPerformAction(_:withSender:))
    private static let paste = #selector(UIResponder.paste(_:))

    private static func imagesOnly(_ view: UITextView) -> FieldPaste? {
        guard let field = view.pasteDelegate as? FieldPaste, field.focused else { return nil }
        let board = UIPasteboard.general
        return board.hasImages && !board.hasStrings ? field : nil
    }

    static func apply(to view: UITextView) {
        guard let base = object_getClass(view) else { return }
        let name = NSStringFromClass(base)
        guard !name.hasSuffix(suffix) else { return }
        if let made = objc_getClass(name + suffix) as? AnyClass {
            object_setClass(view, made)
            return
        }
        guard let canBase = class_getInstanceMethod(base, canPerform), let pasteBase = class_getInstanceMethod(base, paste),
              let made = objc_allocateClassPair(base, name + suffix, 0) else { return }
        typealias Can = @convention(c) (UITextView, Selector, Selector, Any?) -> Bool
        typealias Paste = @convention(c) (UITextView, Selector, Any?) -> Void
        let superCan = unsafeBitCast(method_getImplementation(canBase), to: Can.self)
        let superPaste = unsafeBitCast(method_getImplementation(pasteBase), to: Paste.self)
        let can: @convention(block) (UITextView, Selector, Any?) -> Bool = { view, action, sender in
            MainActor.assumeIsolated { action == paste && imagesOnly(view) != nil } || superCan(view, canPerform, action, sender)
        }
        let pasted: @convention(block) (UITextView, Any?) -> Void = { view, sender in
            if let field = MainActor.assumeIsolated({ imagesOnly(view) }) {
                MainActor.assumeIsolated { field.pasteImages() }
            } else {
                superPaste(view, paste, sender)
            }
        }
        class_addMethod(made, canPerform, imp_implementationWithBlock(can), method_getTypeEncoding(canBase))
        class_addMethod(made, paste, imp_implementationWithBlock(pasted), method_getTypeEncoding(pasteBase))
        objc_registerClassPair(made)
        object_setClass(view, made)
    }
}

/// Images out of the clipboard's and a drop's items.
enum ImageItems {
    static func isImage(_ provider: NSItemProvider) -> Bool { provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) }

    @MainActor
    static func sources(of providers: [NSItemProvider]) async -> [ImageSource] {
        var sources: [ImageSource] = []
        for provider in providers where isImage(provider) {
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { continue }
            let name = provider.suggestedName
            let data: Data? = await withCheckedContinuation { done in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in done.resume(returning: data) }
            }
            // Empty data shows as an image that cannot be read.
            sources.append(.data(data ?? Data(), name: name))
        }
        return sources
    }
}
#endif
