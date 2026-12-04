import ImageIO
import OSLog
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct LibraryPlaylistEditor: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncModel.self) private var syncModel: SyncModel?

    let playlist: LibraryPlaylist?
    var onSaved: ((String) async -> Void)?

    @State private var name: String
    @State private var selection: PhotosPickerItem?
    @State private var preparedSelection: PhotosPickerItem?
    @State private var artwork: Data?
    @State private var clearArtwork = false
    @State private var isSaving = false
    @State private var errorMessage: LocalizedStringKey?

    init(playlist: LibraryPlaylist? = nil, onSaved: ((String) async -> Void)? = nil) {
        self.playlist = playlist
        self.onSaved = onSaved
        _name = State(initialValue: playlist?.name ?? "")
    }

    private var showsName: Bool { playlist?.isFavorites != true }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLoadingArtwork: Bool { selection != nil && selection != preparedSelection }
    private var canSave: Bool {
        (trimmedName != "" || !showsName) && !isSaving && !isLoadingArtwork
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    PhotosPicker(selection: $selection, matching: .images) {
                        artworkPreview
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("playlist_choose_artwork"))
                    if selection != nil || (playlist?.customArtworkURL != nil && !clearArtwork) {
                        Button("playlist_clear_artwork") {
                            selection = nil
                            clearArtwork = true
                            errorMessage = nil
                        }
                    }
                    if showsName {
                        TextField("playlist_name", text: $name)
                            .textFieldStyle(.plain)
                            .foregroundStyle(colors.textMain)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .frame(minHeight: 52)
                            .background(colors.card, in: Capsule())
                            .submitLabel(.done)
                            .onSubmit(save)
                            .accessibilityIdentifier("library.playlists.name")
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(colors.textMain)
                    }
                }
                .padding(24)
                .disabled(isSaving)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background)
            .navigationTitle(playlist == nil ? Text("playlist_create") : Text("playlist_edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(playlist == nil ? "create" : "save", systemImage: "checkmark", action: save)
                        .labelStyle(.iconOnly)
                        .disabled(!canSave)
                        .accessibilityIdentifier(playlist == nil ? "library.playlists.confirmCreate" : "library.playlists.confirmEdit")
                }
            }
        }
        .tint(colors.primary)
        .interactiveDismissDisabled(isSaving)
        .task(id: selection) { await prepareArtwork(selection) }
    }

    private var artworkPreview: some View {
        ZStack {
            colors.glassElevated
            if isLoadingArtwork {
                ProgressView()
            } else if selection != nil, let artwork, let image = UIImage(data: artwork) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LocalArtworkImage(url: clearArtwork ? nil : playlist?.customArtworkURL, maxPixelSize: 512) {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(colors.textMain)
                }
            }
        }
        .frame(width: 168, height: 168)
        .clipShape(.rect(cornerRadius: 18))
    }

    private func save() {
        guard canSave, let syncModel else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let selectedArtwork = selection == nil ? nil : artwork
                if let playlist {
                    let newName = showsName && trimmedName != playlist.name ? trimmedName : nil
                    try await syncModel.updatePlaylist(id: playlist.id, name: newName, artwork: selectedArtwork,
                                                       clearArtwork: clearArtwork && playlist.customArtworkURL != nil)
                    await onSaved?(playlist.id)
                } else {
                    let id = try await syncModel.createPlaylist(name: trimmedName, artwork: selectedArtwork)
                    await onSaved?(id)
                }
                dismiss()
            } catch {
                Log.sync.error("Unable to save playlist: \(String(describing: error))")
                errorMessage = playlist == nil ? "playlist_create_error" : "playlist_edit_error"
                isSaving = false
            }
        }
    }

    private func prepareArtwork(_ item: PhotosPickerItem?) async {
        guard item == selection else { return }
        artwork = nil
        preparedSelection = nil
        guard let item else { return }
        do {
            guard let bytes = try await item.loadTransferable(type: Data.self) else { throw LibraryStoreError.invalidAsset }
            let jpeg = try await Self.playlistJPEG(bytes)
            guard !Task.isCancelled, item == selection else { return }
            artwork = jpeg
            clearArtwork = false
            preparedSelection = item
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, item == selection else { return }
            selection = nil
            errorMessage = "playlist_artwork_error"
        }
    }

    @concurrent private static func playlistJPEG(_ data: Data) async throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LibraryStoreError.invalidAsset
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(destination, thumbnail, properties)
        guard CGImageDestinationFinalize(destination), output.length <= 10 << 20 else { throw LibraryStoreError.invalidAsset }
        return output as Data
    }
}

#Preview {
    LibraryPlaylistEditor()
        .airmedyTheme(.system)
}
