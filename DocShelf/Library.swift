import SwiftUI
import CryptoKit
import CommonCrypto
import Vision
import UserNotifications
import UniformTypeIdentifiers

struct StoredFileIdentity: Codable, Hashable {
    let volume: UInt64
    let inode: UInt64
    let created: Date

    init?(_ url: URL, fileManager: FileManager) {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date else { return nil }
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
        self.created = created
    }
}

struct Entry: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var parent: UUID?
    var folder = false
    var date = Date()
    var used = Date()
    var size = 0
    var tags: Set<String> = []
    var favorite: Bool?
    var fileNote: String?
    var collections: Set<UUID> = []
    var deleted: Date?
    var digest: String?
    var locked = false
    var originalID: UUID?
    var externalBookmark: Data?
    var externalLocation: String?
    var fileIdentity: StoredFileIdentity?
    var missingSince: Date?
    var storedFilename: String?
    var receivedShareID: UUID?

    var diskName: String { storedFilename ?? (locked ? name + ".docshelf-lock" : name) }

    var isReference: Bool { originalID != nil || externalBookmark != nil }

    var ext: String { (name as NSString).pathExtension }
    var type: UTType { UTType(filenameExtension: ext) ?? .data }
    var automaticTag: String {
        switch ext.lowercased() {
        case "pdf": return "PDF"
        case "doc", "docx", "docm", "rtf": return "Word"
        case "key": return "Keynote"
        case "ppt", "pptx", "pptm": return "PowerPoint"
        case "xls", "xlsx", "xlsm": return "Excel"
        case "pages": return "Pages"
        case "numbers": return "Numbers"
        case "txt", "md": return "Text"
        case "csv", "tsv": return "CSV"
        case "jpg", "jpeg": return "JPEG"
        case "png": return "PNG"
        case "heic", "heif": return "HEIC"
        case "gif": return "GIF"
        case "mp4": return "MP4"
        case "mov": return "MOV"
        case "mp3": return "MP3"
        case "zip": return "ZIP"
        default: return category
        }
    }
    var category: String {
        if type.conforms(to: .image) { return "Images" }
        if type.conforms(to: .audio) { return "Audio" }
        if type.conforms(to: .movie) { return "Video" }
        if type.conforms(to: .archive) { return "Archives" }
        return "Documents"
    }
    static let collectionSymbol = "folder.fill"
    static let smartCollectionSymbol = "sparkles.rectangle.stack"

    var symbol: String {
        if folder { return Self.collectionSymbol }
        if locked { return "lock.doc" }
        return ["Images":"photo", "Audio":"waveform", "Video":"film", "Archives":"archivebox"][category] ?? "doc.text"
    }
}

enum TrashRetention {
    static let days = 30

    static func deadline(after deleted: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: days, to: deleted)
            ?? deleted.addingTimeInterval(Double(days) * 86_400)
    }

    static func label(deleted: Date, now: Date, calendar: Calendar = .current) -> String {
        let expiration = deadline(after: deleted, calendar: calendar)
        guard expiration > now else { return "Ready for permanent deletion" }
        let wholeDays = calendar.dateComponents([.day], from: now, to: expiration).day ?? 0
        guard wholeDays > 0 else { return "Less than 1 day left" }
        let wholeDayEnd = calendar.date(byAdding: .day, value: wholeDays, to: now) ?? now
        let remaining = min(days, wholeDays + (wholeDayEnd < expiration ? 1 : 0))
        return remaining == 1 ? "1 day left" : "\(remaining) days left"
    }
}

struct Collection: Codable, Identifiable {
    var id = UUID()
    var name: String
}

enum TagFilter: Codable, Hashable, Identifiable {
    case custom(String)
    case automatic(String)

    var id: Self { self }
    var name: String {
        switch self {
        case .custom(let name), .automatic(let name): name
        }
    }

    static let groups: [(title: String, symbol: String, filters: [String])] = [
        ("Documents", "doc.text", ["PDF", "Word", "Pages", "Text", "Documents"]),
        ("Presentations", "rectangle.on.rectangle", ["Keynote", "PowerPoint"]),
        ("Spreadsheets", "tablecells", ["Excel", "Numbers", "CSV"]),
        ("Images", "photo", ["JPEG", "PNG", "HEIC", "GIF", "Images"]),
        ("Video", "film", ["MP4", "MOV", "Video"]),
        ("Audio", "waveform", ["MP3", "Audio"]),
        ("Archives", "archivebox", ["ZIP", "Archives"])
    ]

