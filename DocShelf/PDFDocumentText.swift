import PDFKit
import Vision

enum PDFDocumentText {
    static func extract(from url: URL) -> String {
        guard let document = PDFDocument(url: url), !document.isLocked else { return "" }

        var text = ""
        for index in 0..<document.pageCount {
            guard !Task.isCancelled else { return "" }
            let pageText = autoreleasepool {
                guard let page = document.page(at: index) else { return "" }
                let embedded = normalized(page.string ?? "")
                if embedded.contains(where: \.isLetter) {
                    return embedded
                }
                // Some scans carry a selectable page number but no body text.
                let recognized = recognize(page)
                return recognized.isEmpty ? embedded : recognized
            }
            guard !pageText.isEmpty else { continue }
            if !text.isEmpty { text.append("\n") }
            text.append(pageText)
        }
        return text
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00AD}", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func recognize(_ page: PDFPage) -> String {
        guard !Task.isCancelled, let image = render(page) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil else { return "" }
        return normalized(request.results?.compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ") ?? "")
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        guard let source = page.pageRef else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let longestSide = max(bounds.width, bounds.height)
        guard longestSide.isFinite, bounds.width > 0, bounds.height > 0 else { return nil }

        let scale = 2_200 / longestSide
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo) else { return nil }

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(canvas)
        context.concatenate(source.getDrawingTransform(.cropBox, rect: canvas, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(source)
        return context.makeImage()
    }
}
