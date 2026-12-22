import SwiftUI
import Combine
import UIKit

struct ReaderView: View {
    @ObservedObject var reader: ScreenReader
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showingDiagnostics = false
    @State private var copied = false

    private let mint = Color(red: 0.34, green: 0.95, blue: 0.77)
    private let base = Color(red: 0.035, green: 0.055, blue: 0.085)
    private let panel = Color(red: 0.073, green: 0.105, blue: 0.15)

    var body: some View {
        ZStack {
            base.ignoresSafeArea()
            VStack(spacing: 18) {
                Button(action: changeReaderState) {
                    HStack(spacing: 11) {
                        if reader.isBusy {
                            ProgressView().tint(base)
                        } else {
                            Image(systemName: reader.isActive ? "checkmark.circle.fill" : "power")
                                .font(.system(size: 22, weight: .semibold))
                        }
                        Text(buttonTitle)
                            .font(.title3.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 70)
                    .foregroundStyle(reader.isActive ? mint : base)
                    .background(reader.isActive ? mint.opacity(0.13) : mint,
                                in: RoundedRectangle(cornerRadius: 23))
                    .overlay {
                        RoundedRectangle(cornerRadius: 23)
                            .strokeBorder(reader.isActive ? mint.opacity(0.5) : .clear, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint(reader.isActive ? "Toque para desativar" : "Toque para iniciar a leitura de tela")
                .contextMenu {
                    Button("Diagnóstico do leitor") { showingDiagnostics = true }
                }

                if let feedback = reader.actionFeedback {
                    Text(feedback)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(mint)
                        .multilineTextAlignment(.center)
                } else if reader.needsNotificationSettings || reader.isBusy {
                    Text(reader.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else if !reader.isActive && !reader.message.hasPrefix("Ative o leitor") && reader.message != "Leitor desativado." {
                    Text(reader.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(28)
            .frame(maxWidth: 420)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            reader.completePendingActionIfActive()
            await reader.refreshNotificationStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reader.completePendingActionIfActive()
                Task { await reader.refreshNotificationStatus() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reader.completePendingActionIfActive()
        }
        .sheet(isPresented: $showingDiagnostics) { diagnosticsView }
        .sheet(item: $reader.selected, onDismiss: { copied = false }) { item in
            resultView(item)
        }
    }

    private var buttonTitle: String {
        if reader.isActive { return "Desativar leitor" }
        if reader.isBusy { return "Ativando…" }
        if reader.needsNotificationSettings { return "Permitir avisos" }
        return "Ativar leitor"
    }

    private func changeReaderState() {
        reader.clearFeedback()
        if reader.isActive || reader.isBusy {
            Task { await reader.stop() }
        } else if reader.needsNotificationSettings {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } else {
            Task { await reader.begin() }
        }
    }

    private var diagnosticsView: some View {
        NavigationStack {
            List {
                Section("Sessão") {
                    LabeledContent("Estado", value: reader.phase.rawValue)
                    Text(reader.captureDiagnostic)
                    LabeledContent("Amostras recebidas", value: String(reader.receivedSamples))
                    LabeledContent("Quadros analisados", value: String(reader.analyzedFrames))
                    LabeledContent("Detecções QR", value: String(reader.detectedQRs))
                    if let last = reader.lastSampleAt {
                        LabeledContent("Última amostra") { Text(last, style: .time) }
                    }
                    LabeledContent("Avisos permitidos", value: reader.noticesEnabled ? "Sim" : "Não")
                    Text(reader.notificationDiagnostic)
                }
                Section {
                    Button("Limpar resultados desta sessão", role: .destructive) { reader.clearResults() }
                    Text("Somente contagens e estado da sessão. Nenhuma imagem é salva.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Diagnóstico")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { showingDiagnostics = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func resultView(_ item: QRFinding) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(item.isPix ? "Código Pix" : (item.url != nil ? "Link encontrado" : "Conteúdo encontrado"))
                        .font(.title.bold())
                    Text(item.content)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(panel, in: RoundedRectangle(cornerRadius: 15))
                    if let url = item.url {
                        Button { openURL(url) } label: {
                            Text("Abrir link")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(mint)
                    }
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": item.content]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                        copied = true
                    } label: {
                        Text(copied ? "Copiado" : "Copiar")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.bordered)
                    .tint(mint)
                }
                .padding(24)
            }
            .background(base.ignoresSafeArea())
            .navigationTitle("Conteúdo")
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