    static var builtIn: [TagFilter] { groups.flatMap { $0.filters.map(TagFilter.automatic) } }

    func matches(_ item: Entry) -> Bool {
        !item.folder && self == .automatic(item.automaticTag)
    }
}

@MainActor @Observable final class Library {
    struct State: Codable {
        var entries: [Entry] = []
        var collections: [Collection] = []
        var tags: [String] = []
        var filterOrder: [TagFilter]?
        var hiddenFilters: Set<TagFilter>?
    }

    private struct StorageLocation: Codable {
        let bookmark: Data
        let usesDocShelfSubfolder: Bool

        func libraryURL(_ permission: URL) -> URL {
            usesDocShelfSubfolder ? permission.appending(path: "DocShelf", directoryHint: .isDirectory) : permission
        }
    }

    private struct StorageMigration: Codable {
        let destination: StorageLocation
        let names: [String]
    }

    var state = State()
    var error: String?
    let fm = FileManager.default
    let privateRoot = URL.applicationSupportDirectory
    private var storageLocation: StorageLocation?
    private var storagePermission: URL?
    private var storageIndex: URL { privateRoot.appending(path: "storage.json") }
    private var migrationIndex: URL { privateRoot.appending(path: "storage-migration.json") }
    var index: URL { privateRoot.appending(path: "library.json") }
    var trash: URL { privateRoot.appending(path: "Trash", directoryHint: .isDirectory) }
    var usesAppStorage: Bool { storageLocation == nil }
    var root: URL {
        guard let storageLocation else { return .documentsDirectory }
        guard let storagePermission else { return privateRoot.appending(path: "Unavailable Library") }
        return storageLocation.libraryURL(storagePermission)
    }
    init() {
        run {
            try fm.createDirectory(at: trash, withIntermediateDirectories: true)
            if fm.fileExists(atPath: index.path) {
                let metadata = try Data(contentsOf: index)
                state = try JSONDecoder().decode(State.self, from: metadata)
                // Old versions embedded extracted text in the metadata. Rewrite it before accessing document storage.
                if metadata.range(of: Data("\"content\"".utf8)) != nil {
                    try writeMetadata()
                }
            }
            if fm.fileExists(atPath: storageIndex.path) {
                let saved = try JSONDecoder().decode(StorageLocation.self, from: Data(contentsOf: storageIndex))
                storageLocation = saved
                storagePermission = try accessStorage(saved)
            }
            if fm.fileExists(atPath: migrationIndex.path) {
                let pending = try JSONDecoder().decode(StorageMigration.self, from: Data(contentsOf: migrationIndex))
                let permission = try accessStorage(pending.destination)
                try completeStorageMigration(pending, permission: permission)
            }
            try reconcile()
            try purge()
        }
    }

    private func accessStorage(_ location: StorageLocation) throws -> URL {
        var stale = false
        let permission = try URL(resolvingBookmarkData: location.bookmark, options: .withoutUI,
                                 relativeTo: nil, bookmarkDataIsStale: &stale)
        guard permission.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        return permission
    }

