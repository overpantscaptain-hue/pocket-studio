import StudioCore
import SwiftUI

struct ProjectsView: View {
    @Environment(Library.self) private var library
    @State private var open: StudioModel?
    @State private var renaming: ProjectSummary?
    @State private var newName = ""
    @State private var deleting: ProjectSummary?

    var body: some View {
        @Bindable var library = library
        ZStack {
            if let open {
                StudioView(model: open) {
                    await open.close()
                    self.open = nil
                    library.refresh()
                }
            } else {
                list
            }
        }
        .background(Color(white: 0.09).ignoresSafeArea())
        .problemAlert($library.problem)
        .alert("Rename song", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let renaming { library.rename(renaming, to: newName) } }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")” and all its recordings? This can't be undone.",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete song", role: .destructive) { if let deleting { library.delete(deleting) } }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("POCKET STUDIO").font(.system(size: 20, weight: .heavy)).kerning(2)
                    Spacer()
                    Button { if let folder = library.create() { openSong(folder) } } label: { Label("New song", systemImage: "plus") }
                        .buttonStyle(PadButtonStyle(lit: Theme.amber, width: 130, height: 40))
                }
                if library.songs.isEmpty {
                    ContentUnavailableView("No songs yet", systemImage: "waveform", description: Text("Tap New song to start your first one."))
                        .padding(.top, 40)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                    ForEach(library.songs) { song in card(song) }
                }
            }
            .padding()
        }
    }

    private func card(_ song: ProjectSummary) -> some View {
        Button { openSong(song.folder) } label: {
            HStack(spacing: 12) {
                CassetteIcon().frame(width: 62, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                    Text(song.problem ?? "\(clock(song.length)) · \(song.tracks) track\(song.tracks == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(song.problem == nil ? Theme.dim : Theme.red).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .padding(.trailing, 36)
            .background(Theme.panel, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.panelEdge.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            Menu {
                Button("Rename", systemImage: "pencil") { newName = song.name; renaming = song }.disabled(song.problem != nil)
                Button("Duplicate", systemImage: "plus.square.on.square") { library.duplicate(song) }.disabled(song.problem != nil)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = song }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(Theme.dim).frame(width: 44, height: 60).contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(song.name)")
        }
    }

    private func openSong(_ folder: ProjectFolder) {
        do { open = try StudioModel(folder: folder, store: library.store, audio: library.audio) } catch { library.problem = error.localizedDescription }
    }
}

private struct CassetteIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.32))
            RoundedRectangle(cornerRadius: 3).fill(Theme.amber.opacity(0.85)).padding(.horizontal, 6).padding(.top, 5).padding(.bottom, 11)
            HStack(spacing: 14) { reel; reel }
        }
        .accessibilityHidden(true)
    }
    private var reel: some View { Circle().fill(.black).frame(width: 13).overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 2).padding(2)) }
}
