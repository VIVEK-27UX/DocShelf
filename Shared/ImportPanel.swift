import SwiftUI

struct Destination: Codable, Identifiable {
    let id: UUID
    let name: String
    let parent: UUID?
}

struct ShareDestination: Codable {
    var id: UUID?
    var name: String?
    var smartID: UUID?
    var reminder: Date?
    var moveOriginalFromFiles: Bool?
    var batchID: UUID?
}

struct ImportResult {
    let count: Int
    var message: String?
}

struct ImportPanel: View {
    let names: [String]
    @State private var destinations: [Destination]
    let smartCollections: [Destination]
    let fromShareSheet: Bool
    let createFolder: ((String, UUID?) throws -> Destination)?
    let save: (ShareDestination) async -> ImportResult
    let close: () -> Void
    @State private var selection: UUID?
    @State private var collapsed: Set<UUID> = []
    @State private var smartID: UUID?
    @State private var reviewing = false
    @State private var name = ""
    @State private var moveOriginalFromFiles = false
    @State private var remind = false
    @State private var reminder = Date.now.addingTimeInterval(3600)
    @State private var saving = false
    @State private var result: String?
    @State private var creatingFolder = false
    @State private var folderName = ""
    @State private var folderError: String?
    init(names: [String], destinations: [Destination], smartCollections: [Destination],
         fromShareSheet: Bool, initialParent: UUID? = nil, initialCollection: UUID? = nil,
         createFolder: ((String, UUID?) throws -> Destination)? = nil,
         save: @escaping (ShareDestination) async -> ImportResult, close: @escaping () -> Void) {
        self.names = names
        _destinations = State(initialValue: destinations)
        self.createFolder = createFolder
        self.smartCollections = smartCollections
        self.fromShareSheet = fromShareSheet
        self.save = save
        self.close = close
        _selection = State(initialValue: initialParent)
        _smartID = State(initialValue: initialCollection)
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var location: String {
        var names = [String]()
        var current = selection
        let indexed = Dictionary(uniqueKeysWithValues: destinations.map { ($0.id, $0) })
        while let id = current, let folder = indexed[id] {
            names.append(folder.name)
            current = folder.parent
        }
        return (["Files"] + names.reversed()).joined(separator: " › ")
    }

    private struct DestinationRow: Identifiable {
        let folder: Destination
        let depth: Int
        let hasChildren: Bool
        var id: UUID { folder.id }
    }

    private var destinationRows: [DestinationRow] {
        let children = Dictionary(grouping: destinations.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, by: \.parent)
        func rows(parent: UUID?, depth: Int) -> [DestinationRow] {
            (children[parent] ?? []).flatMap { folder in
                let row = DestinationRow(folder: folder, depth: depth, hasChildren: children[folder.id] != nil)
                return collapsed.contains(folder.id) ? [row] : [row] + rows(parent: folder.id, depth: depth + 1)
            }
        }
        return rows(parent: nil, depth: 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Text(result)
                } else if names.isEmpty {
                    Text("This source didn’t share a file DocShelf can import.")
                } else {
                    Section {
                        destinationButton(id: nil, title: "Files", icon: "tray.full")
                        ForEach(destinationRows) { row in
                            HStack(spacing: 4) {
                                if row.hasChildren {
                                    Button {
                                        if collapsed.contains(row.id) { collapsed.remove(row.id) }
                                        else { collapsed.insert(row.id) }
                                    } label: {
                                        Image(systemName: collapsed.contains(row.id) ? "chevron.right" : "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel((collapsed.contains(row.id) ? "Expand " : "Collapse ") + row.folder.name)
                                } else {
                                    Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
                                }
                                destinationButton(id: row.id, title: row.folder.name, icon: "folder.fill")
                            }
                            .padding(.leading, CGFloat(min(row.depth, 6)) * 12)
                        }
                        if createFolder != nil {
                            Button("New Folder", systemImage: "plus.circle") { creatingFolder = true }
                        }
                    } header: {
                        Text("Save To")
                    } footer: {
                        if destinations.isEmpty { Text("There are no folders yet. You can save directly to Files.") }
                    }
                    Section(fromShareSheet ? "Shared Files" : "Selected Files") {
                        ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                            Label(name, systemImage: "doc")
                        }
                    }
                }
            }
            .navigationTitle("Import to DocShelf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil && !names.isEmpty ? "Cancel" : "Done", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if result == nil && !names.isEmpty {
                        Button("Continue") {
                            if names.count == 1 { name = names[0] }
                            reviewing = true
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $reviewing) { summary }
            .alert("New Folder", isPresented: $creatingFolder) {
                TextField("Name", text: $folderName)
                Button("Cancel", role: .cancel) { folderName = "" }
                Button("Create") {
                    do {
                        if let folder = try createFolder?(folderName, selection) {
                            destinations.append(folder)
                            if let selection { collapsed.remove(selection) }
                            selection = folder.id
                        }
                    } catch { folderError = error.localizedDescription }
                    folderName = ""
                }
                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("Folder Couldn’t Be Created", isPresented: Binding(get: { folderError != nil }, set: {
                if !$0 { folderError = nil }
            })) {
                Button("OK") { folderError = nil }
            } message: { Text(folderError ?? "") }
        }
        .interactiveDismissDisabled(saving)
    }

    func destinationButton(id: UUID?, title: String, icon: String) -> some View {
        Button {
            selection = id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Color.accentColor)
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 4)
                if selection == id {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(selection == id ? [.isSelected] : [])
    }

    var summary: some View {
        Form {
            Section {
                LabeledContent("Save To", value: location)
                if names.count == 1 {
                    TextField("File Name", text: $name)
                } else {
                    LabeledContent("Files", value: String(names.count))
                }
            }
            if !smartCollections.isEmpty {
                Section("Organize") {
                    Picker("Smart Collection", selection: $smartID) {
                        Text("None").tag(nil as UUID?)
                        ForEach(smartCollections) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
            }
            if fromShareSheet {
                Section {
                    Toggle("Move Original from Files", isOn: $moveOriginalFromFiles)
                } footer: {
                    Text(moveOriginalFromFiles
                         ? "Open DocShelf and select the original files in Apple Files to finish the move."
                         : "DocShelf imports the shared file. The source app keeps its original.")
                }
            }
            Section("Reminder") {
                Toggle("Remind Me", isOn: $remind)
                if remind { DatePicker("When", selection: $reminder, in: Date.now...) }
            }
        }
        .disabled(saving)
        .navigationTitle("Import Summary")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(fromShareSheet ? (moveOriginalFromFiles ? "Queue Move" : "Import") : "Move") { commit() }
                    .disabled(saving || (names.count == 1 && cleanName.isEmpty))
            }
        }
        .overlay { if saving { ProgressView("Saving…") } }
    }

    func commit() {
        saving = true
        let request = ShareDestination(id: selection, name: names.count == 1 && cleanName != names.first ? cleanName : nil,
                                       smartID: smartID, reminder: remind ? reminder : nil,
                                       moveOriginalFromFiles: moveOriginalFromFiles, batchID: UUID())
        Task {
            let outcome = await save(request)
            saving = false
            if let message = outcome.message {
                result = message
                reviewing = false
            } else if fromShareSheet && moveOriginalFromFiles && outcome.count > 0 {
                result = "Queued \(outcome.count) of \(names.count) files. Select the originals once in DocShelf to finish the move."
                reviewing = false
            } else if outcome.count == names.count {
                close()
            } else {
                result = "DocShelf received \(outcome.count) of \(names.count) files."
                reviewing = false
            }
        }
    }
}
