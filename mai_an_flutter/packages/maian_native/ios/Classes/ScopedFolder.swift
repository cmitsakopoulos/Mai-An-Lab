import Foundation

enum FolderError: Error { case inaccessible }

/// Each in-flight operation holds this grant even if Settings replaces its
/// selection. The registry also retains the active grants for the player.
final class ScopedFolder {
  let url: URL
  private let stop: () -> Void

  init(_ url: URL,
       start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
       stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }) throws {
    guard url.isFileURL, start(url) else { throw FolderError.inaccessible }
    self.stop = { stop(url) }
    self.url = url.standardizedFileURL
  }

  deinit { stop() }

  func checkDirectory(writable: Bool = false) throws {
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey, .isWritableKey])
    guard values.isDirectory == true, values.isReadable == true,
          !writable || values.isWritable == true else { throw FolderError.inaccessible }
  }

  private func checkedChild(_ path: String) throws -> URL {
    let child = URL(fileURLWithPath: path).standardizedFileURL
    guard child.path.hasPrefix(url.path + "/"),
          child.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/")
    else { throw FolderError.inaccessible }
    return child
  }

  func readIntents(_ paths: [String]) throws -> [NSFileAccessIntent] {
    try paths.map { NSFileAccessIntent.readingIntent(with: try checkedChild($0), options: .withoutChanges) }
  }

  /// A failed subdirectory listing aborts the scan before its caller can
  /// interpret a provider error as deleted files.
  func audioFiles(extensions: Set<String>) throws -> [String: Double] {
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey,
                                  .contentModificationDateKey]
    var files: [String: Double] = [:], pending = [url]
    while let directory = pending.popLast() {
      var error: NSError?
      var listing: Result<Void, Error>?
      NSFileCoordinator().coordinate(readingItemAt: directory,
                                     options: .immediatelyAvailableMetadataOnly, error: &error) { item in
        listing = Result {
          guard item.standardizedFileURL.path == directory.path else { throw FolderError.inaccessible }
          for entry in try FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: keys) {
            let child = entry.standardizedFileURL
            let values = try entry.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
              pending.append(child)
            } else if values.isRegularFile == true, extensions.contains("." + child.pathExtension.lowercased()) {
              guard let date = values.contentModificationDate else { throw FolderError.inaccessible }
              files[child.path] = date.timeIntervalSince1970
            }
          }
        }
      }
      if let error { throw error }
      guard let listing else { throw FolderError.inaccessible }
      try listing.get()
    }
    return files
  }

  /// Stage on the destination volume. Move only the complete copy into
  /// place, keeping both the source and any existing user file intact.
  func publish(source: URL, components: [String]) throws -> String {
    guard let name = components.last, components.allSatisfy({
      !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/")
    }) else { throw FolderError.inaccessible }
    try checkDirectory(writable: true)
    var error: NSError?
    var saved: Result<String, Error>?
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { root in
      saved = Result {
        let fm = FileManager.default
        guard root.standardizedFileURL.path == url.path else { throw FolderError.inaccessible }
        var parent = root
        for part in components.dropLast() {
          parent = parent.appendingPathComponent(part, isDirectory: true)
          _ = try checkedChild(parent.path)
          try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        let temporary = parent.appendingPathComponent(".maian-" + UUID().uuidString + ".part")
        defer { try? fm.removeItem(at: temporary) }
        try fm.copyItem(at: source, to: temporary)
        let first = parent.appendingPathComponent(name)
        let ext = first.pathExtension.isEmpty ? "" : "." + first.pathExtension
        let stem = first.deletingPathExtension().lastPathComponent
        var target = first, number = 1
        while true {
          do {
            try fm.moveItem(at: temporary, to: target)
            return target.standardizedFileURL.path
          } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError {
            number += 1
            target = parent.appendingPathComponent("\(stem) (\(number))\(ext)")
          }
        }
      }
    }
    if let error { throw error }
    guard let saved else { throw FolderError.inaccessible }
    return try saved.get()
  }
}

/// Bookmarks stay on this installation. Config and state exports can carry
/// the reference, but they cannot grant access to a filesystem path.
final class FilesBookmarks {
  private let defaults: UserDefaults
  private let key = "mai_an.files.bookmarks"
  private let open: (URL) throws -> ScopedFolder
  private let resolve: (Data, inout Bool) throws -> URL
  private(set) var active: [String: ScopedFolder] = [:]

  init(defaults: UserDefaults = .standard,
       open: @escaping (URL) throws -> ScopedFolder = { try ScopedFolder($0) },
       resolve: @escaping (Data, inout Bool) throws -> URL = {
         try URL(resolvingBookmarkData: $0, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &$1)
       }) {
    self.defaults = defaults
    self.open = open
    self.resolve = resolve
  }

  private var saved: [String: Data] { defaults.dictionary(forKey: key) as? [String: Data] ?? [:] }

  func remember(_ url: URL, writable: Bool) throws -> String {
    let folder = try open(url)
    return try withExtendedLifetime(folder) {
      try folder.checkDirectory(writable: writable)
      let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      let id = "ios-files:" + UUID().uuidString
      var entries = saved
      entries[id] = data
      defaults.set(entries, forKey: key)
      return id
    }
  }

  func restore(_ ids: [String], startup: Bool) -> [String: String] {
    var entries = saved
    var next: [String: ScopedFolder] = [:]
    for id in Set(ids) {
      guard let data = entries[id] else { continue }
      do {
        var stale = false
        let url = try resolve(data, &stale)
        let folder = try open(url)
        try folder.checkDirectory()
        if stale {
          entries[id] = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        next[id] = folder
      } catch { continue }
    }
    if startup { entries = entries.filter { ids.contains($0.key) } }
    if entries != saved { defaults.set(entries, forKey: key) }
    active = next
    return next.mapValues { $0.url.path }
  }
}
