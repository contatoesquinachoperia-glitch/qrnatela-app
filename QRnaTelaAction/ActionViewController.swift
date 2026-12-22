import Foundation
import UIKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import SafariServices
import Combine

// Only the image explicitly supplied by the host's share sheet is read.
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
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        let candidates = providers.filter { ImageAttachment.supports($0) }
        guard !candidates.isEmpty else {
            model.fail("Compartilhe a imagem com QR Code.")
            return
        }

        work = Task { [weak self] in
            do {
                let data = try await ImageAttachment.load(candidates)
                try Task.checkCancellation()
                let codes = try await Task.detached(priority: .userInitiated) {
                    try ScreenDecoder.scan(data: data)
                }.value
                try Task.checkCancellation()
                guard let self, !self.finished else { return }
                self.model.present(codes)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !self.finished else { return }
                self.model.fail("Não foi possível abrir a imagem. Compartilhe a foto do QR Code, não apenas o texto ou link.")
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
            try? await Task.sleep(for: .milliseconds(700))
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

    var selectedCode: CompactCode? {
        items.indices.contains(selected) ? items[selected] : nil
    }

    func present(_ codes: [CompactCode]) {
        items = codes
        selected = 0
        loading = false
        copied = false
        message = codes.isEmpty ? "Nenhum QR Code encontrado." : nil
    }

    func fail(_ text: String) {
        clear()
        message = text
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
    }

    func clear() {
        items.removeAll()
        selected = 0
        loading = false
        copied = false
        message = nil
    }
}

enum AttachmentError: Error { case unreadable, tooLarge }

@MainActor
private enum ImageAttachment {
    nonisolated static let limit = 32 * 1024 * 1024
    private static let genericTypes = [UTType.data.identifier, UTType.item.identifier]

    static func supports(_ provider: NSItemProvider) -> Bool {
        !types(for: provider).isEmpty
    }

    // A host may advertise a JPEG/PNG, a local file URL, or a generic
    // file representation. Never interpret web URLs as image sources.
    private static func types(for provider: NSItemProvider) -> [String] {
        let registered = provider.registeredTypeIdentifiers
        let images = registered.filter { UTType($0)?.conforms(to: .image) == true }
        let files = registered.filter { UTType($0)?.conforms(to: .fileURL) == true }
        let generic = registered.filter { genericTypes.contains($0) }
        var types = images + files + generic
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           !types.contains(UTType.image.identifier) {
            types.append(UTType.image.identifier)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           !types.contains(UTType.fileURL.identifier) {
            types.append(UTType.fileURL.identifier)
        }
        return types
    }

    static func load(_ providers: [NSItemProvider]) async throws -> Data {
        // Prefer providers explicitly identified as images over generic files.
        let ordered = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            + providers.filter { !$0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        for provider in ordered {
            for type in types(for: provider) {
                try Task.checkCancellation()
                let isFileURL = UTType(type)?.conforms(to: .fileURL) == true
                if !isFileURL {
                    // Read inside the callback: provider-owned temporary files
                    // need not exist after the callback returns.
                    if let data = await loadFile(provider, type: type) { return data }
                    try Task.checkCancellation()
                    if let data = await loadRepresentation(provider, type: type) { return data }
                    try Task.checkCancellation()
                }
                if let data = await loadItem(provider, type: type) { return data }
            }
        }
        throw AttachmentError.unreadable
    }

    // Identify image bytes before sending them to the QR decoder. A generic
    // file may be a document or other unsupported item.
    nonisolated private static func imageData(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= limit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true else { return nil }
        return data
    }

    nonisolated private static func readFile(_ url: URL) -> Data? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= limit,
              let data = try? Data(contentsOf: url) else { return nil }
        return imageData(data)
    }

    private static func loadFile(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                continuation.resume(returning: url.flatMap { ImageAttachment.readFile($0) })
            }
        }
    }

    private static func loadRepresentation(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data.flatMap { ImageAttachment.imageData($0) })
            }
        }
    }

    private static func loadItem(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                if let data = item as? Data {
                    continuation.resume(returning: ImageAttachment.imageData(data))
                } else if let url = item as? URL {
                    continuation.resume(returning: ImageAttachment.readFile(url))
                } else if let image = item as? UIImage,
                          image.size.width * image.scale <= 4096,
                          image.size.height * image.scale <= 4096,
                          let data = image.pngData() {
                    continuation.resume(returning: ImageAttachment.imageData(data))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
