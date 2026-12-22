import SwiftUI
import AppIntents

private let scanTeal = Color(red: 0.05, green: 0.76, blue: 0.60)
private let pillDark = Color(red: 0.035, green: 0.22, blue: 0.19)

struct QRActionPill: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(scanTeal)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .frame(height: 36)
        .background(pillDark, in: Capsule())
        .overlay(Capsule().strokeBorder(scanTeal.opacity(0.55), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.20), radius: 5, y: 2)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct ReaderView: View {
    @Environment(\.openURL) private var openURL
    @State private var setup = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("QRNATELA")
                .font(.system(size: 25, weight: .semibold))
            Text("Leia o QR Code da tela quando precisar.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                setup = true
            } label: {
                QRActionPill(title: "Configurar acesso rápido", symbol: "hand.tap")
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .sheet(isPresented: $setup) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Configure uma vez")
                        .font(.title2.bold())
                    Text("1. Em Atalhos, crie um atalho chamado QRNATELA.")
                    Text("2. Adicione Tirar Captura de Tela (ou Capturar Tela).")
                    Text("3. Adicione Ler QR da tela, do QRNATELA. Em Imagem da tela, selecione o resultado da captura anterior.")
                    Text("4. Vá a Ajustes → Acessibilidade → Toque → Tocar Atrás. Escolha Tocar Duas Vezes ou Toque Triplo e selecione QRNATELA.")
                    Text("A configuração é feita no iPhone. O app não monitora sua tela nem salva imagens na galeria.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        if let url = URL(string: "shortcuts://") { openURL(url) }
                    } label: {
                        QRActionPill(title: "Abrir Atalhos", symbol: "arrow.up.right")
                    }
                    .buttonStyle(.plain)
                    Button("Concluir") { setup = false }
                }
                .padding(26)
            }
            .presentationDragIndicator(.visible)
        }
    }
}

struct CompactResultView: View {
    let result: CompactSession.Result?
    let token: String

    var body: some View {
        VStack(spacing: 5) {
            if result?.copied == true {
                QRActionPill(title: "Copiado!", symbol: "checkmark")
            } else if let result, result.items.indices.contains(result.selected) {
                let item = result.items[result.selected]
                if let image = item.image {
                    Image(decorative: image, scale: 1, orientation: .up)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: 92, maxHeight: 92)
                        .padding(5)
                        .background(.white, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(scanTeal, lineWidth: 2))
                        .accessibilityHidden(true)
                }
                if !item.finding.isPix, item.finding.url != nil {
                    Button(intent: QROpenSnippetIntent(token: token, index: result.selected)) {
                        QRActionPill(title: "Abrir link", symbol: "arrow.up.right")
                    }
                    .buttonStyle(.plain)
                    if let host = item.finding.host {
                        Text(host)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                } else {
                    Button(intent: QRCopySnippetIntent(token: token, index: result.selected)) {
                        QRActionPill(title: item.actionTitle, symbol: item.symbol)
                    }
                    .buttonStyle(.plain)
                }
                if result.items.count > 1 {
                    HStack(spacing: 12) {
                        Button(intent: QRChooseSnippetIntent(token: token, index: (result.selected + result.items.count - 1) % result.items.count)) {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel("QR anterior")
                        Text("\(result.selected + 1) / \(result.items.count)")
                            .font(.caption2)
                        Button(intent: QRChooseSnippetIntent(token: token, index: (result.selected + 1) % result.items.count)) {
                            Image(systemName: "chevron.right")
                        }
                        .accessibilityLabel("Próximo QR")
                    }
                    .font(.caption)
                }
            } else if let result {
                Text(result.message ?? "Nenhum QR Code encontrado.").font(.subheadline)
            } else {
                Text("Leitura encerrada. Acione novamente.").font(.footnote)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
    }
}
