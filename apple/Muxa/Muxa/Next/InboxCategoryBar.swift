import MuxaV2
import SwiftUI

/// The Inbox's categories as a row of chips (ADR 0118): All, each label, then
/// No Category. It shows which one is picked; All or the picked chip again
/// brings back every item. Absent while no item has a category.
struct InboxCategoryBar: View {
    @Binding var filter: InboxFilter
    let inbox: Inbox

    var body: some View {
        let options = InboxCategory.options(in: inbox.items + inbox.done, picked: filter.category)
        if !options.isEmpty {
            // Counts follow the kind and Workspace, so each chip says what picking it shows.
            let pool = InboxFilter(kind: filter.kind, workspace: filter.workspace).apply(inbox.items)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("All", count: pool.count, tint: nil, on: filter.category == nil, id: "inbox.category.all") {
                        filter.category = nil
                    }
                    ForEach(options, id: \.self) { category in
                        chip(category.title, count: pool.filter(category.contains).count, tint: category.tint,
                             on: filter.category == category, id: "inbox.category.\(category.id)") {
                            filter.category = filter.category == category ? nil : category
                        }
                    }
                }
            }
            .accessibilityIdentifier("inbox.categories")
        }
    }

    #if os(macOS)
    private static let hitHeight: CGFloat = 28
    #else
    private static let hitHeight = minTouch
    #endif

    private func chip(_ title: String, count: Int, tint: Color?, on: Bool, id: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let tint { Circle().fill(tint).frame(width: 7, height: 7) }
                Text(title).lineLimit(1)
                Text("\(count)").foregroundStyle(on ? Palette.ground.opacity(0.6) : Palette.textTertiary)
            }
            .font(.system(size: 12.5))
            .foregroundStyle(on ? Palette.ground : Palette.textMid)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(on ? Palette.text : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Palette.text : Palette.borderStrong))
            .frame(minHeight: Self.hitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// While a filter is on: how many items show, and the kind and Workspace
/// filters with a button each to clear them. The category is on the bar.
struct InboxFilterStrip: View {
    @Binding var filter: InboxFilter
    let total: Int
    let shown: Int

    var body: some View {
        if filter.isActive {
            HStack(spacing: 8) {
                Text("\(shown) of \(total)").foregroundStyle(Palette.textTertiary)
                if let kind = filter.kind {
                    clear(kind.title, id: "inbox.filter.clear.kind") { filter.kind = nil }
                }
                if let workspace = filter.workspace {
                    clear(workspace, id: "inbox.filter.clear.workspace") { filter.workspace = nil }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12.5))
            .accessibilityIdentifier("inbox.filter.strip")
        }
    }

    private func clear(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(Palette.textMid)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Palette.pill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear \(title)")
        .accessibilityIdentifier(id)
    }
}
