import MuxaV2
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// An image or a copied file pasted while the field is `focused`, or a file
    /// dropped on it, goes into `images`; text pastes as before. What the
    /// recipient does not take is not added, and the user reads why.
    func pastesImages(into images: ComposerImages, focused: Bool, _ takes: BotTakes) -> some View {
        modifier(ImagePaste(images: images, focused: focused, takes: takes))
    }

    /// Files dropped here go into `images`.
    func dropsImages(into images: ComposerImages, _ takes: BotTakes) -> some View {
        dropDestination(for: URL.self) { urls, _ in images.drop(urls, takes) }
    }
}

extension ComposerImages {
    /// False when there was nothing to take.
    @discardableResult
    func drop(_ urls: [URL], _ takes: BotTakes) -> Bool {
        guard !urls.isEmpty else { return false }
        take(takes) { urls.map(ImageSource.file) }
        return takes != .nothing
    }
}

#if os(macOS)
import AppKit

private struct ImagePaste: ViewModifier {
    let images: ComposerImages
    let focused: Bool
    let takes: BotTakes
    @State private var keys = PasteKeys()

    func body(content: Content) -> some View {
        content
            .overlay { FileDropCover { images.drop($0, takes) } }
            .onAppear { keys.start() }
            .onChange(of: ObjectIdentifier(images), initial: true) { keys.images = images }
            .onDisappear { keys.stop() }
            .onChange(of: focused, initial: true) { _, now in keys.focused = now }
            .onChange(of: takes, initial: true) { _, now in keys.takes = now }
    }
}

/// `⌘V` with an image or a file on the clipboard. The text view under a SwiftUI
/// field handles `⌘V` itself: it drops an image without a word, and writes a
/// file's name.
@MainActor
private final class PasteKeys {
    var focused = false
    var takes = BotTakes.nothing
    weak var images: ComposerImages?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let images = self.images, self.focused, Self.isPaste(event), event.window?.firstResponder is NSTextView,
                      let sources = NSPasteboard.general.imageSources else { return false }
                images.take(self.takes) { sources }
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
    /// The files or the image a paste takes; nil when the text goes in.
    var imageSources: [ImageSource]? {
        // A file's name and icon are on the clipboard too.
        let files = readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return files.map(ImageSource.file) }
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
    let takes: BotTakes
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
            .onChange(of: ObjectIdentifier(images), initial: true) { paste.images = images }
            .onChange(of: takes, initial: true) { _, now in paste.takes = now }
    }
}

/// Makes the text view under a SwiftUI field accept an image or a file, by drop or paste.
@MainActor
private final class FieldPaste: NSObject, UITextPasteDelegate {
    weak var images: ComposerImages?
    weak var editing: UITextView?
    var focused = false
    var takes = BotTakes.nothing

    func attach() {
        guard let editing, editing.pasteDelegate !== self else { return }
        let accepted = UIPasteConfiguration(forAccepting: NSString.self)
        accepted.addAcceptableTypeIdentifiers([UTType.image.identifier, UTType.fileURL.identifier, UTType.data.identifier])
        editing.pasteConfiguration = accepted
        editing.pasteDelegate = self
        PastingSubclass.apply(to: editing)
    }

    func pasteImages() {
        let providers = UIPasteboard.general.itemProviders
        images?.take(takes) { await ImageItems.sources(of: providers) }
    }

    func textPasteConfigurationSupporting(_: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
        let provider = item.itemProvider
        let text = { provider.canLoadObject(ofClass: NSString.self) ? UIPasteboard.general.string : nil }
        guard ImageItems.isFile(provider) || (ImageItems.isImage(provider) && MessageImages.wins(files: false, text: text()))
        else { return item.setDefaultResult() }
        item.setNoResult()
        images?.take(takes) { await ImageItems.sources(of: [provider]) }
    }
}

/// A SwiftUI text view refuses Paste while the clipboard has an image or a file
/// and no text, and has no API to change that. So this one view gets a subclass at run
/// time, as KVO does, which answers Paste for such a clipboard.
@MainActor
private enum PastingSubclass {
    private static let suffix = "_MuxaImagePaste"
    private static let canPerform = #selector(UIResponder.canPerformAction(_:withSender:))
    private static let paste = #selector(UIResponder.paste(_:))

    private static func filesOnly(_ view: UITextView) -> FieldPaste? {
        guard let field = view.pasteDelegate as? FieldPaste, field.focused else { return nil }
        return ImageItems.onClipboard && !UIPasteboard.general.hasStrings ? field : nil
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
            MainActor.assumeIsolated { action == paste && filesOnly(view) != nil } || superCan(view, canPerform, action, sender)
        }
        let pasted: @convention(block) (UITextView, Any?) -> Void = { view, sender in
            if let field = MainActor.assumeIsolated({ filesOnly(view) }) {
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

/// Images and files out of the clipboard's and a drop's items.
enum ImageItems {
    static func isImage(_ provider: NSItemProvider) -> Bool { provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) }

    /// A file that another app copied, such as a PDF. Copied text and web
    /// addresses are data too, and are none.
    static func isFile(_ provider: NSItemProvider) -> Bool {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return true }
        return !isImage(provider) && fileType(provider) != nil
            && !provider.canLoadObject(ofClass: NSString.self) && !provider.canLoadObject(ofClass: NSURL.self)
    }

    /// Asks only what kinds the clipboard holds, which shows no paste alert.
    @MainActor
    static var onClipboard: Bool { UIPasteboard.general.itemProviders.contains { isImage($0) || isFile($0) } }

    private static func fileType(_ provider: NSItemProvider) -> String? {
        provider.registeredTypeIdentifiers.first {
            guard let type = UTType($0) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url) && !type.conforms(to: .rtf)
        }
    }

    @MainActor
    static func sources(of providers: [NSItemProvider]) async -> [ImageSource] {
        var sources: [ImageSource] = []
        for provider in providers where isImage(provider) || isFile(provider) {
            let image = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            if let type = image ?? fileType(provider) {
                sources.append(.data(await load(provider, type), name: name(provider, type)))
            } else if let data = await load(provider, UTType.fileURL.identifier), let url = URL(dataRepresentation: data, relativeTo: nil) {
                sources.append(.file(url))
            } else {
                sources.append(.data(nil, name: provider.suggestedName))
            }
        }
        return sources
    }

    @MainActor
    private static func load(_ provider: NSItemProvider, _ type: String) async -> Data? {
        await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in done.resume(returning: data) }
        }
    }

    /// iOS often leaves the extension out of the name.
    private static func name(_ provider: NSItemProvider, _ type: String) -> String? {
        guard let ext = UTType(type)?.preferredFilenameExtension else { return provider.suggestedName }
        guard let name = provider.suggestedName else { return isImage(provider) ? nil : "file.\(ext)" }
        return UTType(filenameExtension: (name as NSString).pathExtension).map { !$0.isDynamic } == true ? name : "\(name).\(ext)"
    }
}
#endif
