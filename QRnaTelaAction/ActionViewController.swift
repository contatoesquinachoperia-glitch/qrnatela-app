import Foundation
import UIKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import SafariServices
import Combine

// Only explicitly shared items are read; no background capture.
// The containing app does not open and there is no screen capture session.
@MainActor
final class ActionViewController: UIViewController, SFSafariViewControllerDelegate {
    private let model = ActionReaderModel()
    private var work: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var finished = false
    private var loaded = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 300, height: 310)
        let host = UIHostingController(rootView: ActionReaderView(
            model: model,
            close: { [weak self] in self?.finish() },
            copy: { [weak self] in self?.copySelected() },
            open: { [weak self] in self?.openSelected() }
        ))
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !loaded else { return }
        loaded = true
        let input = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = input.flatMap { $0.attachments ?? [] }
        // Only type identifiers, not file names, contents, URLs, or PIX data.
        let diagnostic = SharedInput.diagnostic(providers)

        work = Task { [weak self] in
            do {
                let result = try await SharedInput.resolve(input, providers: providers)
                try Task.checkCancellation()
                guard let self, !self.finished else { return }
                switch result {
                case .codes(let codes): self.model.present(codes)
                case .noQR: self.model.fail("Imagem recebida, mas nenhum QR Code foi encontrado.", diagnostic: "QR-02 " + diagnostic)
                case .invalidImage: self.model.fail("O arquivo chegou, mas não pôde ser analisado.", diagnostic: "QR-03 " + diagnostic)
                case .noQRInPDF: self.model.fail("PDF recebido. Nenhum QR Code encontrado nas primeiras 12 páginas.", diagnostic: "QR-05 " + diagnostic)
                case .lockedPDF: self.model.fail("O PDF está protegido por senha. Compartilhe uma cópia desbloqueada.", diagnostic: "QR-06 " + diagnostic)
                case .unsupported: self.model.fail("O compartilhamento não entregou uma imagem, PDF legível ou PIX Copia e Cola.", diagnostic: "QR-01 " + diagnostic)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !self.finished else { return }
                self.model.fail("Não foi possível analisar o conteúdo compartilhado.", diagnostic: "QR-04 " + diagnostic)
            }
        }
    }

    private func copySelected() {
        guard !finished, !model.copied, let item = model.selectedCode else { return }
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: item.finding.content]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        model.markCopied()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func openSelected() {
        guard !finished, presentedViewController == nil,
              let finding = model.selectedCode?.finding, !finding.isPix,
              let url = finding.url else { return }
        // Public Safari UI; never reach for UIApplication.shared from an extension.
        // The host stays in control; the user can close Safari or use its Open in Safari control.
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .close
        safari.delegate = self
        present(safari, animated: true)
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        // Safari's own Done/Close returns to the QR result.
        // The top-right X then completes the host's request.
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        work?.cancel()
        dismissal?.cancel()
        model.clear()
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}

@MainActor
final class ActionReaderModel: ObservableObject {
    @Published private(set) var items = [CompactCode]()
    @Published private(set) var selected = 0
    @Published private(set) var loading = true
    @Published private(set) var copied = false
    @Published private(set) var message: String?
    @Published private(set) var diagnostic: String?

    var selectedCode: CompactCode? {
        items.indices.contains(selected) ? items[selected] : nil
    }

    func present(_ codes: [CompactCode]) {
        items = codes
        selected = 0
        loading = false
        copied = false
        message = codes.isEmpty ? "Nenhum QR Code encontrado." : nil
        diagnostic = nil
    }

    func fail(_ text: String, diagnostic: String? = nil) {
        clear()
        message = text
        self.diagnostic = diagnostic
    }

    func select(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selected = index
    }

    func move(_ delta: Int) {
        guard items.count > 1 else { return }
        selected = (selected + delta + items.count) % items.count
    }

    func markCopied() {
        items.removeAll()
        selected = 0
        copied = true
        loading = false
        message = nil
        diagnostic = nil
    }

    func clear() {
        items.removeAll()
        selected = 0
        loading = false
        copied = false
        message = nil
        diagnostic = nil
    }
}

// The diagnostic never includes a payload, URL, path, or file name.
private enum SharedResult {
    case codes([CompactCode]), noQR, invalidImage, unsupported, noQRInPDF, lockedPDF
}

@MainActor
private enum SharedInput {
    nonisolated static let limit = 32 * 1024 * 1024
    private static let generic = [UTType.data.identifier, UTType.item.identifier, UTType.url.identifier]
    private static let pdfAlias = "com.adobe.pdf.file-url"

