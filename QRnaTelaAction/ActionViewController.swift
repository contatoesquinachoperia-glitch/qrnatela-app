import Foundation
import UIKit
import SwiftUI
import UniformTypeIdentifiers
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
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }) else {
            model.fail("Compartilhe uma imagem ou uma captura de tela.")
            return
        }

        work = Task { [weak self] in
            do {
                let data = try await ImageAttachment.load(provider)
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
                self.model.fail("Não foi possível ler a imagem. Tente compartilhar novamente.")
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

    static func load(_ provider: NSItemProvider) async throws -> Data {
        let actualTypes = provider.registeredTypeIdentifiers.filter {
            UTType($0)?.conforms(to: .image) == true
        }
        let type = actualTypes.first ?? UTType.image.identifier
        if let data = await loadRepresentation(provider, type: type) {
            guard data.count <= limit else { throw AttachmentError.tooLarge }
            return data
        }
        // Some host apps provide UIImage or a temporary file rather than Data.
        // Read it only inside the provider callback; no file is created by QRNATELA.
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                do {
                    if let data = item as? Data {
                        guard data.count <= limit else { throw AttachmentError.tooLarge }
                        continuation.resume(returning: data)
                    } else if let url = item as? URL, url.isFileURL {
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        guard let size, size <= limit else { throw AttachmentError.tooLarge }
                        let data = try Data(contentsOf: url)
                        guard data.count <= limit else { throw AttachmentError.tooLarge }
                        continuation.resume(returning: data)
                    } else if let image = item as? UIImage {
                        let scale = image.scale
                        guard image.size.width * scale <= 4096,
                              image.size.height * scale <= 4096,
                              let data = image.pngData(), data.count <= limit else {
                            throw AttachmentError.tooLarge
                        }
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: error ?? AttachmentError.unreadable)
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func loadRepresentation(_ provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
