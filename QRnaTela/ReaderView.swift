import SwiftUI
import PhotosUI
import UIKit

// Visual identity: QRNATELA. The background capture service remains independent.
struct ReaderView: View {
    @ObservedObject var reader: ScreenReader
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var photo: PhotosPickerItem?
    @State private var copied = false
    @State private var photoError = false

    private let mint = Color(red: 0.34, green: 0.95, blue: 0.77)
    private let base = Color(red: 0.035, green: 0.055, blue: 0.085)
    private let panel = Color(red: 0.073, green: 0.105, blue: 0.15)
    private let subdued = Color(red: 0.65, green: 0.70, blue: 0.76)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                readerCard
                if !reader.noticesEnabled {
                    notificationSettings
                }
                photoButton
                recentResults
                privacyNote
            }
            .padding(.horizontal, 23)
            .padding(.top, 14)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(base.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            reader.openPendingURLIfActive()
            await reader.refreshNotificationStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reader.openPendingURLIfActive()
                Task { await reader.refreshNotificationStatus() }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await reader.scanPhoto(data)
                } else {
                    photoError = true
                }
                photo = nil
            }
        }
        .alert("Não foi possível abrir a imagem", isPresented: $photoError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Escolha outra captura de tela.")
        }
        .sheet(item: $reader.selected, onDismiss: { copied = false }) { item in
            resultSheet(item)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 39, height: 39)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)

            (Text("QR").foregroundColor(mint) + Text("NATELA").foregroundColor(.white))
                .font(.title2.weight(.heavy))
                .tracking(-0.7)
                .accessibilityLabel("QRNATELA")

            Spacer()

            Button(action: showSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 46, height: 46)
                    .foregroundStyle(.white)
                    .background(panel, in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.09), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ajustes do aplicativo")
        }
    }

    private var readerCard: some View {
        VStack(spacing: 20) {
            HStack {
                Label("Leitura automática", systemImage: "viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(subdued)
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(reader.isActive ? mint : .gray)
                        .frame(width: 7, height: 7)
                    Text(reader.isActive ? "ATIVO" : (reader.isBusy ? "AGUARDE" : "INATIVO"))
                        .font(.caption.weight(.semibold))
                        .tracking(0.7)
                }
                .foregroundStyle(reader.isActive ? mint : subdued)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(reader.isActive ? mint.opacity(0.13) : .white.opacity(0.06), in: Capsule())
            }

            ZStack {
                RoundedRectangle(cornerRadius: 50)
                    .fill(reader.isActive ? mint.opacity(0.055) : .white.opacity(0.025))
                    .frame(width: 185, height: 185)
                RoundedRectangle(cornerRadius: 42)
                    .strokeBorder(reader.isActive ? mint.opacity(0.28) : .white.opacity(0.075), lineWidth: 1)
                    .frame(width: 156, height: 156)
                RoundedRectangle(cornerRadius: 34)
                    .fill(base)
                    .frame(width: 128, height: 128)
                Image("BrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 30))
                    .accessibilityHidden(true)
            }
            .padding(.top, 9)

            VStack(spacing: 9) {
                Text(reader.isActive ? "Leitor ativo" : (reader.isBusy ? "Preparando leitor…" : "QR Code na tela?"))
                    .font(.largeTitle.weight(.bold))
                    .tracking(-1)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)

                Text(reader.phase == .idle && reader.message.hasPrefix("Ative o leitor")
                     ? "Ative uma vez. Continue usando o iPhone normalmente."
                     : reader.message)
                    .font(.subheadline)
                    .foregroundStyle(subdued)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                Task {
                    if reader.isActive {
                        await reader.stop()
                    } else {
                        await reader.begin()
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    if reader.isBusy {
                        ProgressView().tint(base)
                    } else {
                        Image(systemName: reader.isActive ? "stop.fill" : "power")
                            .font(.body.weight(.semibold))
                    }
                    Text(reader.isActive ? "Desativar leitor" : "Ativar leitor")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 57)
                .foregroundStyle(reader.isActive ? mint : base)
                .background(reader.isActive ? mint.opacity(0.11) : mint, in: RoundedRectangle(cornerRadius: 17))
                .overlay {
                    RoundedRectangle(cornerRadius: 17)
                        .strokeBorder(reader.isActive ? mint.opacity(0.42) : .clear, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .disabled(reader.isBusy)
            .opacity(reader.isBusy ? 0.65 : 1)

            if reader.phase == .selecting || reader.phase == .starting {
                Button("Cancelar") { Task { await reader.stop() } }
                    .foregroundStyle(subdued)
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
        }
        .padding(20)
        .background(
            LinearGradient(colors: [Color(red: 0.094, green: 0.14, blue: 0.19), panel],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 30)
        )
        .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.09), lineWidth: 1) }
    }

    private var notificationSettings: some View {
        Button(action: showSettings) {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: "bell.badge")
                    .foregroundStyle(mint)
                    .font(.body.weight(.medium))
                Text("Permita notificações para receber os links sem abrir o app.")
                    .font(.subheadline)
                    .foregroundStyle(subdued)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Ajustes")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(mint)
            }
            .padding(15)
            .background(panel, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var photoButton: some View {
        PhotosPicker(selection: $photo, matching: .images) {
            HStack(spacing: 13) {
                Image(systemName: "photo.on.rectangle")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(mint)
                    .frame(width: 44, height: 44)
                    .background(mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 4) {
                    Text(reader.photoBusy ? "Analisando imagem…" : "Ler imagem")
                        .foregroundStyle(.white)
                        .font(.headline)
                    Text("Escolha um print da tela")
                        .foregroundStyle(subdued)
                        .font(.subheadline)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(subdued)
            }
            .padding(15)
            .background(panel, in: RoundedRectangle(cornerRadius: 19))
            .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.07), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(reader.photoBusy)
    }

    private var recentResults: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Nesta sessão")
                    .font(.title3.weight(.semibold))
                    .tracking(-0.4)
                Spacer()
                if !reader.findings.isEmpty {
                    Button("Limpar") { reader.clearResults() }
                        .foregroundStyle(mint)
                        .font(.subheadline.weight(.medium))
                }
            }

            if reader.findings.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "tray")
                        .foregroundStyle(subdued)
                        .font(.title3)
                    Text("Nenhum QR Code encontrado.")
                        .font(.subheadline)
                        .foregroundStyle(subdued)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(panel.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
            } else {
                ForEach(reader.findings) { item in
                    Button {
                        copied = false
                        reader.selected = item
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.url != nil ? "link" : "doc.text")
                                .font(.body.weight(.medium))
                                .foregroundStyle(mint)
                                .frame(width: 42, height: 42)
                                .background(mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.host ?? (item.isPix ? "Código Pix" : "Conteúdo QR"))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                Text(item.date, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(subdued)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(subdued)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 15))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(mint)
                .accessibilityHidden(true)
            Text("Leitura no seu iPhone. Nenhuma imagem da tela é gravada ou enviada.")
                .foregroundStyle(subdued)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .padding(.horizontal, 3)
    }

    private func showSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private func resultSheet(_ item: QRFinding) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(mint)
                        .accessibilityHidden(true)
                    Text(item.url != nil ? "Link encontrado" : (item.isPix ? "Código Pix" : "QR Code encontrado"))
                        .font(.largeTitle.weight(.bold))
                        .tracking(-0.8)
                    VStack(alignment: .leading, spacing: 10) {
                        if let host = item.host {
                            Label(host, systemImage: "globe")
                                .font(.headline)
                                .foregroundStyle(mint)
                        }
                        Text(item.content)
                            .font(.body)
                            .textSelection(.enabled)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(18)
                    .background(panel, in: RoundedRectangle(cornerRadius: 18))

                    if let url = item.url {
                        Text("Confira o endereço antes de abrir.")
                            .font(.subheadline)
                            .foregroundStyle(subdued)
                        Button { openURL(url) } label: {
                            Label("Abrir link", systemImage: "safari")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .foregroundStyle(base)
                                .background(mint, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": item.content]],
                                                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                        copied = true
                    } label: {
                        Label(copied ? "Copiado" : "Copiar conteúdo", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(.white)
                            .background(panel, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
            }
            .background(base.ignoresSafeArea())
            .navigationTitle("Resultado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { reader.selected = nil }.foregroundStyle(mint)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
