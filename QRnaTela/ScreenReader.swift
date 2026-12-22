import Foundation
import UIKit
import Vision
import ImageIO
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

        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])

        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let located: [Located] = (request.results ?? []).compactMap { item in
            guard let text = item.payloadStringValue, !text.isEmpty else { return nil }
            let b = item.boundingBox
            guard b.minX.isFinite, b.minY.isFinite, b.width.isFinite, b.height.isFinite else { return nil }
            // Vision reports normalized, bottom-left coordinates.
            let r = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                .intersection(unit)
            guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
            return Located(finding: QRFinding(content: text), rect: r)
        }.sorted {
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

// App Intents keeps the app running while the system snippet is visible.
// Only a short-lived result stays in memory, never in UserDefaults/disk.
// A random token binds each tap to its own result and prevents stale actions.
@MainActor
final class CompactSession {
    static let shared = CompactSession()
    struct Result {
        let token: String
        var items: [CompactCode]
        var selected: Int
        var copied: Bool
        let message: String?
        let expiry: TimeInterval
    }

    private var current: Result?
    private var pending: String?
    private var timeout: Task<Void, Never>?
    private init() {}

    func begin() -> String {
        clear()
        let token = UUID().uuidString
        pending = token
        return token
    }

    func finish(_ token: String, items: [CompactCode], message: String? = nil) {
        guard pending == token else { return }
        pending = nil
        current = Result(token: token, items: items, selected: 0, copied: false,
                         message: message, expiry: ProcessInfo.processInfo.systemUptime + 90)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, self?.current?.token == token else { return }
            self?.clear()
        }
    }

    func result(for token: String) -> Result? {
        guard let result = current, result.token == token else { return nil }
        guard ProcessInfo.processInfo.systemUptime < result.expiry else {
            clear()
            return nil
        }
        return result
    }

    func select(_ token: String, index: Int) {
        guard let r = result(for: token), !r.copied, r.items.indices.contains(index) else { return }
        current?.selected = index
    }

    func copy(_ token: String, index: Int) -> Bool {
        guard let r = result(for: token), !r.copied, r.selected == index,
              r.items.indices.contains(index) else { return false }
        let finding = r.items[index].finding
        guard finding.isPix || finding.url == nil else { return false }
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: finding.content]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        // Release the captured crop and payload after the explicit action.
        current?.items.removeAll()
        current?.copied = true
        return true
    }

    func url(_ token: String, index: Int) -> URL? {
        guard let r = result(for: token), !r.copied, r.selected == index,
              r.items.indices.contains(index) else { return nil }
        let finding = r.items[index].finding
        return finding.isPix ? nil : finding.url
    }

    func clear() {
        timeout?.cancel()
        timeout = nil
        pending = nil
        current = nil
    }
}
