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
            } else if model.items.count > 1 {
                Text("Escolha o QR Code")
                    .font(.subheadline.weight(.semibold))
                    .padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.items.indices, id: \.self) { index in
                            multipleCodeRow(model.items[index], index: index)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 300)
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

    // Each code has its own preview and explicit action. Selecting one
    // never copies or opens any of the other QR codes.
    private func multipleCodeRow(_ item: CompactCode, index: Int) -> some View {
        let isLink = !item.finding.isPix && item.finding.url != nil
        let type = item.finding.isPix ? "PIX" : (isLink ? "Link" : "Texto")
        return HStack(spacing: 12) {
            if let image = item.image {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 58, height: 58)
                    .padding(5)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent, lineWidth: 1.5))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 30))
                    .foregroundStyle(dark)
                    .frame(width: 68, height: 68)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("\(type) \(index + 1)")
                        .font(.caption.weight(.semibold))
                    if let page = item.pageNumber {
                        Text("· pág. \(page)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if isLink, let host = item.finding.host {
                    Text(host)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button {
                    model.select(index)
                    if isLink { open() } else { copy() }
                } label: {
                    pill(item.actionTitle, symbol: item.symbol)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.actionTitle), QR Code \(index + 1)")
                if isLink {
                    Button("Copiar link") {
                        model.select(index)
                        copy()
                    }
                    .font(.caption2.weight(.medium))
                    .tint(Color(red: 0.03, green: 0.45, blue: 0.36))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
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
