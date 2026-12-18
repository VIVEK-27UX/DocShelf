import Compression
import Foundation

enum WordDocumentText {
    static func supports(extension fileExtension: String) -> Bool {
        ["docx", "docm"].contains(fileExtension.lowercased())
    }

    static func extract(from url: URL) -> String {
        let maxArchiveSize = 128 * 1024 * 1024
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxArchiveSize,
              let archive = try? Data(contentsOf: url, options: .mappedIfSafe),
              archive.count <= maxArchiveSize,
              let xml = documentXML(in: archive) else { return "" }

        let parser = XMLParser(data: xml)
        let collector = WordTextCollector()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = collector
        return parser.parse() || collector.reachedLimit ? collector.text : ""
    }

    // ZIP sizes in the central directory also work for packages that use data descriptors.
    private static func documentXML(in archive: Data) -> Data? {
        let footerSize = 22
        guard archive.count >= footerSize else { return nil }
        let lastFooter = archive.count - footerSize
        let firstFooter = max(0, lastFooter - Int(UInt16.max))
        guard let footer = (firstFooter...lastFooter).reversed().first(where: {
            archive.zipUInt32(at: $0) == 0x06054b50
                && $0 + footerSize + archive.zipUInt16(at: $0 + 20) == archive.count
        }), archive.zipUInt16(at: footer + 4) == 0, archive.zipUInt16(at: footer + 6) == 0 else { return nil }

        let directoryStart = archive.zipUInt32(at: footer + 16)
        let end = directoryStart + archive.zipUInt32(at: footer + 12)
        var position = directoryStart
        guard end <= footer else { return nil }
        let documentName = Data("word/document.xml".utf8)
        let entryHeaderSize = 46

        while position + entryHeaderSize <= end {
            guard archive.zipUInt32(at: position) == 0x02014b50 else { return nil }
            let nameStart = position + entryHeaderSize
            let nameEnd = nameStart + archive.zipUInt16(at: position + 28)
            let next = nameEnd + archive.zipUInt16(at: position + 30) + archive.zipUInt16(at: position + 32)
            guard next <= end else { return nil }
            if nameEnd - nameStart == documentName.count,
               archive[nameStart..<nameEnd].elementsEqual(documentName) {
                return inflateDocument(in: archive, entry: position, directoryStart: directoryStart)
            }
            position = next
        }
        return nil
    }

    private static func inflateDocument(in archive: Data, entry: Int, directoryStart: Int) -> Data? {
        let local = archive.zipUInt32(at: entry + 42)
        let packedSize = archive.zipUInt32(at: entry + 20)
        let size = archive.zipUInt32(at: entry + 24)
        let method = archive.zipUInt16(at: entry + 10)
        guard archive.zipUInt16(at: entry + 8) & 1 == 0,
              local + 30 <= directoryStart, archive.zipUInt32(at: local) == 0x04034b50,
              (1...(16 * 1024 * 1024)).contains(size), packedSize > 0 else { return nil }

        let start = local + 30 + archive.zipUInt16(at: local + 26) + archive.zipUInt16(at: local + 28)
        guard start + packedSize <= directoryStart else { return nil }
        if method == 0 {
            guard packedSize == size else { return nil }
            return archive.subdata(in: start..<(start + size))
        }
        guard method == 8 else { return nil }

        var xml = Data(count: size + 1)
        let capacity = xml.count
        let decodedSize = xml.withUnsafeMutableBytes { output in
            archive.withUnsafeBytes { input in
                guard let destination = output.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(destination, capacity, source.advanced(by: start),
                                                 packedSize, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedSize == size else { return nil }
        xml.removeLast()
        return xml
    }
}

private final class WordTextCollector: NSObject, XMLParserDelegate {
    private static let namespaces = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]
    private var remaining = 60_000
    private var insideText = false
    private(set) var text = ""
    var reachedLimit: Bool { remaining == 0 }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard let namespaceURI, Self.namespaces.contains(namespaceURI) else { return }
        if elementName == "t" { insideText = true }
        if elementName == "tab" || elementName == "br" { append(" ", parser: parser) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let namespaceURI, Self.namespaces.contains(namespaceURI) else { return }
        if elementName == "t" { insideText = false }
        if elementName == "p", !text.isEmpty { append("\n", parser: parser) }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                publicID: String?, systemID: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { append(string, parser: parser) }
    }

    private func append(_ string: String, parser: XMLParser) {
        let portion = string.prefix(remaining)
        text.append(contentsOf: portion)
        remaining -= portion.count
        if reachedLimit { parser.abortParsing() }
    }
}

private extension Data {
    func zipUInt16(at offset: Int) -> Int {
        Int(self[offset]) | (Int(self[offset + 1]) << 8)
    }

    func zipUInt32(at offset: Int) -> Int {
        zipUInt16(at: offset) | (zipUInt16(at: offset + 2) << 16)
    }
}
