import UserNotifications
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import QuickLookThumbnailing
import CoreTransferable
import AppIntents

let accent = Color(uiColor: .systemBlue)
let inboxGroup = "group.com.docshelf.filemanager"

@main struct DocShelfApp: App {
    @UIApplicationDelegateAdaptor(DocShelfAppDelegate.self) private var appDelegate
    @State private var library = Library()
    @AppStorage("docshelf.appearance") private var appearance: DocShelfAppearance = .system

    var body: some Scene {
        WindowGroup {
            Workspace()
                .environment(library)
                .tint(accent)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}

private let deletionNoticeAction = "com.docshelf.filemanager.before-delete"
private let deletionNoticePending = "docshelf.quickAction.deletionNotice"
private let deletionNoticeNotification = Notification.Name("DocShelfDeletionNotice")

final class DocShelfAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = session.configuration
        configuration.delegateClass = DocShelfSceneDelegate.self
        return configuration
    }
}

final class DocShelfSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let action = options.shortcutItem { _ = handle(action) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(handle(shortcutItem))
    }

    private func handle(_ action: UIApplicationShortcutItem) -> Bool {
        guard action.type == deletionNoticeAction else { return false }
        UserDefaults.standard.set(true, forKey: deletionNoticePending)
        NotificationCenter.default.post(name: deletionNoticeNotification, object: nil)
        return true
    }
}

private let shortcutImportKey = "docshelf.shortcut.pendingImport"
private let shortcutImportNotification = Notification.Name("DocShelfShortcutImport")

struct ImportToDocShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Import to DocShelf"
    static let description = IntentDescription("Import a file into DocShelf, or open the Files picker if no file was supplied.")
    static let openAppWhenRun = true

    @Parameter(title: "File")
    var file: IntentFile?

    @MainActor
    func perform() async throws -> some IntentResult {
        if let file {
            let fm = FileManager.default
            guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: inboxGroup) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let inbox = container.appending(path: "Inbox")
            let id = UUID().uuidString
            let staged = inbox.appending(path: "." + id)
            let suggested = (file.filename as NSString).lastPathComponent
            let filename = suggested.isEmpty || suggested.hasPrefix(".") ? "Imported File" : suggested
            do {
                try fm.createDirectory(at: staged, withIntermediateDirectories: true)
                try file.data.write(to: staged.appending(path: filename), options: .atomic)
                try fm.moveItem(at: staged, to: inbox.appending(path: id))
            } catch {
                try? fm.removeItem(at: staged)
                throw error
            }
        }
        UserDefaults.standard.set(file == nil ? "picker" : "inbox", forKey: shortcutImportKey)
        NotificationCenter.default.post(name: shortcutImportNotification, object: nil)
        return .result()
    }
}

struct DocShelfShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ImportToDocShelfIntent(),
                    phrases: ["Import a file into \(.applicationName)"],
                    shortTitle: "Import to DocShelf",
                    systemImageName: "arrow.down.document")
    }
}

enum Place: Hashable {
    case folder(UUID), contents(UUID), collection(UUID), collectionList, trash, duplicates, search(SearchScope)
    case storage, largestFiles, leastRecentlyUsed, folderList
}
enum SearchScope: Hashable {
    case library, collection(UUID), smartCollection(UUID)
}

enum Order: String, CaseIterable {
    case recent = "Recents", name = "Name", date = "Date added"
}
extension UTType {
    static let docshelfEntry = UTType(exportedAs: "com.docshelf.filemanager.entry")
}

