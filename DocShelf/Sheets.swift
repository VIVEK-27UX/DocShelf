import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct OpenInPlacePicker: UIViewControllerRepresentable {
    var allowsMultipleSelection = true
    var contentTypes: [UTType] = [.item]
    let finished: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: ([URL]) -> Void
        init(finished: @escaping ([URL]) -> Void) { self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finished(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finished([]) }
    }
}

struct FolderPicker: View {
    @Environment(Library.self) private var lib
    @Binding var selection: UUID?
    var excluding: UUID? = nil

    func allowed(_ item: Entry) -> Bool {
        var current: Entry? = item
        while let entry = current {
            if entry.id == excluding { return false }
            current = lib.entry(entry.parent)
        }
        return true
    }
    func location(_ item: Entry) -> String {
        let parent = lib.entry(item.parent)
        return (parent.map(location).map { $0 + " / " } ?? "") + item.name
    }
    var body: some View {
        Picker("Collection", selection: $selection) {
            Text("Library").tag(nil as UUID?)
            ForEach(lib.active.filter { $0.folder && lib.visible($0) && allowed($0) }.sorted {
                location($0).localizedStandardCompare(location($1)) == .orderedAscending
            }) { item in
                Text(location(item)).tag(Optional(item.id))
            }
        }.pickerStyle(.navigationLink)
    }
}

private struct ImportFolderPage: View {
    @Environment(Library.self) private var lib
    let folder: UUID?
    let location: String
    let createCollection: () -> Void
    @State private var query = ""

    private var entries: [Entry] {
        lib.active.filter { $0.parent == folder && lib.visible($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let matching = entries.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        let folders = matching.filter(\.folder)
        let files = matching.filter { !$0.folder }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        locationLabel
                        Spacer(minLength: 0)
                        newCollectionButton
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        locationLabel
                        newCollectionButton
                    }
                }
                .padding(14)
                .background(accent.opacity(0.075), in: RoundedRectangle(cornerRadius: 16))
                if matching.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("Empty Collection", systemImage: Entry.collectionSymbol,
                                               description: Text("You can save the file here."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                if !folders.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                        ForEach(folders) { item in
                            NavigationLink(value: item.id) {
                                PreviewCard(title: item.name, children: lib.active.filter { $0.parent == item.id && lib.visible($0) },
                                            virtual: false)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Browse this collection")
                        }
                    }
                }
                if !files.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Files in This Collection")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(12)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(files) { item in
                            Divider().padding(.leading, 12)
                            FileRow(item: item, detail: item.automaticTag)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(20)
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search this collection")
    }

    var locationLabel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Save to").font(.caption.weight(.semibold)).foregroundStyle(accent)
            Text(location).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    var newCollectionButton: some View {
        Button("New Folder", systemImage: "plus.circle", action: createCollection)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.large)
    }

}

