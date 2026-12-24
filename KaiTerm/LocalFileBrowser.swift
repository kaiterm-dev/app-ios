import Foundation

struct LocalFileEntry: Identifiable {
    var id: String { url.path }
    let url: URL
    let name: String
    let directory: Bool
    let size: Int64
}

struct LocalFileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Local-side browsing for the file manager. Defaults to the app's own Documents directory
/// (no permission prompt, never empty on first open); `open(_:securityScoped:)` switches to a
/// user-picked folder via `.fileImporter`. Synchronous throughout, matching how
/// `LocalTerminalScreen` already uses `FileManager` directly.
@MainActor
final class LocalFileSession {
    private var root: URL
    private var stack: [URL] = []
    private(set) var securityScoped = false

    init() {
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var currentName: String { (stack.last ?? root).lastPathComponent }
    var canGoUp: Bool { !stack.isEmpty }
    private var current: URL { stack.last ?? root }

    func openDocuments() {
        stopScope()
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        securityScoped = false
        stack = []
    }

    func open(_ url: URL, securityScoped: Bool) {
        stopScope()
        if securityScoped { _ = url.startAccessingSecurityScopedResource() }
        self.securityScoped = securityScoped
        root = url
        stack = []
    }

    /// Descends into a child directory already reachable under the current security scope.
    func open(_ url: URL) {
        stack.append(url)
    }

    func goUp() {
        guard !stack.isEmpty else { return }
        stack.removeLast()
    }

    func list() -> Result<[LocalFileEntry], Error> {
        do {
            let contents = try FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
            let entries = contents.map { url -> LocalFileEntry in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                return LocalFileEntry(url: url, name: url.lastPathComponent, directory: values?.isDirectory ?? false, size: Int64(values?.fileSize ?? 0))
            }.sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return .success(entries)
        } catch {
            return .failure(error)
        }
    }

    func createDirectory(named name: String) -> Result<Void, Error> {
        do {
            try FileManager.default.createDirectory(at: current.appendingPathComponent(name), withIntermediateDirectories: false)
            return .success(())
        } catch { return .failure(error) }
    }

    func remove(_ entry: LocalFileEntry) -> Result<Void, Error> {
        do {
            try FileManager.default.removeItem(at: entry.url)
            return .success(())
        } catch { return .failure(error) }
    }

    /// A destination URL for a download. Never silently overwrites an existing file (unlike the
    /// remote side, which does overwrite on upload), auto-suffixes instead, matching desktop SFTP
    /// client conventions.
    func destination(for name: String) -> URL {
        var candidate = current.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let suffixed = pathExtension.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(pathExtension)"
            candidate = current.appendingPathComponent(suffixed)
            index += 1
        }
        return candidate
    }

    /// Triggers iCloud materialization for a placeholder file before it's opened for reading
    /// (e.g. for an upload), turning an opaque read failure into an actionable message.
    func prepareForReading(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if let status = values.ubiquitousItemDownloadingStatus, status != .current {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw LocalFileError("\(url.lastPathComponent) is still downloading from iCloud. Try again in a moment.")
        }
    }

    func close() {
        stopScope()
    }

    private func stopScope() {
        if securityScoped { root.stopAccessingSecurityScopedResource() }
    }
}

/// Persists the user-picked local folder across launches. iOS resolution options must be `[]`
/// (not `.withSecurityScope`, which is macOS-only), and the bookmark must be created while
/// security-scoped access is active.
enum LocalFolderBookmark {
    private static let key = "file_manager_local_folder"

    static func save(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let data = try? url.bookmarkData() else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func restore() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { clear(); return nil }
        if stale { save(url) }
        return url
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
