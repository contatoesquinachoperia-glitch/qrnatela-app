import SwiftUI

private let accent = Color(red: 0.05, green: 0.76, blue: 0.60)
private let dark = Color(red: 0.035, green: 0.22, blue: 0.19)

struct ActionReaderView: View {
    @ObservedObject var model: ActionReaderModel
    let close: () -> Void
    let copy: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fechar")
            }
            Spacer(minLength: 8)
            if model.loading {
                ProgressView()
                    .accessibilityLabel("Lendo QR Code")
            } else if model.copied {
                pill("Copiado!", symbol: "checkmark")
            } else if let item = model.selectedCode {
                VStack(spacing: 8) {
                    if let image = item.image {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(width: 106, height: 106)
                            .padding(6)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent, lineWidth: 2))
                            .accessibilityHidden(true)
                    }
                    if item.image == nil, item.finding.isPix {
                        Text("PIX Copia e Cola")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    if !item.finding.isPix, item.finding.url != nil {
                        if let host = item.finding.host {
                            Text(host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                        Button(action: open) { pill("Abrir link", symbol: "arrow.up.right") }
                            .buttonStyle(.plain)
                        Button("Copiar link", action: copy)
                            .font(.footnote.weight(.medium))
                            .tint(Color(red: 0.03, green: 0.45, blue: 0.36))
                    } else {
                        Button(action: copy) { pill(item.actionTitle, symbol: "doc.on.doc") }
                            .buttonStyle(.plain)
                    }
                    if model.items.count > 1 {
                        HStack(spacing: 14) {
                            Button { model.move(-1) } label: { Image(systemName: "chevron.left").padding(7) }
                                .accessibilityLabel("QR anterior")
                            Text("\(model.selected + 1) / \(model.items.count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Button { model.move(1) } label: { Image(systemName: "chevron.right").padding(7) }
                                .accessibilityLabel("Próximo QR")
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                    }
                }
                .padding(.horizontal, 20)
            } else {
                VStack(spacing: 8) {
                    Text(model.message ?? "Nenhum QR Code encontrado.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let diagnostic = model.diagnostic {
                        Text(diagnostic)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(20)
            }
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .privacySensitive()
    }

    private func pill(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(accent)
            Text(title)
                .foregroundStyle(.white)
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(dark, in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.65), lineWidth: 0.8))
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
