// swiftc packages/maian_native/ios/Classes/ScopedFolder.swift tool/ios_folders/bookmark_test.swift -o /tmp/maian-folder-test
import Foundation

@main
enum BookmarkTest {
  static func main() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: base) }
    let root = base.appendingPathComponent("Files", isDirectory: true)
    let renamed = base.appendingPathComponent("Renamed", isDirectory: true)
    for dir in [root, renamed] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var allowed = true, starts = 0, stops = 0
    func open(_ url: URL) throws -> ScopedFolder {
      try ScopedFolder(url, start: { _ in
        if allowed { starts += 1 }
        return allowed
      }, stop: { _ in stops += 1 })
    }
    let first = FilesBookmarks(defaults: defaults, open: open)
    let id = try first.remember(root, writable: true)
    precondition(starts == stops)
    let second = FilesBookmarks(defaults: defaults, open: open)
    precondition(second.restore([id], startup: true)[id] == root.path)
    allowed = false
    precondition(second.restore([id], startup: false).isEmpty && starts == stops)
    allowed = true
    let stale = FilesBookmarks(defaults: defaults, open: open, resolve: { _, flag in
      flag = true
      return renamed
    })
    precondition(stale.restore([id], startup: false)[id] == renamed.path)
    _ = stale.restore([], startup: false)
    precondition(second.restore([id], startup: false)[id] == renamed.path)
    let folder = second.active[id]!
    let source = base.appendingPathComponent("tagged.mp3")
    try Data([1, 2, 3]).write(to: source)
    let original = try folder.publish(source: source, components: ["Album", "song.mp3"])
    try Data([4, 5]).write(to: source)
    let other = try folder.publish(source: source, components: ["Album", "song.mp3"])
    precondition(original != other)
    let originalData = try Data(contentsOf: URL(fileURLWithPath: original))
    precondition(originalData == Data([1, 2, 3]))
    let files = try folder.audioFiles(extensions: [".mp3"])
    precondition(Set(files.keys) == Set([original, other]))
    let paths = [original, other]
    let intents = try folder.readIntents(paths)
    let done = DispatchSemaphore(value: 0)
    NSFileCoordinator().coordinate(with: intents, queue: OperationQueue()) { error in
      precondition(error == nil && intents.map { $0.url.standardizedFileURL.path } == paths)
      let bytes = try? intents.map { try Data(contentsOf: $0.url) }
      precondition(bytes == [Data([1, 2, 3]), Data([4, 5])])
      done.signal()
    }
    precondition(done.wait(timeout: .now() + 15) == .success)
    let alias = renamed.appendingPathComponent("escape")
    try fm.createSymbolicLink(at: alias, withDestinationURL: base)
    for invalid in [["..", "escape.mp3"], ["escape", "secret.mp3"], ["a/b.mp3"]] {
      do {
        _ = try folder.publish(source: source, components: invalid)
        fatalError("Invalid destination accepted")
      } catch FolderError.inaccessible {}
    }
    try fm.removeItem(at: renamed)
    precondition(second.restore([id], startup: false).isEmpty)
    print("Saved, restored, refreshed and revoked bookmarks; verified coordinated listing and collision-safe publication.")
  }
}
