import SwiftUI
import AppIntents
import UniformTypeIdentifiers
import UIKit

@main
struct QRnaTelaApp: App {
    var body: some Scene {
        WindowGroup { ReaderView() }
    }
}

// Shortcuts captures ONE still image first, then sends it to this action.
// QRNATELA never opens a capture stream or polls the screen.
struct CompactQRIntent: AppIntent {
    static let title: LocalizedStringResource = "Ler QR da tela"
    static let description = IntentDescription("Identifica um QR Code na imagem recebida pelo atalho e mostra uma ação compacta.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Imagem da tela", supportedContentTypes: [UTType.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Ler QR de \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        let token = CompactSession.shared.begin()
        do {
            let bytes = image.data
            let items = try await Task.detached(priority: .userInitiated) {
                try ScreenDecoder.scan(data: bytes)
            }.value
            CompactSession.shared.finish(token, items: items)
        } catch {
            CompactSession.shared.finish(token, items: [],
                                         message: "Não foi possível ler a tela. Tente novamente.")
        }
        return .result(snippetIntent: QRResultSnippetIntent(token: token))
    }
}

// The system hosts this view. Its outer placement/size and dismissal are
// controlled by iOS; it is not an overlay window on the original QR.
struct QRResultSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Resultado QRNATELA"
    static let isDiscoverable = false

    @Parameter(title: "Identificador")
    var token: String

    init() {}
    init(token: String) { self.token = token }

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        return .result(view: CompactResultView(result: CompactSession.shared.result(for: token),
                                                token: token))
    }
}

struct QRChooseSnippetIntent: AppIntent {
    static let title: LocalizedStringResource = "Selecionar QR"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    @Parameter(title: "Identificador") var token: String
    @Parameter(title: "Índice") var index: Int

    init() {}
    init(token: String, index: Int) { self.token = token; self.index = index }

    @MainActor
    func perform() async throws -> some IntentResult {
        CompactSession.shared.select(token, index: index)
        return .result()
    }
}

struct QRCopySnippetIntent: AppIntent {
    static let title: LocalizedStringResource = "Copiar conteúdo QR"
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    @Parameter(title: "Identificador") var token: String
    @Parameter(title: "Índice") var index: Int

    init() {}
    init(token: String, index: Int) { self.token = token; self.index = index }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard CompactSession.shared.copy(token, index: index) else {
            throw QRActionError.expired
        }
        return .result()
    }
}

struct QROpenSnippetIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir endereço QR"
    static let isDiscoverable = false
    // The explicit tap may briefly foreground QRNATELA so the public
    // UIApplication API can request opening the HTTP(S) address.
    static let supportedModes: IntentModes = .foreground(.immediate)
    @Parameter(title: "Identificador") var token: String
    @Parameter(title: "Índice") var index: Int

    init() {}
    init(token: String, index: Int) { self.token = token; self.index = index }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = CompactSession.shared.url(token, index: index) else {
            throw QRActionError.expired
        }
        CompactSession.shared.clear()
        // Use the documented async UIApplication method so the OS determines
        // the appropriate handler (normally Safari/default browser).
        let opened = await UIApplication.shared.open(url)
        if !opened {
            throw QRActionError.couldNotOpen
        }
        return .result()
    }
}

enum QRActionError: LocalizedError {
    case couldNotOpen, expired
    var errorDescription: String? {
        switch self {
        case .couldNotOpen: return "Não foi possível abrir o endereço."
        case .expired: return "Leitura encerrada. Acione novamente."
        }
    }
}
