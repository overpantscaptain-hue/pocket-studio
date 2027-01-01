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
            Theme.background.ignoresSafeArea()
            if let open {
                StudioView(model: open) {
                    await open.close()
                    library.refresh()
                    withAnimation(.easeOut(duration: 0.2)) { self.open = nil }
                }
                .transition(.opacity)
            } else {
                list.transition(.opacity)
            }
        }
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
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Songs").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("New song") { if let folder = library.create() { openSong(folder) } }.buttonStyle(FlatButtonStyle(isProminent: true))
                }
                if library.songs.isEmpty {
                    VStack(spacing: 6) {
                        Text("No songs yet").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                        Text("Start one and record straight from your phone's mic.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 90)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                    ForEach(library.songs) { song in card(song) }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 20)
        }
    }

    private func card(_ song: ProjectSummary) -> some View {
        Button { openSong(song.folder) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ArrangementPreview(song: song).frame(height: 88).background(Theme.lane)
                Rectangle().fill(.black).frame(height: 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(song.problem ?? details(song)).font(.system(size: 12)).foregroundStyle(song.problem == nil ? Theme.secondary : Theme.red)
                }
                .lineLimit(1)
                .padding(.leading, 12).padding(.trailing, 44)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            }
            .background(Theme.surface)
            .clipShape(.rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            Menu {
                Button("Rename", systemImage: "pencil") { newName = song.name; renaming = song }.disabled(song.problem != nil)
                Button("Duplicate", systemImage: "plus.square.on.square") { library.duplicate(song) }.disabled(song.problem != nil)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = song }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary)
                    .frame(width: 46, height: 52).contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(song.name)")
        }
    }

    private func details(_ song: ProjectSummary) -> String {
        let calendar = Calendar.current
        let day = calendar.isDateInToday(song.modified) ? "Today"
            : calendar.isDateInYesterday(song.modified) ? "Yesterday"
            : song.modified.formatted(.dateTime.day().month(.abbreviated))
        return "\(clock(song.length)) · \(song.tracks) track\(song.tracks == 1 ? "" : "s") · \(day)"
    }

    private func openSong(_ folder: ProjectFolder) {
        do {
            let model = try StudioModel(folder: folder, store: library.store, audio: library.audio)
            withAnimation(.easeOut(duration: 0.2)) { open = model }
        } catch { library.problem = error.localizedDescription }
    }
}

/// The song's real arrangement in miniature, so songs can be told apart at a glance.
private struct ArrangementPreview: View {
    var song: ProjectSummary

    var body: some View {
        Canvas { context, size in
            guard !song.overview.isEmpty else { return }
            let box = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 11)
            let row = min(box.height / CGFloat(song.overview.count), 18)
            let top = box.midY - row * CGFloat(song.overview.count) / 2
            let scale = song.length > 0 ? box.width / CGFloat(song.length) : 0
            for (i, track) in song.overview.enumerated() {
                let y = top + CGFloat(i) * row
                let color = track.isMuted ? Theme.silenced : Theme.track(track.color)
                context.fill(Path(CGRect(x: box.minX, y: y + row / 2 - 0.5, width: box.width, height: 1)), with: .color(Theme.hairline))
                for clip in track.clips {
                    let width = max(CGFloat(clip.count) * scale - 1, 1.5)
                    context.fill(Path(roundedRect: CGRect(x: box.minX + CGFloat(clip.lowerBound) * scale, y: y + 1, width: width, height: max(row - 2, 1)), cornerRadius: min(2, row / 4)),
                                 with: .color(color.opacity(0.85)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
