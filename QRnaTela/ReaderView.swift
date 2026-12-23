import SwiftUI

struct ReaderView: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 76, height: 76)
                .accessibilityHidden(true)
            Text("QRNATELA").font(.title2.weight(.semibold))
            Text("Abra a foto ou PDF com QR Code no WhatsApp.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label("Compartilhar", systemImage: "square.and.arrow.up")
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                Label("QRNATELA", systemImage: "qrcode.viewfinder")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(red: 0.035, green: 0.49, blue: 0.40))
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            Text("Escolha QRNATELA entre os apps de compartilhamento. Não é preciso salvar em Fotos.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            HStack(spacing: 20) {
                if let privacy = URL(string: "https://contatoesquinachoperia-glitch.github.io/qrnatela-app/privacy.html") {
                    Link("Privacidade", destination: privacy)
                }
                if let support = URL(string: "https://contatoesquinachoperia-glitch.github.io/qrnatela-app/") {
                    Link("Suporte", destination: support)
                }
            }
            .font(.footnote)
            .tint(Color(red: 0.035, green: 0.49, blue: 0.40))
            .padding(.bottom, 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