    private func completeStorageMigration(_ pending: StorageMigration, permission: URL) throws {
        let target = pending.destination.libraryURL(permission)
        let source = root
        var moved: [(from: URL, to: URL)] = []
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            if source.resolvingSymlinksInPath().path != target.resolvingSymlinksInPath().path {
                for name in pending.names {
                    let from = source.appending(path: name)
                    let to = target.appending(path: name)
                    if !fm.fileExists(atPath: from.path), fm.fileExists(atPath: to.path) {
                        moved.append((from, to))
                        continue
                    }
                    var coordinationError: NSError?
                    var moveError: Error?
                    NSFileCoordinator().coordinate(writingItemAt: from, options: .forMoving,
                                                   writingItemAt: to, options: [], error: &coordinationError) { old, new in
                        do { try fm.moveItem(at: old, to: new) }
                        catch { moveError = error }
                    }
                    if let error = moveError ?? coordinationError { throw error }
                    moved.append((from, to))
                }
            }
            try JSONEncoder().encode(pending.destination).write(to: storageIndex, options: .atomic)
            storagePermission?.stopAccessingSecurityScopedResource()
            storagePermission = permission
            storageLocation = pending.destination
            try? fm.removeItem(at: migrationIndex)
        } catch {
            var rollbackFailed = false
            for move in moved.reversed() {
                do { try fm.moveItem(at: move.to, to: move.from) }
                catch { rollbackFailed = true }
            }
            if !rollbackFailed { try? fm.removeItem(at: migrationIndex) }
            permission.stopAccessingSecurityScopedResource()
            throw error
        }
    }

    var active: [Entry] { state.entries.filter { $0.deleted == nil } }
    func entry(_ id: UUID?) -> Entry? { state.entries.first { $0.id == id } }
    func run(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
    private func writeMetadata() throws {
        try JSONEncoder().encode(state).write(to: index, options: .atomic)
    }

    func save() throws {
        try writeMetadata()
        publishDestinations()
    }

    private func publishDestinations() {
        struct Destination: Codable { let id: UUID; let name: String; let parent: UUID? }
        guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: inboxGroup) else { return }
        let folders = active.filter { $0.folder && visible($0) }.map {
            Destination(id: $0.id, name: $0.name, parent: $0.parent)
        }
        if let data = try? JSONEncoder().encode(folders) {
            try? data.write(to: container.appending(path: "destinations.json"), options: .atomic)
        }
        if let data = try? JSONEncoder().encode(state.collections) {
            try? data.write(to: container.appending(path: "smart-destinations.json"), options: .atomic)
        }
    }

    func containsStoredURL(_ url: URL) -> Bool {
        let prefix = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix)
    }

    nonisolated static func removeImportedSource(_ source: URL, matching digest: String) throws {
        var coordinationError: NSError?
        var removalError: Error?
        NSFileCoordinator().coordinate(writingItemAt: source, options: .forDeleting, error: &coordinationError) { url in
            do {
                guard try Self.digest(url) == digest else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.removeItem(at: url)
            } catch { removalError = error }
        }
        if let failure = coordinationError ?? removalError { throw failure }
    }
    var orderedFilters: [TagFilter] {
        let catalog = TagFilter.builtIn
        var seen: Set<TagFilter> = []
        return ((state.filterOrder ?? []) + catalog).filter {
            catalog.contains($0) && seen.insert($0).inserted
        }
    }

    func isFilterEnabled(_ filter: TagFilter) -> Bool {
        !(state.hiddenFilters ?? []).contains(filter)
    }

    func setFilter(_ filter: TagFilter, enabled: Bool) throws {
        let previous = state.hiddenFilters
        var hidden = previous ?? []
        if enabled { hidden.remove(filter) } else { hidden.insert(filter) }
        state.hiddenFilters = hidden
        do { try save() } catch { state.hiddenFilters = previous; throw error }
    }

    func edit(_ item: Entry, _ update: (inout Entry) -> Void) {
        guard let i = state.entries.firstIndex(where: { $0.id == item.id }) else { return }
        let old = state
        update(&state.entries[i])
        do { try save() } catch { state = old; self.error = error.localizedDescription }
    }
    func storedFile(for item: Entry) -> Entry? {
        guard item.externalBookmark == nil else { return nil }
        if let id = item.originalID {
            guard let original = entry(id), original.originalID == nil, visible(original) else { return nil }
            return original
        }
        return item
    }

    func url(_ item: Entry) -> URL {
        if item.externalBookmark != nil {
            return privateRoot.appending(path: "References").appending(path: item.id.uuidString)
        }
        if let id = item.originalID {
            if let original = entry(id), original.originalID == nil { return url(original) }
            return privateRoot.appending(path: "Unavailable").appending(path: id.uuidString)
        }
        if item.deleted != nil { return trash.appending(path: item.id.uuidString) }
        let base = entry(item.parent).map(url) ?? root
        return base.appending(path: item.diskName)
    }
    func name(_ raw: String, parent: UUID?, locked: Bool = false) throws -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty, !clean.hasPrefix("."), !clean.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let base = entry(parent).map(url) ?? root
        let stem = (clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        var candidate = clean
        var number = 2
        while fm.fileExists(atPath: base.appending(path: candidate + (locked ? ".docshelf-lock" : "")).path)
            || active.contains(where: { $0.parent == parent && $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = stem + " " + String(number) + (ext.isEmpty ? "" : "." + ext)
            number += 1
        }
        return candidate
    }
    @discardableResult
    func createFolder(_ title: String, parent: UUID?) throws -> Entry {
        if let parent {
            guard let folder = entry(parent), folder.folder, visible(folder) else {
                throw CocoaError(.fileNoSuchFile)
            }
        }
        let item = Entry(name: try name(title, parent: parent), parent: parent, folder: true)
        try fm.createDirectory(at: url(item), withIntermediateDirectories: false)
        try insert(item)
        return item
    }

    func createSmartCollection(_ name: String) throws -> Collection {
        let new = Collection(name: name)
        state.collections.append(new)
        do { try save() } catch { state.collections.removeLast(); throw error }
        return new
    }

    func duplicate(_ item: Entry) throws {
        guard !item.folder, !item.isReference, visible(item) else { return }
        var copy = item
        copy.id = UUID()
        copy.name = try name(item.name, parent: item.parent, locked: item.locked)
        copy.date = Date()
        copy.used = copy.date
        copy.favorite = false
        try fm.copyItem(at: url(item), to: url(copy))
        try insert(copy)
    }

    func insert(_ item: Entry) throws {
        var item = item
        if !item.isReference { item.fileIdentity = StoredFileIdentity(url(item), fileManager: fm) }
        state.entries.append(item)
        do { try save() } catch {
            state.entries.removeLast()
            if !item.isReference { try? fm.removeItem(at: url(item)) }
            throw error
        }
    }
    private struct DiskEntry {
        let url: URL
        let values: URLResourceValues
        let identity: StoredFileIdentity?
        let children: [DiskEntry]
    }

    func reconcile() throws {
        let previous = state
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var diskIdentityCounts: [StoredFileIdentity: Int] = [:]
        func snapshot(_ directory: URL) throws -> [DiskEntry] {
            try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                .compactMap { file in
                    let values = try file.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true else { return nil }
                    let identity = StoredFileIdentity(file, fileManager: fm)
                    if let identity { diskIdentityCounts[identity, default: 0] += 1 }
                    let children = try values.isDirectory == true ? snapshot(file) : []
                    return DiskEntry(url: file, values: values, identity: identity, children: children)
                }
        }
        let disk = try snapshot(root)
        let candidates = active.filter { !$0.isReference }
        let byParent = Dictionary(grouping: candidates, by: \.parent)
        let byIdentity = Dictionary(grouping: candidates, by: \.fileIdentity)
        var matched: Set<UUID> = []
        var scanned: [Entry] = []
        func walk(_ entries: [DiskEntry], parent: UUID?) {
            for file in entries {
                let filename = file.url.lastPathComponent
                let folder = file.values.isDirectory == true
                let samePath = byParent[parent]?.first {
                    $0.diskName == filename && $0.folder == folder && !matched.contains($0.id)
                }
                let sameIdentity = file.identity.flatMap { identity -> Entry? in
                    guard diskIdentityCounts[identity] == 1, let matches = byIdentity[identity],
                          matches.count == 1, let match = matches.first,
                          match.folder == folder, !matched.contains(match.id) else { return nil }
                    return match
                }
                let pathMatch = samePath.flatMap { entry -> Entry? in
                    guard entry.fileIdentity != file.identity, let identity = entry.fileIdentity else { return entry }
                    // Preserve metadata on in-place replacement, unless the original is elsewhere.
                    return entry.missingSince == nil && diskIdentityCounts[identity] == nil ? entry : nil
                }
                let old = sameIdentity ?? pathMatch
                let locked = old?.locked == true || (!folder && file.url.pathExtension == "docshelf-lock")
                let displayName = locked && file.url.pathExtension == "docshelf-lock" ?
                    file.url.deletingPathExtension().lastPathComponent : filename
                let date = file.values.contentModificationDate ?? .distantPast
                let size = file.values.fileSize ?? 0
                var item = old ?? Entry(name: displayName, parent: parent, folder: folder, date: date, size: size, locked: locked)
                let needsDigest = !folder && !locked && (item.digest == nil || item.size != size ||
                    date > item.date || item.ext != file.url.pathExtension ||
                    (item.fileIdentity != nil && item.fileIdentity != file.identity))
                item.name = displayName
                item.parent = parent
                item.locked = locked
                item.storedFilename = locked && !filename.hasSuffix(".docshelf-lock") ? filename : nil
                item.fileIdentity = file.identity
                item.missingSince = nil
                if locked { item.size = size }
                if needsDigest {
                    item.size = size
                    item.date = date
                    item.digest = try? Self.digest(file.url)
                }
                matched.insert(item.id)
                scanned.append(item)
                walk(file.children, parent: item.id)
            }
        }
        walk(disk, parent: nil)

        let oldEntries = Dictionary(uniqueKeysWithValues: previous.entries.map { ($0.id, $0) })
        let observed = Date()
        state.entries = scanned + previous.entries.compactMap { entry in
            guard !matched.contains(entry.id) else { return nil }
            if entry.isReference || entry.deleted != nil { return entry }
            var parent = entry.parent
            while let id = parent, let ancestor = oldEntries[id] {
                if ancestor.deleted != nil { return entry }
                parent = ancestor.parent
            }
            var missing = entry
            missing.missingSince = entry.missingSince ?? observed
            return missing
        }
        do { try save() } catch { state = previous; throw error }
    }
    nonisolated static func digest(_ url: URL) throws -> String {
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        var hash = SHA256()
        while let block = try stream.read(upToCount: 1_048_576), !block.isEmpty { hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func extract(_ url: URL, type: UTType) -> String {
        if WordDocumentText.supports(extension: url.pathExtension) {
            return WordDocumentText.extract(from: url)
        }
        if type.conforms(to: .pdf) {
            return PDFDocumentText.extract(from: url)
        }
        if type.conforms(to: .text), let file = try? FileHandle(forReadingFrom: url) {
            defer { try? file.close() }
            if let bytes = try? file.read(upToCount: 128_000) { return String(decoding: bytes, as: UTF8.self) }
        }
        if type.conforms(to: .image) {
            let request = VNRecognizeTextRequest()
            try? VNImageRequestHandler(url: url).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
        }
        return ""
    }

    func addReference(to id: UUID, digest: String, parent: UUID?) throws -> Entry {
        guard let original = entry(id), original.originalID == nil, original.digest == digest, visible(original) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if let parent {
            guard let destination = entry(parent), destination.folder, visible(destination) else {
                throw CocoaError(.fileNoSuchFile)
            }
        }
        if original.parent == parent { return original }
        if let existing = active.first(where: { $0.originalID == id && $0.parent == parent }) { return existing }
        let view = Entry(name: try name(original.name, parent: parent), parent: parent, originalID: id)
        try insert(view)
        return view
    }

    func add(_ source: URL, title: String, parent: UUID?, collection: UUID?, digest: String,
             receivedShareID: UUID? = nil) throws -> Entry {
        if let receivedShareID, let imported = state.entries.first(where: { $0.receivedShareID == receivedShareID }) {
            return imported
        }
        if let parent {
            guard let folder = entry(parent), folder.folder, visible(folder) else {
                throw CocoaError(.fileNoSuchFile)
            }
        }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var item = Entry(name: try name(title, parent: parent), parent: parent, size: size,
                         digest: digest)
        item.receivedShareID = receivedShareID
        if let collection { item.collections.insert(collection) }
        try fm.copyItem(at: source, to: url(item))
        try insert(item)
        return item
    }
    func importedEntry(at source: URL) -> Entry? {
        let selected = source.resolvingSymlinksInPath().standardizedFileURL.path
        return active.first {
            !$0.folder && !$0.isReference && visible($0) &&
            url($0).resolvingSymlinksInPath().standardizedFileURL.path == selected
        }
    }

    func addExternalReference(_ source: URL, title: String, parent: UUID?, collection: UUID?,
                              digest: String) throws -> Entry {
        if let parent {
            guard let folder = entry(parent), folder.folder, visible(folder) else { throw CocoaError(.fileNoSuchFile) }
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var validationError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do {
                guard try Self.digest(url) == digest else { throw CocoaError(.fileReadCorruptFile) }
            } catch { validationError = error }
        }
        if let error = validationError ?? coordinationError { throw error }
        let bookmark = try source.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let normalized = source.resolvingSymlinksInPath().standardizedFileURL.path
        if let existing = active.first(where: { item in
            guard item.parent == parent, let data = item.externalBookmark else { return false }
            var stale = false
            let url = try? URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            return url?.resolvingSymlinksInPath().standardizedFileURL.path == normalized
        }) { return existing }
        var item = Entry(name: try name(title, parent: parent), parent: parent,
                         externalBookmark: bookmark, externalLocation: source.deletingLastPathComponent().lastPathComponent)
        if let collection { item.collections.insert(collection) }
        try insert(item)
        return item
    }

    func moveImportedFile(_ source: URL, title: String, parent: UUID?, collection: UUID?,
                          digest: String) throws -> Entry {
        if let parent {
            guard let folder = entry(parent), folder.folder, visible(folder) else {
                throw CocoaError(.fileNoSuchFile)
            }
        }
        guard !containsStoredURL(source) else { throw CocoaError(.fileWriteUnknown) }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        var item = Entry(name: try name(title, parent: parent), parent: parent, size: size, digest: digest)
        if let collection { item.collections.insert(collection) }
        let destination = url(item)
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: source, options: .forMoving, error: &coordinationError) { coordinatedSource in
            do {
                guard try Self.digest(coordinatedSource) == digest else { throw CocoaError(.fileWriteUnknown) }
                try fm.moveItem(at: coordinatedSource, to: destination)
                item.fileIdentity = StoredFileIdentity(destination, fileManager: fm)
                state.entries.append(item)
                do { try save() } catch {
                    do {
                        try fm.moveItem(at: destination, to: coordinatedSource)
                        state.entries.removeLast()
                    } catch {
                        // Keep the moved file and its in-memory entry if the provider will not accept rollback.
                    }
                    throw error
                }
            } catch { moveError = error }
        }
        if let error = moveError ?? coordinationError { throw error }
        return item
    }

    func move(_ item: Entry, to parent: UUID?, title: String? = nil) throws {
        if let parent {
            guard let folder = entry(parent), folder.folder, visible(folder) else {
                throw CocoaError(.fileNoSuchFile)
            }
        }
        var ancestor = parent
        while let current = entry(ancestor) {
            guard current.id != item.id else { throw CocoaError(.fileWriteInvalidFileName) }
            ancestor = current.parent
        }
        guard parent != item.parent || (title != nil && title != item.name) else { return }
        var changed = item
        changed.name = try name(title ?? item.name, parent: parent, locked: item.locked)
        changed.storedFilename = nil
        changed.parent = parent
        try relocate(item, changed)
    }
    func relocate(_ old: Entry, _ new: Entry) throws {
        guard let i = state.entries.firstIndex(where: { $0.id == old.id }) else { return }
        let from = url(old)
        let to = url(new)
        if !old.isReference { try fm.moveItem(at: from, to: to) }
        state.entries[i] = new
        do { try save() } catch {
            state.entries[i] = old
            if !old.isReference { try? fm.moveItem(at: to, to: from) }
            throw error
        }
    }
    func discard(_ item: Entry) throws {
        var changed = item
        changed.deleted = Date()
        try relocate(item, changed)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [item.id.uuidString])
    }
    func visible(_ item: Entry) -> Bool {
        guard item.deleted == nil, item.missingSince == nil else { return false }
        if let parentID = item.parent {
            guard let parent = entry(parentID), visible(parent) else { return false }
        }
        return item.originalID == nil || storedFile(for: item) != nil
    }
    func restore(_ item: Entry) throws {
        guard item.externalBookmark != nil || storedFile(for: item) != nil else { throw CocoaError(.fileNoSuchFile) }
        var changed = item
        changed.deleted = nil
        if let parent = entry(item.parent), !visible(parent) { changed.parent = nil }
        changed.name = try name(item.name, parent: changed.parent, locked: item.locked)
        changed.storedFilename = nil
        try relocate(item, changed)
    }
    func purge() throws {
        let now = Date()
        for item in state.entries {
            guard let deleted = item.deleted, TrashRetention.deadline(after: deleted) <= now else { continue }
            let file = url(item)
            if !item.isReference, fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            var ids: Set<UUID> = [item.id]
            func descend(_ parent: UUID) {
                for child in state.entries where child.parent == parent && child.deleted == nil {
                    ids.insert(child.id)
                    descend(child.id)
                }
            }
            descend(item.id)
            state.entries.removeAll { entry in
                ids.contains(entry.id) || (entry.originalID.map { ids.contains($0) } ?? false)
            }
            try save()
        }
    }
    func remind(_ item: Entry, at date: Date) async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else {
            throw CocoaError(.userCancelled)
        }
        let note = UNMutableNotificationContent()
        note.title = "File reminder"
        note.body = item.name
        note.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: item.id.uuidString, content: note, trigger: trigger))
    }
}

