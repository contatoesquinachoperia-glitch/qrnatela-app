import Foundation
import UIKit
import CoreGraphics
import Vision
import ImageIO
import CoreImage
import UniformTypeIdentifiers

// Immutable value objects. CGImage is immutable; the raster is copied to
// a new independent bitmap before being handed to the main actor.
struct CompactCode: @unchecked Sendable {
    let finding: QRFinding
    let image: CGImage?
    let pageNumber: Int?

    init(finding: QRFinding, image: CGImage?, pageNumber: Int? = nil) {
        self.finding = finding
        self.image = image
        self.pageNumber = pageNumber
    }

    var actionTitle: String {
        if finding.isPix { return "Copiar PIX" }
        if finding.url != nil { return "Abrir link" }
        return "Copiar texto"
    }
    var symbol: String {
        if finding.url != nil && !finding.isPix { return "arrow.up.right" }
        return "doc.on.doc"
    }
}

enum ScreenScanError: LocalizedError {
    case invalidImage, tooLarge, invalidPDF, protectedPDF
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "Não foi possível ler a imagem da tela."
        case .tooLarge: return "O arquivo é grande demais para leitura."
        case .invalidPDF: return "Não foi possível ler o PDF."
        case .protectedPDF: return "O PDF está protegido por senha."
        }
    }
}

enum ScreenDecoder {
    static let maxPDFPages = 12
    // Lower memory use for older iPhones; the tiled QR fallback remains
    // enabled for dense documents.
    private static var rasterLimit: Int {
        if #available(iOS 17.0, *) { return 4096 }
        return 3072
    }

    // PDF headers may have a small prefix before %PDF-. A header is only
    // a routing hint: Core Graphics validates the actual document.
    static func looksLikePDF(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    private struct Located {
        let finding: QRFinding
        let rect: CGRect
    }

    static func scan(data: Data) throws -> [CompactCode] {
        guard data.count <= 32 * 1024 * 1024 else { throw ScreenScanError.tooLarge }
        if looksLikePDF(data) { return try scanPDF(data) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: rasterLimit
              ] as CFDictionary) else { throw ScreenScanError.invalidImage }

        return try scanAllOnImage(image)
    }

    private static func scanAllOnImage(_ image: CGImage) throws -> [CompactCode] {
        let full = try scanImage(image)
        guard full.count < 2, max(image.width, image.height) >= 1000 else { return full }
        var result = full
        var seen = Set(full.map { $0.finding.content })
        for code in scanTiles(image) where result.count < 8 {
            if seen.insert(code.finding.content).inserted { result.append(code) }
        }
        return result
    }

    private static func scanPDF(_ data: Data) throws -> [CompactCode] {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { throw ScreenScanError.invalidPDF }
        guard !document.isEncrypted || document.isUnlocked else { throw ScreenScanError.protectedPDF }
        let count = min(document.numberOfPages, maxPDFPages)
        guard count > 0 else { throw ScreenScanError.invalidPDF }
        var didAnalyze = false
        var results = [CompactCode]()
        var seen = Set<String>()
        // Render and release one page at a time; no temporary photos or
        // PDF pages are written to the photo library or to the network.
        for number in 1...count {
            try Task.checkCancellation()
            let result: [CompactCode]? = autoreleasepool {
                guard let page = document.page(at: number), let image = render(page) else { return nil }
                do {
                    // Run full-page detection and, when fewer than two
                    // symbols are found, overlapping high-resolution crops.
                    return try scanAllOnImage(image)
                } catch {
                    let recovered = scanTiles(image)
                    return recovered.isEmpty ? nil : recovered
                }
            }
            if let result {
                didAnalyze = true
                for code in result where results.count < 8 {
                    guard seen.insert(code.finding.content).inserted else { continue }
                    results.append(CompactCode(finding: code.finding, image: code.image, pageNumber: number))
                }
                if results.count >= 8 { return results }
            }
        }
        guard didAnalyze else { throw ScreenScanError.invalidPDF }
        return results
    }