    private static func isPDFProvider(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
            || provider.registeredTypeIdentifiers.contains(pdfAlias)
    }

    static func diagnostic(_ providers: [NSItemProvider]) -> String {
        let types = Set(providers.flatMap { $0.registeredTypeIdentifiers })
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let names = types.sorted().prefix(8).map { type in
            type.unicodeScalars.filter { allowed.contains($0) }.prefix(80).map { String($0) }.joined()
        }
        return "\(providers.count) item(ns) · " + (names.isEmpty ? "sem tipo de arquivo" : names.joined(separator: ", "))
    }

    private static func types(for provider: NSItemProvider) -> [String] {
        let registered = provider.registeredTypeIdentifiers
        let images = registered.filter { UTType($0)?.conforms(to: .image) == true }
        let pdfs = registered.filter { UTType($0)?.conforms(to: .pdf) == true || $0 == pdfAlias }
        let files = registered.filter { UTType($0)?.conforms(to: .fileURL) == true }
        // PDF first: the host may also offer a low-res preview image.
        var result = pdfs + images + files + registered.filter { generic.contains($0) }
        for type in [UTType.pdf.identifier, UTType.image.identifier, UTType.fileURL.identifier, UTType.url.identifier] {
            if provider.hasItemConformingToTypeIdentifier(type), !result.contains(type) {
                result.append(type)
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    static func resolve(_ input: [NSExtensionItem], providers: [NSItemProvider]) async throws -> SharedResult {
        var hadImage = false
        var analyzedImage = false
        var analyzedPDF = false
        var lockedPDF = false
        var seen = Set<Int>()
        var sharedPix: CompactCode?

        // Scan each distinct usable representation. A host may supply a
        // preview first and the original image as another representation.
        func inspect(_ data: Data?) async throws -> [CompactCode]? {
            guard let data, seen.insert(data.hashValue).inserted else { return nil }
            hadImage = true
            try Task.checkCancellation()
            do {
                let scanner = Task.detached(priority: .userInitiated) {
                    try ScreenDecoder.scan(data: data)
                }
                let codes = try await withTaskCancellationHandler(operation: {
                    try await scanner.value
                }, onCancel: {
                    scanner.cancel()
                })
                if ScreenDecoder.looksLikePDF(data) { analyzedPDF = true }
                else { analyzedImage = true }
                return codes.isEmpty ? nil : codes
            } catch ScreenScanError.protectedPDF {
                lockedPDF = true
                return nil
            } catch {
                try Task.checkCancellation()
                return nil
            }
        }

        let ordered = providers.filter { isPDFProvider($0) }
            + providers.filter { !isPDFProvider($0) && $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            + providers.filter { !isPDFProvider($0) && !$0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        for provider in ordered {
            try Task.checkCancellation()
            // Some document providers expose the file as NSURL rather
            // than as raw PDF bytes. Read within the provider callback.
            if (isPDFProvider(provider) || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)),
               provider.canLoadObject(ofClass: NSURL.self),
               let codes = try await inspect(await loadURLObject(provider)) { return .codes(codes) }
            if !isPDFProvider(provider), provider.canLoadObject(ofClass: UIImage.self),
               let image = await loadImageObject(provider),
               let codes = try await inspect(normalize(image)) { return .codes(codes) }
            for type in types(for: provider) {
                try Task.checkCancellation()
                // Legacy representations used by messaging applications
                // may be URL, UIImage, raw Data or text.
                if let item = await loadLegacy(provider, type: type) {
                    switch item {
                    case .bytes(let data):
                        if let codes = try await inspect(data) { return .codes(codes) }
                    case .bitmap(let image):
                        if let codes = try await inspect(normalize(image)) { return .codes(codes) }
                    case .text(let text):
                        if sharedPix == nil { sharedPix = pix(text) }
                    }
                }
                let urlType = UTType(type)?.conforms(to: .url) == true
                if !urlType || type == pdfAlias || UTType(type)?.conforms(to: .pdf) == true {
                    if let codes = try await inspect(await loadFile(provider, type: type)) { return .codes(codes) }
                    try Task.checkCancellation()
                    if let codes = try await inspect(await loadInPlace(provider, type: type)) { return .codes(codes) }
                    try Task.checkCancellation()
                    if let codes = try await inspect(await loadBytes(provider, type: type)) { return .codes(codes) }
                }
            }
        }

        // If the app provided a PIX Copia e Cola as text instead of a photo,
        // use the exact code (except surrounding whitespace). Never derive
        // payment data from a URL, caption fragments or OCR.
        if let sharedPix { return .codes([sharedPix]) }
        for item in input {
            if let code = pix(item.attributedContentText?.string) { return .codes([code]) }
        }
        for provider in providers {
            let registered = provider.registeredTypeIdentifiers
            var textTypes = registered.filter {
                UTType($0)?.conforms(to: .plainText) == true || $0 == UTType.text.identifier || generic.contains($0)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               !textTypes.contains(UTType.plainText.identifier) {
                textTypes.append(UTType.plainText.identifier)
            }
            for type in textTypes {
                try Task.checkCancellation()
                if case .text(let text)? = await loadLegacy(provider, type: type),
                   let code = pix(text) { return .codes([code]) }
                if let text = await loadTextBytes(provider, type: type),
                   let code = pix(text) { return .codes([code]) }
            }
        }
        if analyzedPDF { return .noQRInPDF }
        if lockedPDF { return .lockedPDF }
        return analyzedImage ? .noQR : (hadImage ? .invalidImage : .unsupported)
    }

    private static func pix(_ input: String?) -> CompactCode? {
        guard let input, input.utf8.count <= 8192 else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let finding = QRFinding(content: text)
        guard finding.isPix,
              text.range(of: "6304[0-9A-Fa-f]{4}$", options: .regularExpression) != nil,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return CompactCode(finding: finding, image: nil)
    }

    // Bound bitmap dimensions and normalize orientation before scanning.
    private static func normalize(_ image: UIImage) -> Data? {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        // Smaller intermediate bitmaps on older devices reduce share-extension memory.
        let maxDimension: CGFloat
        if #available(iOS 17.0, *) { maxDimension = 3072 }
        else { maxDimension = 2560 }
        let scale = min(1, maxDimension / max(w, h))
        let size = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = resized.pngData(), data.count <= limit else { return nil }
        return data
    }

    nonisolated private static func documentData(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= limit else { return nil }
        // Do NOT ask ImageIO to treat a PDF as an ordinary image. Forward
        // the complete PDF bytes to the page renderer and QR scanner.
        if ScreenDecoder.looksLikePDF(data) { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true else { return nil }
        return data
    }

    nonisolated private static func readFile(_ url: URL) -> Data? {
        // Only provider-supplied local URLs are read, never network URLs.
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result: Data?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { readable in
            guard let file = try? FileHandle(forReadingFrom: readable) else { return }
            defer { try? file.close() }
            // No reliance on a File Provider returning file size metadata.
            var bytes = Data()
            do {
                while bytes.count <= limit {
                    let count = min(1_048_576, limit + 1 - bytes.count)
                    guard count > 0, let chunk = try file.read(upToCount: count), !chunk.isEmpty else { break }
                    bytes.append(chunk)
                }
                result = SharedInput.documentData(bytes)
            } catch { return }
        }
        return coordinatorError == nil ? result : nil
    }

    private enum Legacy {
        case bytes(Data), bitmap(UIImage), text(String)
    }

    private static func loadImageObject(_ provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { image, _ in
                continuation.resume(returning: image as? UIImage)
            }
        }
    }

    private static func loadURLObject(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: NSURL.self) { object, _ in
                guard let url = object as? NSURL else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: SharedInput.readFile(url as URL))
            }
        }
    }

    private static func loadLegacy(_ provider: NSItemProvider, type: String) async -> Legacy? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                if let image = item as? UIImage {
                    continuation.resume(returning: .bitmap(image))
                } else if let url = item as? URL, let data = SharedInput.readFile(url) {
                    continuation.resume(returning: .bytes(data))
                } else if let data = item as? Data {
                    if let image = SharedInput.documentData(data) {
                        continuation.resume(returning: .bytes(image))
                    } else if data.count <= 8192, let text = String(data: data, encoding: .utf8) {
                        continuation.resume(returning: .text(text))
                    } else { continuation.resume(returning: nil) }
                } else if let text = item as? String {
                    continuation.resume(returning: .text(text))
                } else { continuation.resume(returning: nil) }
            }
        }
    }

    private static func loadFile(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                continuation.resume(returning: url.flatMap { SharedInput.readFile($0) })
            }
        }
    }

    private static func loadInPlace(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, _ in
                continuation.resume(returning: url.flatMap { SharedInput.readFile($0) })
            }
        }
    }

    private static func loadBytes(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data.flatMap { SharedInput.documentData($0) })
            }
        }
    }

    private static func loadTextBytes(_ provider: NSItemProvider, type: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                guard let data, data.count <= 8192 else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }
}
