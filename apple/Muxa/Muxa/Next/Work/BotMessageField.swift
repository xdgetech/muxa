import MuxaV2
import SwiftUI

/// Where a line to a Workspace's Bot goes.
enum MessageTarget: Equatable {
    /// The host finds the place (ADR 0128).
    case anywhere
    case project(ProjectPlace)
}

/// A line to a Workspace's Bot (ADR 0127, 0128). Its menu has New Task, and the
/// Bot's chat where the place is known. On a host without Workspace Bots only
/// New Task is there.
struct BotMessageField: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let target: MessageTarget
    /// The host that finds the place, when several can.
    @AppStorage("projects.host") private var lastHost = ""
    @State private var text = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?
    @State private var images = ComposerImages()
    @State private var pick: ImagePick?
    @FocusState private var focused: Bool

    var body: some View {
        if canWrite {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    menu
                    TextField(prompt, text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .returnSends($text) { send() }
                        .disabled(images.sending)
                        .pastesImages(into: images, focused: focused, takes)
                        .padding(.horizontal, 4)
                        .fieldWell(radius: 12)
                        .accessibilityIdentifier("\(part).field")
                    SendButton(disabled: !writing || sending || images.busy, action: send).accessibilityIdentifier("\(part).send")
                }
                ImageStrip(images: images)
                if target == .anywhere, model.writableHosts.count > 1 { hosts }
                if sent, showsSent {
                    Text("The Bot has your message.").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                }
                if let error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure).accessibilityIdentifier("\(part).error")
                }
            }
            .picksImages(into: images, takes, $pick)
            .dropsImages(into: images, takes)
            // A field that just appeared takes the keyboard only after its first draw.
            .onAppear { DispatchQueue.main.async { takeKeyboard() } }
            .onChange(of: nav.writeRequest) { _, _ in takeKeyboard() }
        } else {
            Button("New Task", systemImage: "plus", action: newTask)
                .buttonStyle(QuietButtonStyle())
                .disabled(!model.isConnected)
                .accessibilityIdentifier(newTaskID)
        }
    }

    private func takeKeyboard() { if target == .anywhere, nav.takeWriteRequest() { focused = true } }

    private var menu: some View {
        Menu {
            if takes != .nothing {
                ImageMenuItems(images: images, takes: takes, pick: $pick)
                Divider()
            }
            if target != .anywhere {
                Button("Open the Bot's Chat", systemImage: "bubble.left.and.text.bubble.right", action: openChat)
                    .accessibilityIdentifier("\(part).openchat")
            }
            Button("New Task", systemImage: "plus", action: newTask).accessibilityIdentifier(newTaskID)
        } label: {
            Image(systemName: "plus").frame(minWidth: minTouch, minHeight: minTouch).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Palette.textSecondary)
        .fixedSize()
        .accessibilityLabel("More")
        .accessibilityIdentifier("\(part).more")
    }

    /// The host that finds the place: its Workspaces are the ones it knows.
    private var hosts: some View {
        Menu {
            ForEach(model.writableHosts, id: \.self) { h in Button(model.title(h)) { lastHost = h.stable } }
        } label: {
            Label("On \(host.map(model.title) ?? "")", systemImage: "desktopcomputer").font(.system(size: 13))
        }
        .fixedSize()
        .accessibilityIdentifier("\(part).host")
    }

    private var host: HostRef? {
        let all = model.writableHosts
        return all.first { $0.stable == lastHost } ?? all.first
    }

    private var place: WorkspaceBotPlace? {
        switch target {
        case .anywhere: nil
        case .project(let p): p.at
        }
    }

    private var canWrite: Bool {
        guard let place else { return host != nil }
        return model.workspaceBotPlaces.contains(place)
    }

    private var prompt: String {
        switch target {
        case .anywhere: "Write what you want done"
        case .project(let p): "Write what you want done in \(model.title(p))"
        }
    }

    /// The list and a Project's page show what became of the message
    /// themselves, unless the host has no filings.
    private var showsSent: Bool {
        target == .anywhere && !(host.map(model.hasFilings) ?? false)
    }

    /// Names the field's parts: a tablet shows the list's and a Project's together.
    private var part: String {
        switch target {
        case .anywhere: "work"
        case .project: "project"
        }
    }
    private var newTaskID: String { target == .anywhere ? "home.newtask" : "\(part).newtask" }
    private var writing: Bool { !line.isEmpty || !images.isEmpty }
    private var takes: BotTakes { model.botTakes(on: place?.host ?? host) }
    private var line: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func newTask() {
        var seed = TaskSeed(workspace: place?.workspace, host: place?.host)
        if case .project(let p) = target { seed.project = p.project }
        nav.leaveThread(.newTask(seed))
    }

    private func openChat() {
        switch target {
        case .anywhere: break
        case .project: nav.projectPart = .chat
        }
    }

    private func send() {
        let message = line
        guard writing, !sending, !images.busy else { return }
        // The host may have changed since the files were picked.
        if let refusal = images.refusal(by: takes) { return images.error = refusal }
        sending = true
        error = nil
        images.error = nil
        Task {
            defer { sending = false }
            sent = await deliver(message)
            if sent {
                text = ""
                // Where it went shows above the field, where the keyboard leaves little room.
                if target == .anywhere { focused = false }
            } else if images.error == nil {
                error = model.requestError ?? "The message was not sent."
            }
        }
    }

    private func deliver(_ message: String) async -> Bool {
        guard let to = place?.host ?? host else { return false }
        return await images.send(message, to: .bot(to), model: model) { text, kept in
            switch target {
            case .anywhere: await model.fileMessage(text, images: kept, on: to)
            case .project(let p): await model.tellWorkspaceBot(text, in: p.at, thread: nil, project: p.project, images: kept)
            }
        }
    }
}
