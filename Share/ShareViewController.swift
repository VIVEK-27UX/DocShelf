import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
            .filter { Self.fileType($0) != nil }
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.docshelf.filemanager")
        let destinations = root.flatMap { try? Data(contentsOf: $0.appending(path: "destinations.json")) }
            .flatMap { try? JSONDecoder().decode([Destination].self, from: $0) } ?? []
        let smartCollections = root.flatMap { try? Data(contentsOf: $0.appending(path: "smart-destinations.json")) }
            .flatMap { try? JSONDecoder().decode([Destination].self, from: $0) } ?? []
        let host = UIHostingController(rootView: ImportPanel(
            names: providers.map { $0.suggestedName ?? "Shared file" },
            destinations: destinations.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            smartCollections: smartCollections,
            fromShareSheet: true,
            save: { selection in
                guard let root else { return ImportResult(count: 0, message: "DocShelf couldn’t access shared storage.") }
                var saved = 0
                for provider in providers {
                    if (try? await Self.queue(provider, root: root, selection: selection)) != nil { saved += 1 }
                }
                return ImportResult(count: saved)
            },
            close: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        ))
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }

    nonisolated private static func fileType(_ provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        return types.first { $0.conforms(to: .data) && !$0.conforms(to: .fileURL) }
            ?? types.first { $0.conforms(to: .fileURL) }
    }

    nonisolated private static func queue(_ provider: NSItemProvider, root: URL, selection: ShareDestination) async throws {
        guard let type = fileType(provider) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let inbox = root.appending(path: "Inbox")
        let name = provider.suggestedName
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if type.conforms(to: .fileURL) {
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    continuation.resume(with: Result {
                        guard let url, url.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                        try stage(url, inbox: inbox, name: name, selection: selection)
                    })
                }
            } else {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    continuation.resume(with: Result {
                        guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                        try stage(url, inbox: inbox, name: name, selection: selection)
                    })
                }
            }
        }
    }

    nonisolated private static func stage(_ url: URL, inbox: URL, name: String?, selection: ShareDestination) throws {
        let fm = FileManager.default
        let id = UUID().uuidString
        let pending = inbox.appending(path: "." + id)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let suggested = name.map { ($0 as NSString).lastPathComponent } ?? url.lastPathComponent
            let base = suggested.isEmpty || suggested.hasPrefix(".") ? url.lastPathComponent : suggested
            let ext = (base as NSString).pathExtension
            let final = ext.isEmpty && !url.pathExtension.isEmpty ? base + "." + url.pathExtension : base
            guard !final.isEmpty, !final.hasPrefix(".") else { throw CocoaError(.fileWriteInvalidFileName) }
            try fm.createDirectory(at: pending, withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: pending.appending(path: final))
            try JSONEncoder().encode(selection).write(to: pending.appending(path: ".destination"), options: .atomic)
            try fm.moveItem(at: pending, to: inbox.appending(path: id))
        } catch {
            try? fm.removeItem(at: pending)
            throw error
        }
    }
}
