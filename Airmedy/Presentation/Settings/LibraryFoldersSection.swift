import SwiftUI

struct LibraryFoldersSection: View {
    let model: LibrarySettingsModel
    @Binding var selectingFolder: Bool
    @Binding var folderToRemove: WatchedFolder?
    @Environment(\.themePalette) private var palette

    var body: some View {
        SettingsSection(title: "settings.folders.title", symbol: "folder") {
            HStack(spacing: 12) {
                Button { model.optimizeSearch() } label: {
                    Label("settings.sync.optimize_search", systemImage: "externaldrive")
                }
                .buttonStyle(SettingsActionStyle())
                .accessibilityIdentifier("library.optimize")
                Button { model.sync() } label: {
                    Label("settings.sync.sync_library", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SettingsActionStyle(primary: true))
                .accessibilityIdentifier("library.sync")
            }
            .disabled(model.locked || model.snapshot.folders.isEmpty)
        } content: {
            SettingsCard {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        folderDescription
                        Spacer(minLength: 0)
                        addFolderButton
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        folderDescription
                        addFolderButton
                    }
                }

                if model.snapshot.folders.isEmpty {
                    EmptyPlaceholder(systemImage: "folder", message: "settings.folders.no_folders")
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(palette.separator, style: StrokeStyle(lineWidth: 1, dash: [5]))
                        }
                        .accessibilityIdentifier("library.empty")
                } else {
                    VStack(spacing: 8) {
                        ForEach(model.snapshot.folders) { folder in
                            folderRow(folder)
                        }
                    }
                }
            }
        }
    }

    private var folderDescription: some View {
        Text("settings.folders.description")
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var addFolderButton: some View {
        Button { selectingFolder = true } label: {
            Label("settings.folders.add_folder", systemImage: "plus")
        }
        .buttonStyle(SettingsActionStyle())
        .fixedSize()
        .disabled(model.locked)
        .accessibilityIdentifier("library.addFolder")
    }

    private func folderRow(_ folder: WatchedFolder) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "folder")
                .foregroundStyle(palette.muted)
                .frame(width: 32, height: 32)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(folder.path)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(folder.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(role: .destructive) { folderToRemove = folder } label: {
                Label("settings.folders.remove_folder", systemImage: "trash")
                    .frame(width: 28, height: 28)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(Text("settings.folders.remove_folder"))
            .disabled(model.locked)
        }
        .padding(16)
        .background(palette.text.opacity(0.02), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.text.opacity(0.04)) }
    }
}
