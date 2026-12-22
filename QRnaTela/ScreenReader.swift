import Foundation
import UIKit
import Vision
import ImageIO
import CoreImage
import UniformTypeIdentifiers

// Immutable value objects. CGImage is immutable; the raster is copied to
// a new independent bitmap before being handed to the main actor.
struct CompactCode: @unchecked Sendable {
    let finding: QRFinding
    let image: CGImage?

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
    case invalidImage, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "Não foi possível ler a imagem da tela."
        case .tooLarge: return "A imagem é grande demais para leitura."
        }
    }
}

enum ScreenDecoder {
    private struct Located {
        let finding: QRFinding
        let rect: CGRect
    }

    static func scan(data: Data) throws -> [CompactCode] {
        guard data.count <= 32 * 1024 * 1024 else { throw ScreenScanError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw ScreenScanError.invalidImage }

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
            let a = hypot($0.rect.midX - 0.5, $0.rect.midY - 0.5)
            let b = hypot($1.rect.midX - 0.5, $1.rect.midY - 0.5)
            return a < b
        }

        // At most eight distinct QR values in one invocation; prioritize
        // the codes nearest to the center. No action is performed here.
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