    private static func render(_ page: CGPDFPage) -> CGImage? {
        let cropRect = page.getBoxRect(.cropBox)
        let box: CGPDFBox = cropRect.isEmpty ? .mediaBox : .cropBox
        let rect = page.getBoxRect(box).standardized
        guard rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0 else { return nil }
        let rotated = abs(page.rotationAngle % 180) == 90
        let pageW = rotated ? rect.height : rect.width
        let pageH = rotated ? rect.width : rect.height
        let scale = CGFloat(rasterLimit) / max(pageW, pageH)
        guard scale.isFinite else { return nil }
        let width = max(1, Int((pageW * scale).rounded()))
        let height = max(1, Int((pageH * scale).rounded()))
        guard width <= rasterLimit, height <= rasterLimit,
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.concatenate(page.getDrawingTransform(box, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func scanTiles(_ image: CGImage) -> [CompactCode] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 100, height > 100 else { return [] }
        let tileW = (width * 0.62).rounded(.up), tileH = (height * 0.62).rounded(.up)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var seen = Set<String>()
        var result = [CompactCode]()
        for y in [CGFloat(0), height - tileH] {
            for x in [CGFloat(0), width - tileW] {
                if Task.isCancelled || result.count >= 8 { return result }
                autoreleasepool {
                    let rect = CGRect(x: x, y: y, width: tileW, height: tileH).integral.intersection(bounds)
                    guard let tile = image.cropping(to: rect),
                          let codes = try? scanImage(tile) else { return }
                    for code in codes where result.count < 8 {
                        if seen.insert(code.finding.content).inserted { result.append(code) }
                    }
                }
            }
        }
        return result
    }

    private static func scanImage(_ image: CGImage) throws -> [CompactCode] {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        func location(_ text: String?, _ b: CGRect) -> Located? {
            guard let text, !text.isEmpty,
                  b.minX.isFinite, b.minY.isFinite, b.width.isFinite, b.height.isFinite else { return nil }
            // Both detectors use bottom-left coordinates; normalize before cropping.
            let r = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                .intersection(unit)
            guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
            return Located(finding: QRFinding(content: text), rect: r)
        }

        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        var located = [Located]()
        var visionError: Error?
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
            located = (request.results ?? []).compactMap { location($0.payloadStringValue, $0.boundingBox) }
        } catch {
            visionError = error
        }

        // A second system-provided detector can recover QR symbols that
        // Vision misses, including dense payment codes.
        if located.isEmpty {
            if let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                         options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) {
                let features = detector.features(in: CIImage(cgImage: image))
                let w = CGFloat(image.width), h = CGFloat(image.height)
                located = features.compactMap { feature in
                    guard let qr = feature as? CIQRCodeFeature else { return nil }
                    let b = qr.bounds
                    return location(qr.messageString, CGRect(x: b.minX/w, y: b.minY/h,
                                                              width: b.width/w, height: b.height/h))
                }
            } else if let visionError {
                throw visionError
            }
        }
        located.sort {
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }

        // At most eight distinct QR values in reading order. No action
        // is performed until the user selects a code.
        var seen = Set<String>()
        var results = [CompactCode]()
        for item in located where results.count < 8 {
            guard seen.insert(item.finding.content).inserted else { continue }
            results.append(CompactCode(finding: item.finding, image: crop(image, rect: item.rect)))
        }
        // Only copied QR thumbnails and payloads return. The full screenshot
        // is not stored, written to files, or sent to any server.
        return results
    }

    private static func crop(_ image: CGImage, rect: CGRect) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let pixels = CGRect(x: rect.minX * w, y: rect.minY * h,
                            width: rect.width * w, height: rect.height * h)
            .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1,
              let cropped = image.cropping(to: pixels) else { return nil }
        // CGImage.cropping may reference the full source image; redraw only
        // the crop into a new bounded, independent raster.
        let scale = min(1, 240 / CGFloat(max(cropped.width, cropped.height)))
        let outW = max(1, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(1, Int((CGFloat(cropped.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: outW, height: outH,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH)))
        return context.makeImage()
    }
}
