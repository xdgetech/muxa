import MuxaV2
import SwiftUI

/// A Project (ADR 0128): its Threads, and the chat of its Workspace's Bot.
/// The message field stays below, with the answer to what was sent from here.
struct ProjectPage: View {
    enum Part: Hashable { case threads, chat }

    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    let place: ProjectPlace
    /// One conversation for the Chat and the answer above the field.
    @State private var chat: UInt32?
    @State private var draft = ""
    @State private var showDone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 18).padding(.top, 12)
            SegmentBar(segments: [
                Segment(value: Part.threads, title: "Threads", id: "project.threads"),
                Segment(value: Part.chat, title: "Chat", id: "project.chat"),
            ], selection: Bindable(nav).projectPart)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            switch nav.projectPart {
            case .threads:
                ScrollView { threads.padding(.horizontal, 12).padding(.bottom, 12) }
                foot
            case .chat:
                Text("The Bot's conversation for \(place.at.workspace). It covers all of the Workspace's Projects.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.textTertiary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("project.chat.note")
                WorkspaceBotTalk(place: place.at, thread: nil, project: place.project, chat: $chat, draft: $draft)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.ground)
        .background { if let bot = model.workspaceBot(in: place.at) { Color.clear.chatLink(bot.id, chat: $chat).id(bot.id) } }
        .navigationTitle("Project")
        .inlineTitle()
        .task { await model.refreshWorkspaces() }
    }

    private var header: some View {
        let spec = place.project.flatMap { name in model.projectSpecs(in: place.at).first { $0.name == name } }
        let about = [model.workspaceLabel(place), spec?.description].compactMap { $0 }
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title(place)).font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("project.title")
                if !about.isEmpty { Text(about.joined(separator: " · ")).foregroundStyle(Palette.textSecondary) }
                if let repos = spec?.repos, !repos.isEmpty {
                    Text("Repos: \(repos.joined(separator: ", "))").foregroundStyle(Palette.textSecondary)
                }
            }
            .font(.system(size: 13.5))
            Spacer(minLength: 0)
            Button("Project Settings", systemImage: "gearshape", action: settings)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(Palette.textSecondary)
                .frame(minWidth: minTouch, minHeight: minTouch)
                .contentShape(Rectangle())
                .accessibilityIdentifier("project.settings")
        }
    }

    @ViewBuilder private var threads: some View {
        let open = model.openThreads(in: place), done = model.doneThreads(in: place)
        VStack(alignment: .leading, spacing: 12) {
            if open.isEmpty {
                Text("No work is open here. Write what you want done, and the Bot starts it.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 6)
            } else {
                ThreadCard(threads: open)
            }
            if !done.isEmpty {
                Button(showDone ? "Hide Done" : "Show Done (\(done.count))") { showDone.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.accent)
                    .frame(minHeight: minTouch)
                    .accessibilityIdentifier("work.done")
                if showDone { ThreadCard(threads: done) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var foot: some View {
        VStack(spacing: 10) {
            answer
            BotMessageField(target: .project(place))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    /// What was last sent from here, and what the Bot said to it.
    @ViewBuilder private var answer: some View {
        if let said = model.said[place] {
            let reply = chat.flatMap { model.chats[$0] }.flatMap { ChatEntry.answer(to: said, in: $0) }
            Button { nav.projectPart = .chat } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("You: \(said)").font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        Text(reply ?? waiting).font(.system(size: 14))
                            .foregroundStyle(reply == nil ? Palette.textSecondary : Palette.text)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .card(radius: 12, border: true)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the chat")
            .accessibilityIdentifier("project.answer")
        }
    }

    private var waiting: String {
        let bot = model.workspaceBot(in: place.at)
        return bot.map(model.taskState) == .needsYou ? "The Bot waits for you in Chat." : "The Bot has your message."
    }

    private func settings() {
        model.openSettings(of: place.at, nav)
        #if os(macOS)
        openSettings()
        #endif
    }
}

/// The picked Thread, or the picked Project, beside the list of a tablet or the Mac.
struct WorkDetail: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        if let id = nav.workThread {
            VStack(alignment: .leading, spacing: 0) {
                if let project = nav.workProject {
                    Button(model.title(project), systemImage: "chevron.left") { nav.workThread = nil }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .frame(minHeight: minTouch)
                        .contentShape(Rectangle())
                        .padding(.horizontal, 18)
                        .accessibilityIdentifier("work.back")
                }
                ThreadPage(id: id).id(id)
            }
        } else if let project = nav.workProject {
            ProjectPage(place: project).id(project)
        } else {
            ContentUnavailableView("Select a Project", systemImage: "rectangle.stack")
        }
    }
}