struct DraggedFile: Codable, Transferable {
    var id: UUID
    var fileURL: URL? = nil
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .docshelfEntry) { item in
            try JSONEncoder().encode(item.id)
        } importing: { data in
            DraggedFile(id: try JSONDecoder().decode(UUID.self, from: data))
        }
        FileRepresentation(exportedContentType: .item) { item in
            guard let url = item.fileURL else { throw CocoaError(.fileNoSuchFile) }
            return SentTransferredFile(url, allowAccessingOriginalFile: false)
        }.exportingCondition { $0.fileURL != nil }
    }
}
struct PresentedURL: Identifiable {
    let url: URL
    var id: URL { url }
}
struct FileAction: Identifiable {
    let entry: Entry
    let kind: Kind
    var id: String { entry.id.uuidString + kind.rawValue }
    enum Kind: String { case rename = "Rename", move = "Move", organize = "Organize", protect = "Password protect", unlock = "Unlock" }
}
struct Draft: Identifiable {
    var id = UUID()
    let url: URL
    let digest: String
    var name: String
    let category: String
    let inboxFile: URL?
    let parent: UUID?
    let collection: UUID?
    var moveSource: URL? = nil
    var holdsSourceAccess = false
    var needsOriginal = false
    var reminder: Date?
    var shareBatchID: UUID?
}

struct ImportBatch: Identifiable {
    enum Kind { case picker, sharedMove, individual }
    let id = UUID()
    let drafts: [Draft]
    let kind: Kind
}

@MainActor private final class DropBatch {
    var results: [Int: Result<URL, Error>] = [:]
}

private final class ExternalFilePreview: NSObject, NSFilePresenter {
    let url: URL
    let presentedItemOperationQueue = OperationQueue()
    var presentedItemURL: URL? { url }
    private var hasAccess = false

    init(bookmark: Data) throws {
        var stale = false
        self.url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        super.init()
        hasAccess = url.startAccessingSecurityScopedResource()
        var error: NSError?
        var readable = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) {
            readable = FileManager.default.isReadableFile(atPath: $0.path)
        }
        if let error { throw error }
        guard readable else { throw CocoaError(.fileReadNoPermission) }
        NSFileCoordinator.addFilePresenter(self)
    }

    func close() {
        NSFileCoordinator.removeFilePresenter(self)
        releaseAccess()
    }

    private func releaseAccess() {
        if hasAccess {
            url.stopAccessingSecurityScopedResource()
            hasAccess = false
        }
    }

    deinit { releaseAccess() }
}

struct Workspace: View {
    @Environment(Library.self) private var lib
    @Environment(\.scenePhase) private var phase
    private enum Tab: Hashable { case home, storage, favorites }
    @State private var selecting = false
    @State private var tab: Tab = .home
    @State private var homePath: [Place] = []
    @State private var notifications = false
    @State private var favoritesPath: [Place] = []
    @State private var storagePath: [Place] = []
    private var path: [Place] {
        get {
            switch tab {
            case .home: homePath
            case .favorites: favoritesPath
            case .storage: storagePath
            }
        }
        nonmutating set {
            switch tab {
            case .home: homePath = newValue
            case .favorites: favoritesPath = newValue
            case .storage: storagePath = newValue
            }
        }
    }
    @State private var importing = false
    @State private var managingTags = false
    @State private var showingSettings = false
    @State private var settingsShowDeletionNotice = false
    @AppStorage("docshelf.tripleTapImport") private var tripleTapImport = false
    @State private var queuedImports: [ImportBatch] = []
    @State private var loading = false
    @State private var preview: URL?
    @State private var externalPreview: ExternalFilePreview?
    @State private var unlockedURL: URL?
    @State private var share: PresentedURL?
    @State private var action: FileAction?
    @State private var editor: String?
    @State private var title = ""

    @State private var presentedDraft: ImportBatch?
    @State private var finishingDraft: ImportBatch?

    func showNextDraft() {
        guard !importing, presentedDraft == nil, finishingDraft == nil else { return }
        guard !queuedImports.isEmpty else { return }
        let draft = queuedImports.removeFirst()
        finishingDraft = draft
        presentedDraft = draft
    }

