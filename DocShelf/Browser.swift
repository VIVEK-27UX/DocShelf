import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct Browser: View {
    @Environment(Library.self) private var lib
    let place: Place?
    let favoritesOnly: Bool
    @State private var editingNote: Entry?
    @State private var noteText = ""
    let open: (Entry) -> Void
    let descend: (Place) -> Void
    let perform: (Entry, FileAction.Kind) -> Void
    let export: ([Entry], String) -> Void
    let receive: ([NSItemProvider]) -> Bool
    let manageTags: () -> Void
    @State private var externalHover = false
    @AppStorage("docshelf.sort") private var order: Order = .recent
    @State private var filter: TagFilter?
    @Binding var selecting: Bool
    @State private var selected: Set<UUID> = []
    @State private var pendingRemoval: [Entry] = []

    var folderID: UUID? {
        if case .folder(let id) = place { return id }
        return nil
    }
    var entries: [Entry] {
        let visible = lib.active.filter { lib.visible($0) }
        switch place {
        case .none where favoritesOnly: return visible.filter { $0.favorite == true }
        case .none: return visible.filter { !$0.folder || $0.parent == nil }
        case .folderList: return visible.filter { $0.folder && $0.parent == nil }
        case .folder(let id), .contents(let id): return visible.filter { $0.parent == id }
        case .collection(let id): return visible.filter { $0.collections.contains(id) }
        case .collectionList, .storage, .largestFiles, .leastRecentlyUsed: return []
        case .trash: return lib.state.entries.filter { $0.deleted != nil }
        case .duplicates: return duplicateGroups.flatMap { $0 }
        case .search: return []
        }
    }
    private var storedFiles: [Entry] {
        lib.active.filter { !$0.folder && !$0.isReference && lib.visible($0) }
    }
    var duplicateGroups: [[Entry]] {
        let indexed = storedFiles.filter { $0.digest != nil }
        return Dictionary(grouping: indexed, by: \.digest).values.filter { $0.count > 1 }
            .map { $0.sorted { $0.date < $1.date } }
            .sorted { ($0.first?.name ?? "") < ($1.first?.name ?? "") }
    }
    var results: [Entry] {
        let selected = effectiveFilter
        return entries.filter { item in
            item.folder || (selected?.matches(item) ?? true)
        }.sorted { a, b in
            switch order {
            case .date: if a.date != b.date { return a.date > b.date }
            case .recent:
                let first = max(a.used, a.date), second = max(b.used, b.date)
                if first != second { return first > second }
            case .name: break
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    var folders: [Entry] { results.filter(\.folder) }
    var selectedEntries: [Entry] {
        entries.filter { item in
            guard selected.contains(item.id) else { return false }
            var parent = item.parent
            while let id = parent {
                if selected.contains(id) { return false }
                parent = lib.entry(id)?.parent
            }
            return true
        }
    }
    var files: [Entry] { results.filter { !$0.folder } }
    var filters: [TagFilter] {
        let available = Set(entries.filter { !$0.folder }.map { TagFilter.automatic($0.automaticTag) })
        return lib.orderedFilters.filter { lib.isFilterEnabled($0) && available.contains($0) }
    }
    var effectiveFilter: TagFilter? { filter.flatMap { filters.contains($0) ? $0 : nil } }

    var isNormal: Bool {
        switch place {
        case .trash, .duplicates, .collectionList, .storage, .largestFiles, .leastRecentlyUsed: false
        default: true
        }
    }

    var body: some View {
        content
        .sheet(item: $editingNote) { item in
            NavigationStack {
                Form {
                    TextField("Add a note for this file…", text: $noteText, axis: .vertical).lineLimit(4...12)
                }
                .navigationTitle("Add Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingNote = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            lib.edit(item) { $0.fileNote = noteText.isEmpty ? nil : noteText }
                            editingNote = nil
                        }
                    }
                }
            }.presentationDetents([.medium, .large])
        }
        .onChange(of: filters) { _, available in
            if let filter, !available.contains(filter) { self.filter = nil }
        }
        .toolbar {
            if selecting && isNormal {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        selecting = false
                        selected.removeAll()
                    }.fontWeight(.semibold)
                }
            } else if isNormal {
                ToolbarItem(placement: .secondaryAction) {
                    Picker("Sort by", selection: $order) {
                        ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Select", systemImage: "checkmark.circle") {
                        selecting = true
                        selected.removeAll()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Text("\(selected.count) selected").font(.subheadline)
                    Spacer()
                    Menu {
                        Button("Share as Collection", systemImage: Entry.collectionSymbol) {
                            export(selectedEntries, "Folder")
                        }
                        Button("Share as ZIP", systemImage: "archivebox") {
                            export(selectedEntries, "Zip")
                        }
                    } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                }
                .padding(16)
                .background(.regularMaterial)
            }
        }
        .confirmationDialog("Move copies to Recently Deleted?", isPresented: Binding(get: { !pendingRemoval.isEmpty }, set: { if !$0 { pendingRemoval = [] } }), titleVisibility: .visible) {
            Button("Move Copies", role: .destructive) {
                for item in pendingRemoval { lib.run { try lib.discard(item) } }
                pendingRemoval = []
            }
        } message: {
            Text("The earliest copy and copies used by virtual views, Smart Collections, or tags are retained.")
        }
    }

    var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if favoritesOnly && entries.isEmpty {
                    ContentUnavailableView("No Favorites Yet", systemImage: "star",
                        description: Text("Touch and hold a file or folder and choose Favorite."))
                }
                else if place == .collectionList { collections }
                else if place == .folderList { allFolders }
                else if place == .trash { trashContent }
                else if place == .duplicates { duplicatesContent }
                else if place == .storage { storageOverview }
                else if place == .largestFiles { rankedStorageFiles(bySize: true) }
                else if place == .leastRecentlyUsed { rankedStorageFiles(bySize: false) }
                else { normalContent }
            }
            .padding(20)
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [accent.opacity(0.12), accent.opacity(0.035), Color(uiColor: .systemBackground)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .onDrop(of: isNormal ? [.fileURL, .data, .docshelfEntry] : [], isTargeted: $externalHover) { providers in
            let internalItems = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.docshelfEntry.identifier) }
            guard !internalItems.isEmpty else { return receive(providers) }
            for provider in internalItems {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.docshelfEntry.identifier) { data, _ in
                    guard let data, let id = try? JSONDecoder().decode(UUID.self, from: data) else { return }
                    Task { @MainActor in
                        if case .collection(let collectionID) = place {
                            guard let item = lib.entry(id), lib.visible(item), !item.folder,
                                  let stored = lib.storedFile(for: item) else { return }
                            lib.edit(stored) { $0.collections.insert(collectionID) }
                        } else {
                            _ = drop([DraggedFile(id: id)], into: folderID)
                        }
                    }
                }
            }
            return true
        }
        .overlay {
            if externalHover {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(accent.opacity(0.5), lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    var collections: some View {
        Group {
            if lib.state.collections.isEmpty {
                ContentUnavailableView("No Smart Collections Yet", systemImage: Entry.smartCollectionSymbol,
                                       description: Text("Tap New Smart Collection to get started."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(lib.state.collections) { collection in
                        let members = lib.active.filter { lib.visible($0) && $0.collections.contains(collection.id) }
                        Button { descend(.collection(collection.id)) } label: {
                            PreviewCard(title: collection.name, children: members, virtual: true)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder var normalContent: some View {
        if case .collection = place {
            if files.isEmpty { ContentUnavailableView("No Files", systemImage: Entry.smartCollectionSymbol, description: Text("Import a file here or use Organize on an existing file in Files.")) }
        } else {
            if !folders.isEmpty { folderSection }
        }
        let hasFiles = entries.contains { !$0.folder }
        if place == nil || hasFiles {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Files").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Filters", systemImage: "slider.horizontal.3", action: manageTags)
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        .background(accent.opacity(0.1), in: Circle())
                }
                if place == nil || !filters.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            chip("All", value: nil)
                            ForEach(filters) { chip($0.name, value: $0) }
                        }
                    }.scrollIndicators(.hidden)
                }
                if !hasFiles {
                    ContentUnavailableView("No Files Yet", systemImage: "tray",
                                           description: Text("Import files from your iPhone or share an attachment to DocShelf."))
                } else if files.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Files", systemImage: "magnifyingglass")
                    } actions: {
                        Button("Show All Files") { filter = nil }
                    }
                } else {
                    rows(files) { item in
                        Button { choose(item) } label: {
                            FileRow(item: item, detail: browseDetails(item), selected: selecting ? selected.contains(item.id) : nil)
                        }.buttonStyle(.plain)
                            .draggable(DraggedFile(id: item.id, fileURL: item.externalBookmark == nil ? lib.url(item) : nil))
                            .contextMenu { commands(item) }
                    }
                }
            }
        } else if folders.isEmpty, folderID != nil {
            ContentUnavailableView("No Files Yet", systemImage: "tray")
        }
    }

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Folders").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if place == nil && !favoritesOnly {
                    Button("See All") { descend(.folderList) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityLabel("See All Folders")
                }
            }
            if place == nil {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(folders) { folder in
                            folderCard(folder)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    let peek: CGFloat = folders.count > 2 ? 24 : 0
                                    return min(240, max(0, (width - 12 - peek) / 2))
                                }
                        }
                    }
                }
            } else {
                folderGrid
            }
        }
    }

    @ViewBuilder private var allFolders: some View {
        if folders.isEmpty {
            ContentUnavailableView("No Folders Yet", systemImage: Entry.collectionSymbol)
        } else {
            folderGrid
        }
    }

    private var folderGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            ForEach(folders) { folder in folderCard(folder) }
        }
    }

    private func folderCard(_ folder: Entry) -> some View {
        FolderDropCard(folder: folder, compact: place == nil, selecting: selecting, isSelected: selected.contains(folder.id),
                       open: { choose(folder) }, springOpen: { descend(.folder(folder.id)) },
                       drop: { drop($0, into: folder.id) })
            .contextMenu { commands(folder) }
    }

    var storageOverview: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("On This Device").font(.subheadline).foregroundStyle(.secondary).textCase(.uppercase)
            let totalBytes = storedFiles.reduce(Int64.zero) { $0 + Int64($1.size) }
            VStack(alignment: .leading, spacing: 4) {
                Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                    .font(.title2.weight(.semibold))
                Text(storedFiles.count == 1 ? "1 file stored in DocShelf" : "\(storedFiles.count) files stored in DocShelf")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            let sizes = Dictionary(grouping: storedFiles, by: \.automaticTag)
                .mapValues { files in files.reduce(Int64.zero) { $0 + Int64($1.size) } }
            if !sizes.isEmpty {
                VStack(spacing: 12) {
                    ForEach(sizes.keys.sorted { sizes[$0, default: 0] > sizes[$1, default: 0] }, id: \.self) { type in
                        let bytes = sizes[type, default: 0]
                        LabeledContent(type, value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        ProgressView(value: Double(bytes), total: Double(max(1, totalBytes)))
                    }
                }.padding().background(.background, in: RoundedRectangle(cornerRadius: 18))
            }
            Text("Review files").font(.headline)
            VStack(spacing: 0) {
                route("Largest Files", symbol: "arrow.down", place: .largestFiles)
                Divider().padding(.leading, 44)
                route("Least Recently Used", symbol: "clock.arrow.circlepath", place: .leastRecentlyUsed)
                Divider().padding(.leading, 44)
                route("Duplicates", symbol: "doc.on.doc", place: .duplicates)
                Divider().padding(.leading, 44)
                route("Recently Deleted", symbol: "trash", place: .trash)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private static let unusedDays = 90

    @ViewBuilder func rankedStorageFiles(bySize: Bool) -> some View {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.unusedDays, to: .now) ?? .distantPast
        let files = storedFiles.filter { bySize || $0.used <= cutoff }.sorted { lhs, rhs in
            if bySize, lhs.size != rhs.size { return lhs.size > rhs.size }
            if !bySize, lhs.used != rhs.used { return lhs.used < rhs.used }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        if !bySize {
            Text("Files that haven’t been opened in DocShelf for \(Self.unusedDays) days or more. For files you’ve never opened, DocShelf counts from when they were added.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if files.isEmpty {
            ContentUnavailableView(bySize ? "No Stored Files" : "No Inactive Files",
                                   systemImage: bySize ? "internaldrive" : "clock")
        } else {
            rows(files) { item in
                let location = lib.entry(item.parent)?.name ?? "Files"
                let lastUsed = item.used.formatted(date: .abbreviated, time: .omitted)
                let detail = bySize ? details(item) + " · " + location
                    : lastUsed + " · " + details(item) + " · " + location
                Button { open(item) } label: { FileRow(item: item, detail: detail) }
                    .buttonStyle(.plain)
                    .contextMenu { commands(item) }
            }
        }
    }

    var trashContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DocShelf keeps files deleted here for \(TrashRetention.days) days. To recover a file deleted in Apple Files, open Files → Browse → Recently Deleted.")
                .font(.subheadline).foregroundStyle(.secondary)
            if results.isEmpty {
                ContentUnavailableView("Recently Deleted Is Empty", systemImage: "trash")
            } else {
                TimelineView(.everyMinute) { context in
                    rows(results) { item in
                        HStack {
                            if let deleted = item.deleted {
                                FileRow(item: item, detail: TrashRetention.label(deleted: deleted, now: context.date))
                            }
                            Button("Restore") { lib.run { try lib.restore(item) } }
                                .buttonStyle(.bordered).padding(.trailing, 12)
                        }
                    }
                }
            }
            let missing = lib.active.filter { item in
                item.missingSince != nil && lib.entry(item.parent)?.missingSince == nil
            }
            if !missing.isEmpty {
                Text("Missing From Library").font(.headline)
                Text("These items were moved out of DocShelf or deleted in Files. Return them to your DocShelf folder to make them available again.")
                    .font(.subheadline).foregroundStyle(.secondary)
                rows(missing) { item in
                    FileRow(item: item, detail: "Missing from the storage folder")
                }
            }
        }
    }
    var duplicatesContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if duplicateGroups.isEmpty {
                ContentUnavailableView("No Duplicates", systemImage: "doc.on.doc",
                                       description: Text("Files with identical contents appear here."))
            } else {
                ForEach(duplicateGroups, id: \.self) { group in
                    rows(group) { item in
                        Button { open(item) } label: { FileRow(item: item, detail: lib.entry(item.parent)?.name ?? "Library") }
                            .buttonStyle(.plain).contextMenu { commands(item) }
                    }
                }
                let referenced = Set(lib.state.entries.compactMap(\.originalID))
                let redundant = duplicateGroups.flatMap { group in
                    group.dropFirst().filter { $0.collections.isEmpty && $0.tags.isEmpty && !referenced.contains($0.id) }
                }
                Button("Review Duplicate Removal", systemImage: "trash") { pendingRemoval = redundant }
                    .buttonStyle(.bordered).disabled(redundant.isEmpty)
            }
        }
    }
    func chip(_ title: String, value: TagFilter?) -> some View {
        let isSelected = effectiveFilter == value
        return Button(title) { filter = value }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 15).frame(height: 40)
            .background(isSelected ? accent : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.07)) }
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
    func rows<Row: View>(_ items: [Entry], @ViewBuilder row: @escaping (Entry) -> Row) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Divider().padding(.leading, 64) }
            }
        }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
    func route(_ title: String, symbol: String, place: Place) -> some View {
        Button { descend(place) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(width: 30, height: 30)
                    .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(12).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func browseDetails(_ item: Entry) -> String {
        let detail = details(item)
        guard place == nil, let folder = lib.entry(item.parent) else { return detail }
        return detail + " · " + folder.name
    }

    func details(_ item: Entry) -> String {
        if let location = item.externalLocation { return "Linked from " + location }
        if item.isReference { return "Virtual view · " + item.automaticTag }
        let size = ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
        return [item.locked ? "Locked" : item.automaticTag, size].joined(separator: " · ")
    }
    func choose(_ item: Entry) {
        if selecting {
            guard item.externalBookmark == nil else { return }
            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
        } else { open(item) }
    }
    func drop(_ files: [DraggedFile], into folder: UUID?) -> Bool {
        var didMove = false
        for file in files {
            guard let item = lib.entry(file.id), lib.visible(item), item.parent != folder else { continue }
            lib.run { try lib.move(item, to: folder); didMove = true }
        }
        return didMove
    }
    @ViewBuilder func commands(_ item: Entry) -> some View {
        Button(item.favorite == true ? "Remove from Favorites" : "Favorite", systemImage: item.favorite == true ? "star.slash" : "star") {
            lib.edit(item) { $0.favorite = $0.favorite != true }
        }
        if !item.folder && !item.locked {
            Button(item.fileNote == nil ? "Add Note" : "Edit Note", systemImage: "note.text") {
                noteText = item.fileNote ?? ""
                editingNote = item
            }
        }
        if item.isReference {
            Button("Move Virtual View", systemImage: Entry.collectionSymbol) { perform(item, .move) }
            if let container = lib.entry(item.parent) {
                Button("Move Up One Level", systemImage: "arrow.up.to.line") {
                    lib.run { try lib.move(item, to: container.parent) }
                }
            }
            if item.externalBookmark == nil {
                Button("Share File", systemImage: "square.and.arrow.up") { export([item], "Share") }
            } else if let location = item.externalLocation {
                Button("Original Location", systemImage: "location") { lib.error = "Original location in Files: " + location }
            }
            Button("Remove Virtual View", systemImage: "trash", role: .destructive) {
                lib.run { try lib.discard(item) }
            }
        } else {
            storedFileCommands(item)
        }
    }

    @ViewBuilder private func storedFileCommands(_ item: Entry) -> some View {
        if !item.folder {
            Button("Duplicate", systemImage: "plus.square.on.square") {
                lib.run { try lib.duplicate(item) }
            }
        }
        Button("Rename", systemImage: "pencil") { perform(item, .rename) }
        if case .collection(let id) = place {
            Button("Remove from Smart Collection", systemImage: "minus.circle") {
                lib.edit(item) { $0.collections.remove(id) }
            }
            Button("Move Stored File", systemImage: Entry.collectionSymbol) { perform(item, .move) }
        } else {
            Button("Move", systemImage: Entry.collectionSymbol) { perform(item, .move) }
        }
        if let container = lib.entry(item.parent) {
            Button("Move Up One Level", systemImage: "arrow.up.to.line") {
                lib.run { try lib.move(item, to: container.parent) }
            }
        }
        if !item.folder {
            Button("Organize", systemImage: "tag") { perform(item, .organize) }
            if !item.locked {
                Button("Password Protect", systemImage: "lock") { perform(item, .protect) }
                Button("Compress File", systemImage: "arrow.down.right.and.arrow.up.left") { export([item], "Compress") }
            }
            Button("Share", systemImage: "square.and.arrow.up") { export([item], "Share") }
        }
        Button("Create ZIP", systemImage: "archivebox") { export([item], "Zip") }
        if case .collection = place {
            Button("Delete from Files", systemImage: "trash", role: .destructive) {
                lib.run { try lib.discard(item) }
            }
        } else {
            Button("Delete", systemImage: "trash", role: .destructive) { lib.run { try lib.discard(item) } }
        }
    }
}

struct RecentFiles: View {
    @Environment(Library.self) private var lib
    let open: (Entry) -> Void

    private var items: [Entry] {
        lib.active.filter { !$0.folder && lib.visible($0) }.sorted {
            let first = max($0.used, $0.date)
            let second = max($1.used, $1.date)
            if first != second { return first > second }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        let recent = items
        List(recent) { item in
            Button { open(item) } label: {
                FileRow(item: item, detail: subtitle(item))
            }
            .buttonStyle(.plain)
        }
        .listStyle(.insetGrouped)
        .overlay {
            if recent.isEmpty {
                ContentUnavailableView("No Recent Files", systemImage: "clock",
                                       description: Text("Files you open or add will appear here."))
            }
        }
    }

    private func subtitle(_ item: Entry) -> String {
        let location = lib.entry(item.parent)?.name ?? "Files"
        let date = max(item.used, item.date).formatted(date: .abbreviated, time: .omitted)
        return location + " · " + date
    }
}

struct DocShelfSearch: View {
    @Environment(Library.self) private var lib
    @Environment(\.scenePhase) private var scenePhase
    let scope: SearchScope
    let open: (Entry) -> Void
    @State private var query = ""
    @State private var searchPresented = false
    @State private var indexedText: [Document: String] = [:]

    private struct Document: Hashable, Sendable {
        let url: URL
        let type: UTType
        let digest: String?
    }

    private func document(for item: Entry) -> Document? {
        guard let file = lib.storedFile(for: item), !file.folder, !file.locked, lib.visible(file) else { return nil }
        let url = lib.url(file)
        let type = file.type
        guard WordDocumentText.supports(extension: url.pathExtension)
            || type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .image) else { return nil }
        return Document(url: url, type: type, digest: file.digest)
    }

    @MainActor private func index(_ documents: Set<Document>) async {
        guard !Task.isCancelled else { return }
        indexedText = indexedText.filter { documents.contains($0.key) }
        for document in documents where indexedText[document] == nil {
            let reader = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return "" }
                return Library.extract(document.url, type: document.type)
            }
            let text = await withTaskCancellationHandler {
                await reader.value
            } onCancel: {
                reader.cancel()
            }
            guard !Task.isCancelled else { return }
            indexedText[document] = text
        }
    }

    private var entries: [Entry] {
        let visible = lib.active.filter { lib.visible($0) }
        switch scope {
        case .library: return visible
        case .smartCollection(let id): return visible.filter { $0.collections.contains(id) }
        case .collection(let id):
            let children = Dictionary(grouping: visible, by: \.parent)
            func descendants(_ parent: UUID) -> [Entry] {
                (children[parent] ?? []).flatMap { item in
                    item.folder ? [item] + descendants(item.id) : [item]
                }
            }
            return descendants(id)
        }
    }

    private var placeholder: String {
        switch scope {
        case .library: "Search all files"
        case .collection: "Search this folder"
        case .smartCollection: "Search this collection"
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = entries
        let documents = term.isEmpty || scenePhase != .active ? [] : Set(entries.compactMap { document(for: $0) })
        let indexing = documents.contains { indexedText[$0] == nil }
        let results = term.isEmpty ? [] : entries.compactMap { item -> (item: Entry, rank: Int)? in
            if item.name.localizedStandardContains(term) { return (item, 0) }
            let names = lib.state.collections.filter { item.collections.contains($0.id) }.map(\.name)
            let text = document(for: item).flatMap { documents.contains($0) ? indexedText[$0] : nil }
            let fields = [item.category, item.automaticTag, text ?? "", item.locked ? "" : (item.fileNote ?? "")] + names
            return fields.contains { $0.localizedStandardContains(term) } ? (item, 1) : nil
        }.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending
        }.map(\.item)

        List {
            if !results.isEmpty {
                Section {
                    ForEach(results) { item in
                        Button { open(item) } label: {
                            FileRow(item: item, detail: lib.entry(item.parent)?.name ?? "Files")
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                    }
                } header: {
                    Text(results.count == 1 ? "1 result" : "\(results.count) results")
                }
            }
            if indexing && !results.isEmpty {
                ProgressView("Searching document text…")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(LinearGradient(colors: [accent.opacity(0.12), accent.opacity(0.035), Color(uiColor: .systemBackground)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if term.isEmpty {
                ContentUnavailableView("Find a File", systemImage: "magnifyingglass",
                                       description: Text("Search by name, file type, or words inside a document."))
            } else if results.isEmpty {
                if indexing {
                    ProgressView("Searching document text…")
                } else {
                    ContentUnavailableView.search(text: term)
                }
            }
        }
        .searchable(text: $query, isPresented: $searchPresented,
                    placement: .navigationBarDrawer(displayMode: .always), prompt: placeholder)
        .task { searchPresented = true }
        .task(id: documents) { await index(documents) }
        .onDisappear { indexedText.removeAll() }
    }
}

struct CollectionContents: View {
    @Environment(Library.self) private var lib
    let collectionID: UUID
    let open: (Entry) -> Void
    @State private var collapsed: Set<UUID> = []

    private struct Row: Identifiable {
        let item: Entry
        let branches: [Bool]
        let isLast: Bool
        let canExpand: Bool
        let expanded: Bool
        var id: UUID { item.id }
    }

    private var rows: [Row] {
        guard let root = lib.entry(collectionID), lib.visible(root) else { return [] }
        let children = Dictionary(grouping: lib.active.filter { lib.visible($0) }, by: \.parent)
        func build(_ item: Entry, branches: [Bool], isLast: Bool) -> [Row] {
            let items = (children[item.id] ?? []).sorted {
                if $0.folder != $1.folder { return $0.folder }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            let canExpand = !items.isEmpty
            let expanded = canExpand && !collapsed.contains(item.id)
            let row = Row(item: item, branches: branches, isLast: isLast, canExpand: canExpand, expanded: expanded)
            guard expanded else { return [row] }
            return [row] + items.enumerated().flatMap { index, child in
                build(child, branches: branches + [!isLast], isLast: index == items.count - 1)
            }
        }

        return build(root, branches: [], isLast: true)
    }

    var body: some View {
        let visibleRows = rows
        List(visibleRows) { row in
            Group {
                if row.item.folder && !row.canExpand {
                    contentsLabel(row)
                } else {
                    Button {
                        if row.item.folder {
                            if row.expanded { collapsed.insert(row.id) }
                            else { collapsed.remove(row.id) }
                        } else { open(row.item) }
                    } label: {
                        contentsLabel(row)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(row.item.folder ? (row.expanded ? "Expanded" : "Collapsed") : "")
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 44)
        .overlay {
            if visibleRows.isEmpty {
                ContentUnavailableView("Collection Unavailable", systemImage: Entry.collectionSymbol)
            }
        }
    }

    private func contentsLabel(_ row: Row) -> some View {
        let item = row.item
        let branches = Array(row.branches.suffix(7))
        let indent = CGFloat(branches.count) * 18
        return HStack(spacing: 8) {
            Image(systemName: row.expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .opacity(row.canExpand ? 1 : 0)
                .frame(width: 18)
                .accessibilityHidden(true)
            treeIcon(item)
            Text(item.name)
                .font(row.branches.isEmpty ? .body.weight(.semibold) : .body)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.leading, indent)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .overlay(alignment: .leading) {
            Canvas { context, size in
                var connectors = Path()
                let mid = size.height / 2
                for (index, continues) in branches.dropFirst().enumerated() where continues {
                    let x = CGFloat(index) * 18 + 9
                    connectors.move(to: CGPoint(x: x, y: 0))
                    connectors.addLine(to: CGPoint(x: x, y: size.height))
                }
                if !branches.isEmpty {
                    let x = indent - 9
                    connectors.move(to: CGPoint(x: x, y: 0))
                    connectors.addLine(to: CGPoint(x: x, y: row.isLast ? mid : size.height))
                    connectors.move(to: CGPoint(x: x, y: mid))
                    connectors.addLine(to: CGPoint(x: row.canExpand ? indent : indent + 14, y: mid))
                }
                if row.expanded {
                    let x = indent + 9
                    connectors.move(to: CGPoint(x: x, y: mid + 9))
                    connectors.addLine(to: CGPoint(x: x, y: size.height))
                }
                context.stroke(connectors, with: .color(Color.secondary.opacity(0.75)), lineWidth: 1)
            }
            .frame(width: indent + 18)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.isReference ? "Virtual view" : "")
    }

    private func treeIcon(_ item: Entry) -> some View {
        let symbol: String
        let color: Color
        switch (item.folder, item.isReference, item.locked, item.automaticTag, item.ext.lowercased()) {
        case (true, _, _, _, _): (symbol, color) = ("folder.fill", accent)
        case (_, true, _, _, _): (symbol, color) = ("link", accent)
        case (_, _, true, _, _): (symbol, color) = ("lock.doc.fill", .secondary)
        case (_, _, _, "PDF", _): (symbol, color) = ("doc.richtext.fill", .red)
        case (_, _, _, "Word", _): (symbol, color) = ("doc.text.fill", accent)
        case (_, _, _, "Excel", _), (_, _, _, "Numbers", _), (_, _, _, "CSV", _):
            (symbol, color) = ("tablecells.fill", .green)
        case (_, _, _, _, "swift"), (_, _, _, _, "cpp"), (_, _, _, _, "java"), (_, _, _, _, "py"):
            (symbol, color) = ("curlybraces", .teal)
        default: (symbol, color) = (item.symbol, .secondary)
        }
        return Image(systemName: symbol)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 26)
            .accessibilityHidden(true)
    }
}

struct FolderDropCard: View {
    @Environment(Library.self) private var lib
    let folder: Entry
    var compact = false
    let selecting: Bool
    let isSelected: Bool
    let open: () -> Void
    let springOpen: () -> Void
    let drop: ([DraggedFile]) -> Bool
    @State private var targeted = false

    var body: some View {
        Button(action: open) {
            PreviewCard(title: folder.name, children: lib.active.filter { $0.parent == folder.id && lib.visible($0) },
                        virtual: false, compact: compact)
                .overlay(alignment: .topTrailing) {
                    if selecting { Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").padding(10).foregroundStyle(accent) }
                }
                .overlay {
                    if targeted || isSelected {
                        RoundedRectangle(cornerRadius: 18).strokeBorder(accent, lineWidth: 2)
                    }
                }
        }.buttonStyle(.plain)
            .draggable(DraggedFile(id: folder.id, fileURL: lib.url(folder)))
            .dropDestination(for: DraggedFile.self) { files, _ in drop(files) } isTargeted: { targeted = $0 }
            .task(id: targeted) {
                guard targeted, !selecting else { return }
                do { try await Task.sleep(for: .milliseconds(850)); springOpen() } catch {}
            }
    }
}

struct PreviewCard: View {
    let title: String
    let children: [Entry]
    let virtual: Bool
    var compact = false

    private var previewItems: [Entry] {
        let files = children.filter { !$0.folder }
        return Array((files + children.filter(\.folder)).prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Group {
                if virtual {
                    Image(systemName: Entry.smartCollectionSymbol)
                        .font(.system(size: 29, weight: .medium))
                        .foregroundStyle(accent)
                } else {
                    CollectionPocket(items: previewItems)
                        .scaleEffect(compact ? 1.35 : 1.15)
                        .frame(height: compact ? 98 : 84)
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 60 : 80)

            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                Text(children.count == 1 ? "1 item" : "\(children.count) items")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(virtual ? "Smart collection" : "Folder")
    }
}

private struct CollectionPocket: View {
    let items: [Entry]

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 0.26, green: 0.58, blue: 0.91))
                .frame(width: 39, height: 24)
                .offset(x: 2, y: 2)
            RoundedRectangle(cornerRadius: 12)
                .fill(
                    LinearGradient(colors: [Color(red: 0.34, green: 0.68, blue: 0.96),
                                            Color(red: 0.16, green: 0.47, blue: 0.83)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .frame(width: 95, height: 55)
                .offset(y: 12)

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Thumbnail(item: item, dimension: 34)
                    .padding(3)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .rotationEffect(.degrees(index == 0 ? -8 : 9))
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                    .offset(x: index == 0 ? 23 : 45, y: index == 0 ? 8 : 13)
            }

            RoundedRectangle(cornerRadius: 11)
                .fill(
                    LinearGradient(colors: [Color(red: 0.36, green: 0.72, blue: 0.98).opacity(0.9),
                                            Color(red: 0.16, green: 0.50, blue: 0.88)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(.white.opacity(0.50))
                        .frame(width: 24, height: 2)
                        .padding(.top, 7)
                }
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.28)) }
                .frame(width: 95, height: 31)
                .offset(y: 37)
        }
        .frame(width: 95, height: 68)
        .shadow(color: accent.opacity(0.18), radius: 4, y: 2)
    }
}

struct FileRow: View {
    let item: Entry
    let detail: String
    var selected: Bool?
    private var iconColor: Color {
        if item.locked { return .orange }
        switch item.automaticTag {
        case "PDF": return .red
        case "ZIP", "Archives": return .purple
        case "CSV", "Excel", "Numbers": return .green
        default: return accent
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.locked ? "lock.fill" : item.isReference ? "link" : item.folder ? "folder.fill" : "doc.fill")
                .foregroundStyle(iconColor)
                .frame(width: 42, height: 42)
                .background(iconColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.body.weight(.medium)).lineLimit(2)
                if let note = item.fileNote, !item.locked {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.favorite == true { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
            }
        }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: 60)
            .background(selected == true ? accent.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected == true ? [.isSelected] : [])
    }
}

struct Thumbnail: View {
    @Environment(Library.self) private var lib
    let item: Entry
    let dimension: CGFloat
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.085))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: item.isReference ? "link" : item.symbol)
                    .font(.system(size: dimension * 0.43, weight: .medium))
                    .foregroundStyle(accent)
            }
        }
        .frame(width: dimension, height: dimension)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: lib.url(item)) {
            image = nil
            guard !item.folder, !item.isReference, !item.locked, item.deleted == nil else { return }
            let size = CGSize(width: dimension, height: dimension)
            let request = QLThumbnailGenerator.Request(fileAt: lib.url(item), size: size, scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
        }
    }
}
