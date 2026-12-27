import SwiftUI

struct FavoriteFolders: View {
    @ObservedObject var model: DesktopModel
    let ink: Ink
    @State private var dragging: String?
    @State private var hovering: String?
    @State private var editing: String?
    @State private var alias = ""
    private let dragType = "com.screenmoor.sidebar-favorite"

    var body: some View {
        VStack(spacing: 1) {
            ForEach(model.favorites, id: \.self) { folder in
                HStack(spacing: 4) {
                    Button { model.openFavorite(folder) } label: {
                        Label(model.favoriteTitle(folder), systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 26).contentShape(Rectangle())
                    }.help(folder)
                    Button { model.unpin(folder) } label: {
                        Label(ui("移出侧栏", "Remove from Sidebar"), systemImage: "xmark")
                            .labelStyle(.iconOnly).font(.caption).frame(width: 20, height: 22)
                    }.help(ui("移出侧栏", "Remove from Sidebar"))
                }.buttonStyle(HoverRow())
                .background(hovering == folder && dragging != folder ? ink.blue.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contextMenu {
                    Button(ui("修改显示名称…", "Edit Display Name…")) {
                        alias = model.favoriteAlias(folder)
                        editing = folder
                    }
                    if model.favoriteAlias(folder) != (folder as NSString).lastPathComponent {
                        Button(ui("恢复原名", "Reset Display Name")) { model.renameFavorite(folder, title: "") }
                    }
                    Divider()
                    Button(ui("上移", "Move Up")) { move(folder, by: -1) }.disabled(folder == model.favorites.first)
                    Button(ui("下移", "Move Down")) { move(folder, by: 1) }.disabled(folder == model.favorites.last)
                }
                .onDrag {
                    dragging = folder
                    // Sorting is private to this sidebar. Never expose a phone path on the pasteboard.
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(forTypeIdentifier: dragType, visibility: .ownProcess) { done in
                        done(Data(), nil)
                        return nil
                    }
                    return provider
                }
                .onDrop(of: [dragType], isTargeted: Binding(get: { hovering == folder }, set: { active in
                    if active { hovering = folder } else if hovering == folder { hovering = nil }
                })) { _ in
                    guard let source = dragging else { return false }
                    dragging = nil
                    hovering = nil
                    model.moveFavorite(source, to: folder, session: model.cacheID)
                    return true
                }
                .transition(.scale(scale: 0.88, anchor: .leading).combined(with: .opacity))
            }
        }
        .alert(ui("修改显示名称", "Edit Display Name"), isPresented: Binding(
            get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { folder in
            TextField(ui("显示名称", "Display name"), text: $alias)
            Button(ui("保存", "Save")) { model.renameFavorite(folder, title: alias) }
                .disabled(alias.count > 64 || alias.rangeOfCharacter(from: .controlCharacters) != nil)
            Button(ui("取消", "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(ui("只更改侧栏名称，最多 64 个字符。留空恢复原名。",
                    "Only the sidebar changes. Use up to 64 characters or clear to reset."))
        }
    }

    private func move(_ folder: String, by delta: Int) {
        guard let i = model.favorites.firstIndex(of: folder), model.favorites.indices.contains(i + delta) else { return }
        model.moveFavorite(folder, to: model.favorites[i + delta], session: model.cacheID)
    }
}