struct BatchImportSheet: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    let batch: ImportBatch
    let first: Draft
    @State private var choosingOriginals = false
    @State private var saving = false
    @State private var result: String?
    @State private var finishedMove = false

    var body: some View {
        if batch.kind == .sharedMove {
            verifyOriginals
        } else {
            ImportPanel(names: batch.drafts.map(\.name),
                        destinations: lib.active.filter { $0.folder && lib.visible($0) }.map {
                            Destination(id: $0.id, name: $0.name, parent: $0.parent)
                        },
                        smartCollections: lib.state.collections.map {
                            Destination(id: $0.id, name: $0.name, parent: nil)
                        },
                        fromShareSheet: false, initialParent: first.parent, initialCollection: first.collection,
                        createFolder: { title, parent in
                            let folder = try lib.createFolder(title, parent: parent)
                            return Destination(id: folder.id, name: folder.name, parent: folder.parent)
                        },
                        save: { choice in
                            await moveFiles(batch.drafts.map(\.moveSource), choice: choice)
                        },
                        close: { dismiss() })
        }
    }

    private var verifyOriginals: some View {
        NavigationStack {
            Form {
                if let result { Text(result) }
                if !finishedMove {
                    Section("Selected Files") {
                        ForEach(batch.drafts) { draft in Label(draft.name, systemImage: "doc") }
                    }
                    Section {
                        Button("Select Originals in Files", systemImage: "folder") { choosingOriginals = true }
                            .disabled(saving)
                        if saving { ProgressView("Verifying and moving files…") }
                    } footer: {
                        Text("Select the original files together. DocShelf will move them to the folder you already chose.")
                    }
                }
            }
            .navigationTitle("Move from Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finishedMove ? "Done" : "Cancel") { dismiss() }.disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .sheet(isPresented: $choosingOriginals) {
            OpenInPlacePicker { urls in
                choosingOriginals = false
                guard !urls.isEmpty else { return }
                saving = true
                Task { await verifyAndMove(urls) }
            }
        }
    }

    private func verifyAndMove(_ urls: [URL]) async {
        defer { saving = false }
        guard Set(urls.map(\.standardizedFileURL)).count == batch.drafts.count,
              urls.count == batch.drafts.count else {
            result = "Select all \(batch.drafts.count) original files together."
            return
        }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { for url in scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let originals = try await Task.detached {
                try urls.map { (url: $0, digest: try Library.digest($0)) }
            }.value
            var candidates = originals
            var sources = Array<URL?>(repeating: nil, count: batch.drafts.count)
            // Match names first so two files with the same bytes can still be moved separately.
            for (index, draft) in batch.drafts.enumerated() {
                let name = draft.inboxFile?.lastPathComponent ?? draft.url.lastPathComponent
                if let match = candidates.firstIndex(where: { $0.digest == draft.digest && $0.url.lastPathComponent == name }) {
                    sources[index] = candidates.remove(at: match).url
                }
            }
            for (index, draft) in batch.drafts.enumerated() where sources[index] == nil {
                guard let match = candidates.firstIndex(where: { $0.digest == draft.digest }) else {
                    result = "The selected files don’t match the shared files. Select the originals to continue."
                    return
                }
                sources[index] = candidates.remove(at: match).url
            }
            let choice = ShareDestination(id: first.parent, smartID: first.collection, reminder: first.reminder)
            let outcome = await moveFiles(sources, choice: choice)
            if let message = outcome.message {
                result = message
                finishedMove = true
            } else {
                dismiss()
            }
        } catch {
            result = "DocShelf couldn’t read the selected originals. " + error.localizedDescription
        }
    }

    private func moveFiles(_ sources: [URL?], choice: ShareDestination) async -> ImportResult {
        if let parent = choice.id, lib.entry(parent).map({ $0.folder && lib.visible($0) }) != true {
            return ImportResult(count: 0, message: "The selected folder is no longer available.")
        }
        var imported = 0
        var linked = 0
        var reminderFailures = 0
        var failures: [String] = []
        for (draft, source) in zip(batch.drafts, sources) {
            guard let source else { failures.append(draft.name); continue }
            let name = choice.name ?? draft.name
            let stored = lib.importedEntry(at: source)
            let ext = stored?.ext ?? draft.url.pathExtension
            let title = (name as NSString).pathExtension.isEmpty && !ext.isEmpty ? name + "." + ext : name
            do {
                let item: Entry
                if let stored {
                    try lib.move(stored, to: choice.id, title: title)
                    if let collection = choice.smartID { lib.edit(stored) { $0.collections.insert(collection) } }
                    item = stored
                } else {
                    do {
                        item = try lib.moveImportedFile(source, title: title, parent: choice.id,
                                                        collection: choice.smartID, digest: draft.digest)
                    } catch {
                        item = try lib.addExternalReference(source, title: title, parent: choice.id,
                                                            collection: choice.smartID, digest: draft.digest)
                    }
                }
                imported += 1
                if item.externalBookmark != nil { linked += 1 }
                if let reminder = choice.reminder {
                    do { try await lib.remind(item, at: reminder) }
                    catch { reminderFailures += 1 }
                }
            } catch {
                failures.append(title)
            }
        }
        var notes: [String] = []
        if !failures.isEmpty {
            notes.append("Imported \(imported) of \(batch.drafts.count) files. Couldn’t import: " + failures.joined(separator: ", ") + ".")
        }
        if linked > 0 { notes.append("DocShelf linked \(linked) files because the provider kept the originals in Files.") }
        if reminderFailures > 0 { notes.append("DocShelf couldn’t set \(reminderFailures) reminders.") }
        return ImportResult(count: imported, message: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }
}

struct ImportSheet: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    let draft: Draft
    let initialParent: UUID?
    private enum DuplicateChoice { case move, copy, reference }
    @State private var pickingOriginal = false
    @State private var selectedOriginal: URL?
    @State private var holdsOriginalAccess = false
    @State private var checkingOriginal = false
    @State private var duplicateChoice: DuplicateChoice?
    @State private var path: [UUID] = []
    @State private var didSetLocation = false
    @State private var showingOptions = false
    @State private var creatingCollection = false
    @State private var newCollectionName = ""
    @State private var showSmartName = false
    @State private var newSmartName = ""
    @State var collection: UUID?
    @State private var name = ""
    @State private var reminder = false
    @State private var reminderDate = Date.now.addingTimeInterval(3600)
    @State private var message: String?
    @State private var saving = false

    init(draft: Draft, parent: UUID?, collection: UUID?) {
        self.draft = draft
        self.initialParent = parent
        self._collection = State(initialValue: collection)
        self._name = State(initialValue: draft.name)
        if let reminder = draft.reminder {
            self._reminder = State(initialValue: true)
            self._reminderDate = State(initialValue: reminder)
        }
    }
    var moveSource: URL? { selectedOriginal ?? draft.moveSource }
    var storedSource: Entry? { moveSource.flatMap { lib.importedEntry(at: $0) } }
    var duplicate: Entry? {
        guard storedSource == nil else { return nil }
        return lib.active.filter { lib.visible($0) && $0.digest == draft.digest }.min { $0.date < $1.date }
    }
    var body: some View {
        Group {
            if draft.needsOriginal && selectedOriginal == nil {
                NavigationStack { originalOptions }
            } else if let duplicate, duplicateChoice == nil {
                NavigationStack { duplicateOptions(duplicate) }
            } else {
                NavigationStack(path: $path) {
                    folderPage(nil)
                        .navigationDestination(for: UUID.self) { folderPage($0) }
                }
                .task {
                    guard !didSetLocation else { return }
                    path = ancestry(initialParent).map(\.id)
                    didSetLocation = true
                }
                .sheet(isPresented: $showingOptions) { importOptions }
                .alert("New Folder", isPresented: $creatingCollection) {
                    TextField("Name", text: $newCollectionName)
                    Button("Cancel", role: .cancel) {}
                    Button("Create") { createDestination() }
                        .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .sheet(isPresented: $pickingOriginal) {
            OpenInPlacePicker(allowsMultipleSelection: false) { urls in
                pickingOriginal = false
                if let source = urls.first { verifyOriginal(source) }
            }
        }
        .onDisappear {
            if holdsOriginalAccess { selectedOriginal?.stopAccessingSecurityScopedResource() }
        }
        .interactiveDismissDisabled(saving || checkingOriginal)
        .alert("Import", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    var originalOptions: some View {
        Form {
            Section {
                Label(draft.name, systemImage: "doc")
                LabeledContent("Save To", value: (["Files"] + ancestry(initialParent).map(\.name)).joined(separator: " › "))
            }
            Section {
                Button("Select Original in Files", systemImage: "folder") { pickingOriginal = true }
                    .disabled(checkingOriginal)
                if checkingOriginal { ProgressView("Checking the original…") }
            } footer: {
                Text("Sharing gave DocShelf a copy. Select the original so DocShelf can move it to your chosen collection.")
            }
        }
        .navigationTitle("Move Original")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { cancelButton } }
    }

    func verifyOriginal(_ source: URL) {
        checkingOriginal = true
        let access = source.startAccessingSecurityScopedResource()
        let expected = draft.digest
        Task {
            do {
                let observed = try await Task.detached { try Library.digest(source) }.value
                guard observed == expected else { throw CocoaError(.fileReadCorruptFile) }
                holdsOriginalAccess = access
                selectedOriginal = source
            } catch {
                if access { source.stopAccessingSecurityScopedResource() }
                message = "That file couldn’t be verified as the original. Select the same file you shared."
            }
            checkingOriginal = false
        }
    }

    func ancestry(_ id: UUID?) -> [Entry] {
        var entries: [Entry] = []
        var current = lib.entry(id)
        while let folder = current, folder.folder, lib.visible(folder) {
            entries.append(folder)
            current = lib.entry(folder.parent)
        }
        return entries.reversed()
    }

    func folderPage(_ id: UUID?) -> some View {
        let location = (["Files"] + ancestry(id).map(\.name)).joined(separator: " › ")
        return ImportFolderPage(folder: id, location: location) {
            newCollectionName = ""
            creatingCollection = true
        }
            .navigationTitle(lib.entry(id)?.name ?? "Files")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { pendingFile }
            .toolbar {
                if id == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        if duplicateChoice != nil && duplicate != nil { duplicateBackButton }
                        else { cancelButton }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if id != nil { cancelButton }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) { save(to: id) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityHint(saveTitle + " in " + location)
                        .disabled(saving || (duplicateChoice != .reference && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
    }

    var saveTitle: String {
        switch duplicateChoice {
        case .copy: "Save Copy Here"
        case .reference: "Add View Here"
        case .move, nil: moveSource == nil ? "Import Here" : "Move Here"
        }
    }

    func createDestination() {
        let title = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let created = try lib.createFolder(title, parent: path.last)
            path.append(created.id)
        } catch {
            message = error.localizedDescription
        }
    }

    var cancelButton: some View {
        Button { dismiss() } label: { Label("Skip Import", systemImage: "xmark") }
            .disabled(saving)
    }

    var pendingFile: some View {
        Button { showingOptions = true } label: {
            HStack(spacing: 12) {
                Image(systemName: Entry(name: draft.url.lastPathComponent).symbol)
                    .font(.title3).foregroundStyle(accent)
                    .frame(width: 42, height: 42)
                    .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(duplicateChoice == .reference ? "Adding a virtual view" :
                         duplicateChoice == .copy ? "Saving a separate copy" :
                         moveSource == nil ? "Importing shared file" : "Moving from Files")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(duplicateChoice == .reference ? (duplicate?.name ?? name) : name)
                        .font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(.primary)
                }
                Spacer(minLength: 8)
                Image(systemName: "slider.horizontal.3").foregroundStyle(accent)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityHint(duplicateChoice == .reference ? "Set a reminder" : "Edit the filename, Smart Collection, or reminder")
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .disabled(saving)
    }

    var importOptions: some View {
        NavigationStack {
            Form {
                if duplicateChoice == .reference {
                    reminderOptions
                } else {
                    Section("File") {
                        TextField("Name", text: $name)
                        LabeledContent("Category", value: draft.category)
                        LabeledContent("File Type Tag", value: Entry(name: draft.url.lastPathComponent).automaticTag)
                    }
                    collectionAndReminder
                }
            }
            .navigationTitle("Import Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { showingOptions = false } }
            }
        }
    }

    var duplicateBackButton: some View {
        Button {
            duplicateChoice = nil
        } label: {
            Label("Duplicate Options", systemImage: "chevron.left")
        }
        .disabled(saving)
    }

    func duplicateOptions(_ duplicate: Entry) -> some View {
        List {
            Section {
                Label(duplicate.name, systemImage: "doc.on.doc")
                LabeledContent("Stored In", value: (["Files"] + ancestry(duplicate.parent).map(\.name)).joined(separator: " › "))
            } header: {
                Text("Identical File Found")
            }
            Section {
                if moveSource != nil {
                    Button {
                        duplicateChoice = .move
                    } label: {
                        duplicateOption("Move Original", icon: "arrow.right.document",
                                        explanation: "Move the original from Files into your chosen collection.")
                    }.buttonStyle(.plain)
                }
                Button {
                    duplicateChoice = .copy
                } label: {
                    duplicateOption("Keep a Separate Copy", icon: "plus.square.on.square",
                                    explanation: "Save another copy in a collection you choose.")
                }.buttonStyle(.plain)
                Button {
                    duplicateChoice = .reference
                } label: {
                    duplicateOption("Create a Virtual View", icon: Entry.smartCollectionSymbol,
                                    explanation: "Show the existing file in another collection without making a copy.")
                }.buttonStyle(.plain)
            }
        }
        .navigationTitle("Duplicate File")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { cancelButton }
        }
    }

    func duplicateOption(_ title: String, icon: String, explanation: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(explanation).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    @ViewBuilder var collectionAndReminder: some View {
        Section("Organize") {
            Picker("Smart Collection", selection: $collection) {
                Text("None").tag(nil as UUID?)
                ForEach(lib.state.collections) { Text($0.name).tag(Optional($0.id)) }
            }
            if showSmartName {
                TextField("Smart Collection Name", text: $newSmartName)
                Button("Create Smart Collection") { createSmartDestination() }
                    .disabled(newSmartName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button("New Smart Collection", systemImage: "plus") { showSmartName = true }
            }
        }
        reminderOptions
    }

    var reminderOptions: some View {
        Section("Reminder") {
            Toggle("Remind Me", isOn: $reminder)
            if reminder { DatePicker("When", selection: $reminderDate, in: Date.now...) }
        }
    }

    func createSmartDestination() {
        let title = newSmartName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            collection = try lib.createSmartCollection(title).id
            showSmartName = false
            newSmartName = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func save(to parent: UUID?) {
        guard !saving else { return }
        saving = true
        Task {
            do {
                let item: Entry
                if duplicateChoice == .reference {
                    guard let duplicate else { throw CocoaError(.fileNoSuchFile) }
                    item = try lib.addReference(to: duplicate.id, digest: draft.digest, parent: parent)
                } else {
                    let originalExtension = draft.url.pathExtension
                    let final = (name as NSString).pathExtension.isEmpty && !originalExtension.isEmpty ? name + "." + originalExtension : name
                    if duplicateChoice == .copy || moveSource == nil {
                        item = try lib.add(draft.url, title: final, parent: parent, collection: collection,
                                           digest: draft.digest)
                    } else if let stored = storedSource {
                        try lib.move(stored, to: parent, title: final)
                        if let collection { lib.edit(stored) { $0.collections.insert(collection) } }
                        item = lib.entry(stored.id) ?? stored
                    } else if let source = moveSource {
                        do {
                            if let alreadyThere = lib.active.first(where: {
                                !$0.isReference && $0.parent == parent && $0.digest == draft.digest && lib.visible($0)
                            }) {
                                let saved = lib.url(alreadyThere)
                                let digest = draft.digest
                                try await Task.detached {
                                    guard try Library.digest(saved) == digest else { throw CocoaError(.fileReadUnknown) }
                                    try Library.removeImportedSource(source, matching: digest)
                                }.value
                                if let collection { lib.edit(alreadyThere) { $0.collections.insert(collection) } }
                                item = alreadyThere
                            } else {
                                item = try lib.moveImportedFile(source, title: final, parent: parent, collection: collection,
                                                                digest: draft.digest)
                            }
                        } catch {
                            item = try lib.addExternalReference(source, title: final, parent: parent,
                                                                collection: collection, digest: draft.digest)
                        }
                    } else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                }
                if reminder {
                    do { try await lib.remind(item, at: reminderDate) }
                    catch { lib.error = "The file was saved. DocShelf couldn’t schedule the reminder." }
                }
                if item.externalBookmark != nil {
                    lib.error = "The original stayed in Files. DocShelf added a link to it without saving a copy."
                }
                dismiss()
            } catch {
                saving = false
                message = moveSource == nil || duplicateChoice == .copy || duplicateChoice == .reference
                    ? error.localizedDescription
                    : "DocShelf couldn’t move the original. " + error.localizedDescription
            }
        }
    }
}

struct ActionSheet: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    let action: FileAction
    let unlocked: (URL) -> Void
    @State private var name = ""
    @State private var parent: UUID?
    @State private var password = ""
    @State private var confirmation = ""
    @State private var collections: Set<UUID> = []
    @State private var failure: String?

    var item: Entry { lib.entry(action.entry.id) ?? action.entry }

    var body: some View {
        NavigationStack {
            Form {
                switch action.kind {
                case .rename:
                    TextField("File name", text: $name)
                case .move:
                    FolderPicker(selection: $parent, excluding: item.id)
                case .organize:
                    Section("Smart Collections") {
                        if lib.state.collections.isEmpty { Text("No Smart Collections available.").foregroundStyle(.secondary) }
                        ForEach(lib.state.collections) { collection in
                            Toggle(collection.name, isOn: membership(collection.id, in: $collections))
                        }
                    }
                case .protect, .unlock:
                    Section {
                        SecureField("Password", text: $password)
                        if action.kind == .protect { SecureField("Confirm password", text: $confirmation) }
                    } footer: {
                        if action.kind == .protect { Text("Use at least 8 characters. You’ll need this password to open the file.") }
                    }
                }
            }
            .navigationTitle(action.kind.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action.kind == .unlock ? "Open" : "Done") { commit() }
                        .disabled(action.kind == .protect && (password.count < 8 || password != confirmation))
                }
            }
        }
        .onAppear { name = item.name; parent = item.parent; collections = item.collections }
        .alert("DocShelf", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
    func membership<T: Hashable>(_ value: T, in store: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { store.wrappedValue.contains(value) }, set: {
            if $0 { store.wrappedValue.insert(value) } else { store.wrappedValue.remove(value) }
        })
    }
    func commit() {
        do {
            switch action.kind {
            case .move: try lib.move(item, to: parent)
            case .rename: try lib.move(item, to: item.parent, title: name)
            case .organize:
                lib.edit(item) { $0.collections = collections }
            case .protect: try lib.protect(item, password: password)
            case .unlock: unlocked(try lib.decrypt(item, password: password))
            }
            dismiss()
        } catch {
            failure = action.kind == .unlock ? "DocShelf couldn’t unlock this file. Check the password and try again." : error.localizedDescription
        }
    }
}

struct Activity: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct TagManager: View {
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("File Type Filters").font(.headline)
                            Text("DocShelf assigns these tags automatically. Choose which ones appear in Files.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(width: 40, height: 40)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.vertical, 4)
                }
                ForEach(TagFilter.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.filters, id: \.self) { name in
                            row(.automatic(name), icon: group.symbol)
                        }
                    }
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Filters", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
        }
    }

    func row(_ filter: TagFilter, icon: String) -> some View {
        Toggle(isOn: Binding(get: { lib.isFilterEnabled(filter) }, set: { value in
            do { try lib.setFilter(filter, enabled: value) }
            catch { issue = error.localizedDescription }
        })) {
            Label {
                Text(filter.name)
            } icon: {
                Image(systemName: icon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(width: 30, height: 30)
                    .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .tint(accent)
    }
}

enum DocShelfAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: Self { self }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct DocShelfSettings: View {
    var showDeletionNotice = false
    @Environment(Library.self) private var lib
    @AppStorage("docshelf.appearance") private var appearance: DocShelfAppearance = .system
    @AppStorage("docshelf.tripleTapImport") private var tripleTapImport = false
    @Environment(\.dismiss) private var dismiss
    @State private var choosingBackupFolder = false
    @State private var backupMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if !showDeletionNotice {
                    Section("Appearance") {
                        Picker(selection: $appearance) {
                            ForEach(DocShelfAppearance.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        } label: {
                            Label("Theme", systemImage: "circle.lefthalf.filled")
                        }
                    }
                    Section {
                        Toggle(isOn: $tripleTapImport) {
                            Label("Triple Tap to Import", systemImage: "hand.tap")
                        }
                    } header: {
                        Text("Shortcuts")
                    } footer: {
                        Text("Tap the screen three times inside DocShelf to open the Files picker.")
                    }
                }
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 6) {
                            if lib.usesAppStorage {
                                Text("Back up your files before deleting DocShelf")
                                    .font(.headline)
                                Text("iOS removes DocShelf’s local folder when you delete the app. Back up a copy to a folder outside DocShelf, such as Downloads or iCloud Drive.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Your library is outside DocShelf’s local folder.")
                                    .font(.subheadline)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    Button("Back Up Local Files", systemImage: "externaldrive.badge.plus") {
                        choosingBackupFolder = true
                    }
                } header: {
                    if !showDeletionNotice { Text("Before You Delete DocShelf") }
                } footer: {
                    Text("Backs up stored files and their folders. Tags, virtual views, linked files and Recently Deleted are excluded.")
                }
            }
            .navigationTitle(showDeletionNotice ? "Before You Delete DocShelf" : "Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(isPresented: $choosingBackupFolder) {
            OpenInPlacePicker(allowsMultipleSelection: false, contentTypes: [.folder]) { urls in
                choosingBackupFolder = false
                guard let folder = urls.first else { return }
                do {
                    let name = try lib.backUpLocalFiles(to: folder)
                    backupMessage = "Saved \(name) in the folder you selected."
                } catch {
                    backupMessage = error.localizedDescription
                }
            }
        }
        .alert("File Backup", isPresented: Binding(get: { backupMessage != nil },
                                                    set: { if !$0 { backupMessage = nil } })) {
            Button("OK") { backupMessage = nil }
        } message: { Text(backupMessage ?? "") }
        .preferredColorScheme(appearance.colorScheme)
    }
}
