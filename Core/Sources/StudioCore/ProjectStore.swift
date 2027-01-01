import Foundation

/// A song's folder on disk. It is laid out so it makes sense when browsed in the Files app.
public struct ProjectFolder: Hashable, Identifiable, Sendable {
    public var url: URL
    public init(url: URL) { self.url = url }
    public var id: String { url.lastPathComponent }
    public var audio: URL { url.appendingPathComponent("Audio", isDirectory: true) }
    var file: URL { url.appendingPathComponent("project.json") }
    var backup: URL { url.appendingPathComponent("project-previous.json") }

    public func audioURL(_ file: String) -> URL { audio.appendingPathComponent(file) }

    /// A readable file name that isn't taken, such as "Vocals 3.wav".
    public func newAudioName(_ base: String) -> String {
        let clean = ProjectStore.safeName(base)
        var n = 1
        while true {
            let name = "\(clean) \(n).wav"
            if !FileManager.default.fileExists(atPath: audioURL(name).path) { return name }
            n += 1
        }
    }
}

/// Just enough of a track to draw a miniature of the song.
public struct TrackOverview: Hashable, Sendable {
    public var color: Int
    public var isMuted: Bool
    public var clips: [Range<Int64>]
}

public struct ProjectSummary: Identifiable, Hashable, Sendable {
    public var folder: ProjectFolder
    public var name: String
    public var modified: Date
    public var tracks: Int
    public var length: Int64
    public var overview: [TrackOverview] = []
    public var problem: String?
    public var id: String { folder.id }
}

public struct ProjectStore: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    static func safeName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let parts = name.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let trimmed = String(parts.drop { $0 == "." }.prefix(60)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    private func freeFolder(for name: String) -> ProjectFolder {
        let base = Self.safeName(name)
        var n = 1
        while true {
            let url = root.appendingPathComponent(n == 1 ? base : "\(base) \(n)", isDirectory: true)
            if !FileManager.default.fileExists(atPath: url.path) { return ProjectFolder(url: url) }
            n += 1
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func create(_ project: Project) throws -> ProjectFolder {
        let folder = freeFolder(for: project.name)
        try FileManager.default.createDirectory(at: folder.audio, withIntermediateDirectories: true)
        try save(project, in: folder)
        return folder
    }

    /// The previous save is kept beside the new one, so a damaged file never costs the whole song.
    public func save(_ project: Project, in folder: ProjectFolder) throws {
        let data = try Self.encoder.encode(project)
        if let old = try? Data(contentsOf: folder.file), (try? Self.decoder.decode(Project.self, from: old)) != nil {
            try? old.write(to: folder.backup, options: .atomic)
        }
        try data.write(to: folder.file, options: .atomic)
    }

    public func load(_ folder: ProjectFolder) throws -> Project {
        do {
            return try Self.decoder.decode(Project.self, from: Data(contentsOf: folder.file))
        } catch ProjectError.madeByNewerVersion {
            throw ProjectError.madeByNewerVersion
        } catch {
            if let data = try? Data(contentsOf: folder.backup), let p = try? Self.decoder.decode(Project.self, from: data) { return p }
            throw ProjectError.unreadable
        }
    }

    public func list() -> [ProjectSummary] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url -> ProjectSummary? in
            let folder = ProjectFolder(url: url)
            let exists = [folder.file, folder.backup].contains { FileManager.default.fileExists(atPath: $0.path) }
            guard exists else { return nil }
            do {
                let p = try load(folder)
                return ProjectSummary(folder: folder, name: p.name, modified: p.modified, tracks: p.tracks.count, length: p.end,
                                      overview: p.tracks.map { TrackOverview(color: $0.color, isMuted: !p.isAudible($0), clips: $0.clips.map { $0.start..<$0.end }) })
            } catch {
                return ProjectSummary(folder: folder, name: url.lastPathComponent, modified: .distantPast, tracks: 0, length: 0,
                                      problem: error.localizedDescription)
            }
        }
        .sorted { ($0.modified, $1.name) > ($1.modified, $0.name) }
    }

    @discardableResult
    public func rename(_ folder: ProjectFolder, to name: String) throws -> ProjectFolder {
        var project = try load(folder)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != project.name else { return folder }
        project.name = title
        try save(project, in: folder)
        guard Self.safeName(title) != folder.id else { return folder }
        let target = freeFolder(for: title)
        try FileManager.default.moveItem(at: folder.url, to: target.url)
        return target
    }

    @discardableResult
    public func duplicate(_ folder: ProjectFolder, now: Date = Date()) throws -> ProjectFolder {
        var project = try load(folder)
        project.name += " copy"
        project.created = now; project.modified = now
        let target = freeFolder(for: project.name)
        try FileManager.default.copyItem(at: folder.url, to: target.url)
        try save(project, in: target)
        return target
    }

    public func delete(_ folder: ProjectFolder) throws { try FileManager.default.removeItem(at: folder.url) }
}