extension Library {
    func protect(_ item: Entry, password: String) throws {
        guard password.count >= 8, !item.isReference, !item.folder else { throw CocoaError(.validationMissingMandatoryProperty) }
        let input = try Data(contentsOf: url(item))
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        let box = try AES.GCM.seal(input, using: Self.key(password, salt: salt))
        guard let combined = box.combined else { throw CocoaError(.fileWriteUnknown) }
        var changed = item
        changed.locked = true
        changed.digest = nil
        guard !fm.fileExists(atPath: url(changed).path) else { throw CocoaError(.fileWriteFileExists) }
        try (salt + combined).write(to: url(changed), options: [.atomic, .completeFileProtection])
        changed.fileIdentity = StoredFileIdentity(url(changed), fileManager: fm)
        changed.size = salt.count + combined.count
        do {
            try fm.removeItem(at: url(item))
            guard let i = state.entries.firstIndex(where: { $0.id == item.id }) else { return }
            state.entries[i] = changed
            do { try save() } catch {
                state.entries[i] = item
                try input.write(to: url(item), options: .atomic)
                throw error
            }
        } catch {
            if fm.fileExists(atPath: url(item).path) { try? fm.removeItem(at: url(changed)) }
            throw error
        }
    }
    func decrypt(_ item: Entry, password: String) throws -> URL {
        let data = try Data(contentsOf: url(item))
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst(16)), using: Self.key(password, salt: data.prefix(16)))
        let dir = try exportDirectory()
        let destination = dir.appending(path: item.name)
        try clear.write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }
    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        var key = Data(count: 32)
        let result = key.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count,
                                     bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                                     output.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard result == kCCSuccess else { throw CocoaError(.fileReadUnknown) }
        return SymmetricKey(data: key)
    }
    func backUpLocalFiles(to folder: URL) throws -> String {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let target = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let library = root.resolvingSymlinksInPath().standardizedFileURL.path
        let appContainer = URL.documentsDirectory.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL.path
        guard ![library, appContainer].contains(where: { target == $0 || target.hasPrefix($0 + "/") }) else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "Choose a backup folder outside the DocShelf library and app folder."
            ])
        }

        try reconcile()
        let items = active.filter { $0.parent == nil && !$0.isReference && visible($0) }
        let stamp = Date.now.formatted(.iso8601.year().month().day())
        let name = "DocShelf Backup \(stamp) \(UUID().uuidString.prefix(8))"
        var coordinationError: NSError?
        var backupError: Error?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { destination in
            let backup = destination.appending(path: name, directoryHint: .isDirectory)
            do {
                try fm.createDirectory(at: backup, withIntermediateDirectories: false)
                do {
                    for item in items {
                        try fm.copyItem(at: url(item), to: backup.appending(path: item.diskName))
                    }
                } catch {
                    try? fm.removeItem(at: backup)
                    throw error
                }
            } catch { backupError = error }
        }
        if let error = backupError ?? coordinationError { throw error }
        return name
    }

    func exportDirectory() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    func zip(_ items: [Entry], title: String) throws -> URL {
        let shell = try exportDirectory()
        let output = shell.appending(path: title + ".zip")
        var archive = ZipArchive()
        func append(_ item: Entry, path: String) throws {
            if item.folder {
                try archive.append(path + "/", data: Data())
                for (child, filename) in archiveNames(active.filter { $0.parent == item.id && visible($0) }) {
                    try append(child, path: path + "/" + filename)
                }
            } else {
                let source = url(item)
                let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 128 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                try archive.append(path, data: Data(contentsOf: source))
            }
        }
        for (item, filename) in archiveNames(items) {
            try append(item, path: title + "/" + filename)
        }
        try archive.finish().write(to: output, options: .atomic)
        return output
    }
    func exportFolder(_ items: [Entry], title: String) throws -> URL {
        let staging = try exportDirectory()
        let folder = staging.appending(path: title, directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            for (item, filename) in archiveNames(items) {
                try fm.copyItem(at: url(item), to: folder.appending(path: filename))
            }
            return folder
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
    private func archiveNames(_ items: [Entry]) -> [(Entry, String)] {
        var usedNames: Set<String> = []
        return items.filter { $0.externalBookmark == nil }.map { item in
            let original = item.originalID == nil ? url(item).lastPathComponent :
                item.name + ((storedFile(for: item)?.locked ?? false) ? ".docshelf-lock" : "")
            let stem = (original as NSString).deletingPathExtension
            let ext = (original as NSString).pathExtension
            var filename = original
            var suffix = 2
            while !usedNames.insert(filename.lowercased()).inserted {
                filename = stem + " " + String(suffix) + (ext.isEmpty ? "" : "." + ext)
                suffix += 1
            }
            return (item, filename)
        }
    }
    func compress(_ item: Entry) throws -> URL {
        guard !item.folder, !item.locked else { throw CocoaError(.fileReadUnsupportedScheme) }
        guard item.size <= 128 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let source = try Data(contentsOf: url(item))
        let data = try (source as NSData).compressed(using: .zlib) as Data
        let output = try exportDirectory().appending(path: item.name + ".zlib")
        try data.write(to: output)
        return output
    }
}

struct ZipArchive {
    private var body = Data()
    private var directory = Data()
    private var count: UInt16 = 0
    private static let crcTable: [UInt32] = (0..<256).map { byte in
        var crc = UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        return crc
    }

    mutating func append(_ path: String, data: Data) throws {
        let name = Data(path.utf8)
        guard body.count + data.count < 128 * 1024 * 1024,
              let size = UInt32(exactly: data.count), let offset = UInt32(exactly: body.count),
              let length = UInt16(exactly: name.count), count < UInt16.max else { throw CocoaError(.fileReadTooLarge) }
        let crc = ~data.reduce(UInt32.max) { ($0 >> 8) ^ Self.crcTable[Int(($0 ^ UInt32($1)) & 255)] }
        var fields = Data()
        fields.le(UInt16(20))
        fields.le(UInt16(0x800))
        fields.le(UInt16(0))
        fields.le(UInt16(0))
        fields.le(UInt16(33))
        fields.le(crc)
        fields.le(size)
        fields.le(size)
        fields.le(length)
        fields.le(UInt16(0))
        body.le(UInt32(0x04034b50))
        body.append(fields)
        body.append(name)
        body.append(data)
        directory.le(UInt32(0x02014b50))
        directory.le(UInt16(20))
        directory.append(fields)
        directory.le(UInt16(0))
        directory.le(UInt16(0))
        directory.le(UInt16(0))
        directory.le(UInt32(path.hasSuffix("/") ? 16 : 0))
        directory.le(offset)
        directory.append(name)
        count += 1
    }
    mutating func finish() -> Data {
        let offset = UInt32(body.count)
        body.append(directory)
        body.le(UInt32(0x06054b50))
        body.le(UInt16(0))
        body.le(UInt16(0))
        body.le(count)
        body.le(count)
        body.le(UInt32(directory.count))
        body.le(offset)
        body.le(UInt16(0))
        return body
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) {
        var bytes = value.littleEndian
        Swift.withUnsafeBytes(of: &bytes) { append(contentsOf: $0) }
    }
}