    func finishDraft() {
        guard let batch = finishingDraft else { return }
        finishingDraft = nil
        for draft in batch.drafts {
            if draft.holdsSourceAccess { draft.moveSource?.stopAccessingSecurityScopedResource() }
            if let inboxFile = draft.inboxFile {
                try? FileManager.default.removeItem(at: inboxFile.deletingLastPathComponent())
            }
            try? FileManager.default.removeItem(at: draft.url.deletingLastPathComponent())
        }
        showNextDraft()
        if finishingDraft == nil { processDeletionNotice(); processShortcut(); checkInbox() }
    }
    var destination: UUID? {
        switch path.last {
        case .folder(let id), .contents(let id): return id
        default: return nil
        }
    }
    var collection: UUID? {
        if case .collection(let id) = path.last { return id }
        return nil
    }

    var body: some View {
        @Bindable var lib = lib
        TabView(selection: $tab) {
            navigation(path: $homePath, tab: .home)
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Home", systemImage: "house") }
                .tag(Tab.home)
            navigation(path: $storagePath, tab: .storage)
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag(Tab.storage)
            navigation(path: $favoritesPath, tab: .favorites)
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Favorites", systemImage: "star") }
                .tag(Tab.favorites)
        }
         .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selecting { dock }
        }
        .onChange(of: path) { selecting = false }
        .onChange(of: tab) { selecting = false }
        .simultaneousGesture(
            TapGesture(count: 3).onEnded { openTripleTapImport() },
            including: tripleTapImport ? .all : .none
        )
        .sheet(isPresented: $notifications) { ReminderInbox() }
        .sheet(isPresented: $importing, onDismiss: {
            showNextDraft()
            processShortcut()
            checkInbox()
        }) {
            OpenInPlacePicker { selected in
                if !selected.isEmpty { prepare(selected, fromInbox: false, moveFromFiles: true) }
                importing = false
            }
        }
        .sheet(item: $presentedDraft, onDismiss: finishDraft) { batch in
            if let first = batch.drafts.first {
                switch batch.kind {
                case .individual:
                    ImportSheet(draft: first, parent: first.parent, collection: first.collection).environment(lib)
                case .picker, .sharedMove:
                    BatchImportSheet(batch: batch, first: first).environment(lib)
                }
            }
        }
        .sheet(item: $action, onDismiss: {
            if let unlockedURL { preview = unlockedURL }
        }) { action in
            ActionSheet(action: action) { url in
                unlockedURL = url
                lib.edit(action.entry) { $0.used = Date() }
            }.environment(lib)
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            settingsShowDeletionNotice = false
            processDeletionNotice()
            processShortcut()
        }) { DocShelfSettings(showDeletionNotice: settingsShowDeletionNotice) }
        .sheet(isPresented: $managingTags) { TagManager().environment(lib) }
        .sheet(item: $share) { Activity(items: [$0.url]) }
        .quickLookPreview($preview)
        .onChange(of: preview) { _, value in
            if value == nil, let externalPreview {
                externalPreview.close()
                self.externalPreview = nil
            }
            if value == nil, let unlockedURL {
                try? FileManager.default.removeItem(at: unlockedURL.deletingLastPathComponent())
                self.unlockedURL = nil
            }
        }
        .alert(editor ?? "", isPresented: Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) { editor = nil }
            Button("Create") { create() }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("DocShelf", isPresented: Binding(get: { lib.error != nil }, set: { if !$0 { lib.error = nil } })) {
            Button("OK") { lib.error = nil }
        } message: { Text(lib.error ?? "") }
        .overlay { if loading { ProgressView("Preparing files…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)) } }
        .onOpenURL { url in if url.isFileURL { prepare([url], fromInbox: false) } }
        .task { processDeletionNotice(); processShortcut(); checkInbox() }
        .onReceive(NotificationCenter.default.publisher(for: deletionNoticeNotification)) { _ in processDeletionNotice() }
        .onReceive(NotificationCenter.default.publisher(for: shortcutImportNotification)) { _ in processShortcut() }
        .onChange(of: phase) { _, phase in
            if phase == .active {
                lib.run { try lib.reconcile(); try lib.purge() }
                processDeletionNotice()
                processShortcut()
                checkInbox()
            }
        }
    }

    private func navigation(path navigationPath: Binding<[Place]>, tab: Tab) -> some View {
        NavigationStack(path: navigationPath) {
            Group {
                switch tab {
                case .home: browser(nil).navigationTitle("Home")
                case .favorites: browser(nil, favorites: true).navigationTitle("Favorites")
                case .storage: browser(.storage).navigationTitle("Storage")
                }
            }
                .toolbar {
                    if tab == .home && !selecting {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Notifications", systemImage: "bell.fill") { notifications = true }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("Settings", systemImage: "gearshape") { showingSettings = true }
                        }
                    }
                }
                .navigationDestination(for: Place.self) { place in
                    Group {
                        if case .search(let scope) = place {
                            DocShelfSearch(scope: scope, open: open)
                                .navigationBarTitleDisplayMode(.inline)
                        } else if case .contents(let id) = place {
                            CollectionContents(collectionID: id, open: open)
                                .navigationBarTitleDisplayMode(.inline)
                        } else {
                            browser(place)
                        }
                    }
                    .navigationTitle(label(place))
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            switch place {
                            case _ where selecting: EmptyView()
                            case .contents(let id):
                                Button("Show Grid", systemImage: "square.grid.2x2") { path[path.count - 1] = .folder(id) }
                            case .folder(let id):
                                Button("Show Tree", systemImage: "list.bullet.indent") { path[path.count - 1] = .contents(id) }
                            default: EmptyView()
                            }
                        }
                    }

                }
        }
    }

    func browser(_ place: Place?, favorites: Bool = false) -> some View {
        Browser(place: place, favoritesOnly: favorites, open: open, descend: descend, perform: perform, export: export,
                receive: receive, manageTags: { managingTags = true }, selecting: $selecting)
    }

    private var dock: some View {
        HStack(alignment: .bottom) {
            HStack(spacing: 0) {
                tabButton(.home, title: "Home", symbol: "house")
                tabButton(.storage, title: "Storage", symbol: "internaldrive")
                tabButton(.favorites, title: "Favorites", symbol: "star")
            }.padding(4).shelfGlass(in: Capsule())
            Spacer(minLength: 8)
            if searchScope(at: path.last) != nil || path.last == .folderList || path.last == .collectionList {
                controls(path.last)
            }
        }.padding(.horizontal, 16).padding(.bottom, 4)
    }

    private func tabButton(_ target: Tab, title: String, symbol: String) -> some View {
        Button {
            tab = target
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.caption.weight(.medium))
            }
            .foregroundStyle(tab == target ? Color.accentColor : Color.primary)
            .frame(maxWidth: 90, minHeight: 52)
            .background(tab == target ? Color.primary.opacity(0.08) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == target ? .isSelected : [])
    }

    private func controls(_ place: Place?) -> some View {
        VStack(spacing: 10) {
            addControl(at: place).frame(width: 52, height: 52).foregroundStyle(.white).tint(.white).background(accent, in: Circle()).shadow(color: accent.opacity(0.26), radius: 9, y: 4)
            if let scope = searchScope(at: place) {
                searchButton(scope: scope).frame(width: 58, height: 58).shelfGlass(in: Circle())
            }
        }.labelStyle(.iconOnly).font(.title2).tint(.primary)

    }

    private func searchButton(scope: SearchScope) -> some View {
        Button("Search", systemImage: "magnifyingglass") { descend(.search(scope)) }
    }

    private func showNewFolder() {
        title = ""
        editor = "New Folder"
    }

    func searchScope(at place: Place?) -> SearchScope? {
        switch place {
        case nil: .library
        case .folder(let id), .contents(let id): .collection(id)
        case .collection(let id): .smartCollection(id)
        default: nil
        }
    }

    @ViewBuilder func addControl(at place: Place?) -> some View {
        switch place {
        case .collectionList:
            Button("New Smart Collection", systemImage: "plus") {
                title = ""
                editor = "New Smart Collection"
            }
        case .collection:
            Button("Import into Smart Collection", systemImage: "plus") { importing = true }
        default:
            Menu("Add", systemImage: "plus") {
                Button("Import Files", systemImage: "arrow.down.document") { importing = true }
                Button("New Folder", systemImage: Entry.collectionSymbol) { showNewFolder() }
            }
        }
    }

    func label(_ place: Place) -> String {
        switch place {
        case .folder(let id), .contents(let id): lib.entry(id)?.name ?? "Collection"
        case .collection(let id): lib.state.collections.first { $0.id == id }?.name ?? "Smart Collection"
        case .collectionList: "Smart Collections"
        case .folderList: "All Folders"
        case .trash: "Recently Deleted"
        case .duplicates: "Duplicates"
        case .storage: "Manage Storage"
        case .largestFiles: "Largest Files"
        case .leastRecentlyUsed: "Least Recently Used"
        case .search: "Search"
        }
    }
    func descend(_ place: Place) {
        if path.last != place { path.append(place) }
    }
    func open(_ item: Entry) {
        if item.folder {
            descend(.folder(item.id))
        } else if let bookmark = item.externalBookmark {
            do {
                let external = try ExternalFilePreview(bookmark: bookmark)
                externalPreview = external
                preview = external.url
                lib.edit(item) { $0.used = Date() }
            } catch {
                lib.error = "DocShelf couldn’t open the original. It may have moved, been deleted, or lost its Files permission."
            }
        } else if let stored = lib.storedFile(for: item) {
            if stored.locked {
                action = FileAction(entry: stored, kind: .unlock)
            } else {
                preview = lib.url(stored)
                lib.edit(stored) { $0.used = Date() }
                if item.id != stored.id { lib.edit(item) { $0.used = Date() } }
            }
        }
    }
    func perform(_ item: Entry, _ kind: FileAction.Kind) { action = FileAction(entry: item, kind: kind) }
    func export(_ entries: [Entry], _ mode: String) {
        lib.run {
            let output: URL
            switch mode {
            case "Folder": output = try lib.exportFolder(entries, title: "DocShelf Files")
            case "Zip": output = try lib.zip(entries, title: "DocShelf Files")
            case "Compress":
                guard let item = entries.first else { return }
                output = try lib.compress(item)
            default:
                guard let item = entries.first else { return }
                output = lib.url(item)
            }
            share = PresentedURL(url: output)
        }
    }
    func create() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lib.run {
            switch editor {
            case "New Folder": try lib.createFolder(clean, parent: destination)
            case "New Smart Collection": _ = try lib.createSmartCollection(clean)
            default: break
            }
        }
        editor = nil
    }

    func processDeletionNotice() {
        guard !importing, !managingTags, !loading, presentedDraft == nil, finishingDraft == nil,
              preview == nil, share == nil, action == nil, editor == nil,
              UserDefaults.standard.bool(forKey: deletionNoticePending) else { return }
        UserDefaults.standard.removeObject(forKey: deletionNoticePending)
        settingsShowDeletionNotice = true
        showingSettings = true
    }

    func openTripleTapImport() {
        guard tripleTapImport, !importing, !showingSettings, !managingTags, !loading,
              presentedDraft == nil, finishingDraft == nil, preview == nil, share == nil, action == nil,
              editor == nil, lib.error == nil else { return }
        importing = true
    }

    func processShortcut() {
        guard !showingSettings, !loading, !importing, presentedDraft == nil, finishingDraft == nil,
              let action = UserDefaults.standard.string(forKey: shortcutImportKey) else { return }
        UserDefaults.standard.removeObject(forKey: shortcutImportKey)
        if action == "picker" { importing = true }
        else { checkInbox() }
    }

    func checkInbox() {
        guard queuedImports.isEmpty, finishingDraft == nil, !loading, !importing, !showingSettings, let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: inboxGroup) else { return }
        let inbox = root.appending(path: "Inbox")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let files = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }
        if !files.isEmpty { prepare(files, fromInbox: true) }
    }
    func receive(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { !$0.hasItemConformingToTypeIdentifier("com.docshelf.filemanager.entry") }
        guard !files.isEmpty else { return false }
        let parent = destination
        let targetCollection = collection
        let count = files.count
        let batch = DropBatch()
        for (index, provider) in files.enumerated() {
            Self.stageDrop(provider) { result in
                Task { @MainActor in
                    batch.results[index] = result
                    guard batch.results.count == count else { return }
                    let urls = batch.results.sorted { $0.key < $1.key }.compactMap { try? $0.value.get() }
                    if urls.count < count { lib.error = "DocShelf couldn’t read one or more dropped files." }
                    prepare(urls, fromInbox: false, staged: true, parent: parent, targetCollection: targetCollection)
                }
            }
        }
        return true
    }

    nonisolated static func stageDrop(_ provider: NSItemProvider, completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let suggestedName = provider.suggestedName
        if let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .fileURL) }) {
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                completion(Result {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    return try copyDrop(url, name: suggestedName)
                })
            }
        } else {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, error in
                completion(Result {
                    let url = (value as? URL) ?? (value as? Data).flatMap {
                        URL(dataRepresentation: $0, relativeTo: nil)
                    }
                    guard let url, url.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                    return try copyDrop(url, name: nil)
                })
            }
        }
    }

    nonisolated static func copyDrop(_ url: URL, name: String?) throws -> URL {
        let fm = FileManager.default
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let suggested = name.map { ($0 as NSString).lastPathComponent } ?? url.lastPathComponent
        let name = (suggested as NSString).pathExtension.isEmpty && !url.pathExtension.isEmpty
            ? suggested + "." + url.pathExtension : suggested
        let copy = dir.appending(path: name)
        do { try fm.copyItem(at: url, to: copy); return copy }
        catch { try? fm.removeItem(at: dir); throw error }
    }

    private func saveSharedFile(_ source: URL, choice: ShareDestination) async throws -> String? {
        let package = source.deletingLastPathComponent()
        guard let receipt = UUID(uuidString: package.lastPathComponent) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let digest = try await Task.detached(priority: .userInitiated) {
            try Library.digest(source)
        }.value
        let chosenFolder = lib.entry(choice.id)
        let parent = chosenFolder.flatMap { $0.folder && lib.visible($0) ? $0.id : nil }
        let collection = lib.state.collections.first { $0.id == choice.smartID }?.id
        let requestedName = choice.name ?? source.lastPathComponent
        let title = (requestedName as NSString).pathExtension.isEmpty && !source.pathExtension.isEmpty
            ? requestedName + "." + source.pathExtension : requestedName
        let item = try lib.add(source, title: title, parent: parent, collection: collection,
                               digest: digest, receivedShareID: receipt)
        try FileManager.default.removeItem(at: package)
        var notices: [String] = []
        if choice.id != nil && parent == nil {
            notices.append("Saved \(item.name) in Files because its original destination is no longer available.")
        }
        if let reminder = choice.reminder {
            do { try await lib.remind(item, at: reminder) }
            catch { notices.append("Saved \(item.name), but DocShelf couldn’t set its reminder.") }
        }
        return notices.isEmpty ? nil : notices.joined(separator: " ")
    }

    func prepare(_ sources: [URL], fromInbox: Bool, staged: Bool = false,
                 moveFromFiles: Bool = false, parent: UUID? = nil, targetCollection: UUID? = nil) {
        guard !sources.isEmpty else { return }
        loading = true
        let parent = staged ? parent : destination
        let targetCollection = staged ? targetCollection : collection
        let scopedSources = moveFromFiles ? Set(sources.filter { $0.startAccessingSecurityScopedResource() }) : []
        Task {
            var finished: [Draft] = []
            var failure: String?
            var notices: [String] = []
            for source in sources {
                var retainedAccess = false
                defer {
                    if staged { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
                    if !retainedAccess && scopedSources.contains(source) { source.stopAccessingSecurityScopedResource() }
                }
                do {
                    let choice: ShareDestination?
                    if fromInbox {
                        let metadata = source.deletingLastPathComponent().appending(path: ".destination")
                        choice = FileManager.default.fileExists(atPath: metadata.path)
                            ? try JSONDecoder().decode(ShareDestination.self, from: Data(contentsOf: metadata))
                            : nil
                    } else {
                        choice = nil
                    }
                    if let choice, choice.moveOriginalFromFiles != true {
                        if let notice = try await saveSharedFile(source, choice: choice) { notices.append(notice) }
                        continue
                    }
                    var draft = try await Task.detached(priority: .userInitiated) {
                        let fm = FileManager.default
                        let access = source.startAccessingSecurityScopedResource()
                        defer { if access { source.stopAccessingSecurityScopedResource() } }
                        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
                        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                        let local = dir.appending(path: source.lastPathComponent)
                        do {
                            let coordinator = NSFileCoordinator()
                            var coordinationError: NSError?
                            var copyError: Error?
                            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) {
                                do { try fm.copyItem(at: $0, to: local) } catch { copyError = error }
                            }
                            if let error = coordinationError ?? copyError { throw error }
                            let item = Entry(name: local.lastPathComponent)
                            return Draft(url: local, digest: try Library.digest(local),
                                         name: item.name, category: item.category, inboxFile: fromInbox ? source : nil,
                                         parent: parent, collection: targetCollection)
                        } catch { try? fm.removeItem(at: dir); throw error }
                    }.value
                    draft.needsOriginal = !fromInbox && !moveFromFiles
                    if moveFromFiles {
                        draft.moveSource = source
                        retainedAccess = scopedSources.contains(source)
                        draft.holdsSourceAccess = retainedAccess
                        if let stored = lib.importedEntry(at: source) { draft.name = stored.name }
                    }
                    if let choice {
                        draft = Draft(url: draft.url, digest: draft.digest, name: draft.name,
                                      category: draft.category, inboxFile: source, parent: choice.id,
                                      collection: choice.smartID, needsOriginal: choice.moveOriginalFromFiles == true,
                                      reminder: choice.reminder, shareBatchID: choice.batchID)
                        if let name = choice.name, !name.isEmpty {
                            draft.name = (name as NSString).pathExtension.isEmpty && !source.pathExtension.isEmpty
                                ? name + "." + source.pathExtension : name
                        }
                    }
                    finished.append(draft)
                } catch { failure = error.localizedDescription }
            }
            loading = false
            if moveFromFiles, !finished.isEmpty {
                queuedImports.append(ImportBatch(drafts: finished, kind: .picker))
            } else {
                let grouped = Dictionary(grouping: finished.compactMap { draft in
                    draft.shareBatchID.map { (id: $0, draft: draft) }
                }, by: { $0.id })
                var emitted: Set<UUID> = []
                for draft in finished {
                    if let id = draft.shareBatchID {
                        if emitted.insert(id).inserted, let group = grouped[id] {
                            queuedImports.append(ImportBatch(drafts: group.map { $0.draft }, kind: .sharedMove))
                        }
                    } else {
                        queuedImports.append(ImportBatch(drafts: [draft], kind: .individual))
                    }
                }
            }
            showNextDraft()
            if let failure { notices.append(failure) }
            if !notices.isEmpty { lib.error = notices.joined(separator: "\n") }
        }
    }
}

private extension View {
    @ViewBuilder
    func shelfGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay { shape.stroke(.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false) }
        }
    }
}

private struct ReminderInbox: View {
    @Environment(\.dismiss) private var dismiss
    @State private var reminders: [UNNotificationRequest] = []

    var body: some View {
        NavigationStack {
            List(reminders, id: \.identifier) { reminder in
                Label(reminder.content.body, systemImage: "bell")
            }
            .overlay {
                if reminders.isEmpty {
                    ContentUnavailableView("No new notifications", systemImage: "bell",
                        description: Text("File reminders and updates will appear here."))
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task {
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                reminders = delivered.sorted { $0.date > $1.date }.map(\.request)
            }
        }
    }
}
