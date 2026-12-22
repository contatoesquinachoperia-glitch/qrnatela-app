import Foundation
import Combine
import ScreenCaptureKit
import Vision
import CoreMedia
import CoreVideo
import UIKit
import UserNotifications

// No network, recording, camera, microphone, image files, or frame storage.
// Only the serial capture queue sees a frame; it is discarded after Vision returns.
private enum FrameReport: Sendable {
    case decoded([String])
    case missingImage
    case visionFailed
}

private final class FrameReader: NSObject, SCStreamOutput {
    private let onRead: (FrameReport) -> Void
    private var lastProcessed: TimeInterval = -.infinity
    init(onRead: @escaping (FrameReport) -> Void) { self.onRead = onRead }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProcessed >= 0.5 else { return }
        lastProcessed = now
        guard CMSampleBufferIsValid(sampleBuffer),
              let image = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            onRead(.missingImage)
            return
        }
        autoreleasepool {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            do {
                try VNImageRequestHandler(cvPixelBuffer: image, options: [:]).perform([request])
                let contents = (request.results ?? []).compactMap(\.payloadStringValue)
                onRead(.decoded(Array(Set(contents)).sorted()))
            } catch {
                onRead(.visionFailed)
            }
        }
    }
}

@MainActor
final class ScreenReader: NSObject, ObservableObject {
    static let shared = ScreenReader()

    enum Phase: String {
        case idle, permission, selecting, starting, active, stopping
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = "Ative o leitor uma vez e continue usando o iPhone normalmente."
    @Published private(set) var findings: [QRFinding] = []
    @Published var selected: QRFinding?
    @Published private(set) var noticesEnabled = false
    @Published private(set) var needsNotificationSettings = false
    @Published private(set) var actionFeedback: String?
    @Published private(set) var receivedSamples = 0
    @Published private(set) var analyzedFrames = 0
    @Published private(set) var detectedQRs = 0
    @Published private(set) var lastSampleAt: Date?
    @Published private(set) var captureDiagnostic = "Nenhuma sessão iniciada."
    @Published private(set) var notificationDiagnostic = "Nenhum aviso solicitado."

    enum NoticeAction { case primary, open, copy, review }
    private enum PendingAction { case open(URL), copy(String, isPix: Bool) }

    private let picker = SCContentSharingPicker.shared
    private let frameQueue = DispatchQueue(label: "br.com.qrnatela.frames", qos: .utility)
    private var stream: SCStream?
    private var frameReader: FrameReader?
    private var pickerObserving = false
    private var session = UUID()
    private var visibleCodes: Set<String> = []
    private var missingFrames: [String: Int] = [:]
    private var lastAlert: [String: TimeInterval] = [:]
    private let center = UNUserNotificationCenter.current()
    private var pendingAction: PendingAction?

    var isActive: Bool { phase == .active }
    var isBusy: Bool { phase != .idle && phase != .active }

    private override init() { super.init() }

    func refreshNotificationStatus() async {
        let settings = await center.notificationSettings()
        noticesEnabled = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
            && settings.alertSetting != .disabled
        if noticesEnabled { needsNotificationSettings = false }
    }

    func begin() async {
        guard phase == .idle else { return }
        phase = .permission
        actionFeedback = nil
        message = "Verificando a autorização para avisos."
        captureDiagnostic = "Solicitando autorização."
        let token = UUID()
        session = token
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            await refreshNotificationStatus()
        } catch {
            noticesEnabled = false
        }
        guard session == token, phase == .permission else { return }
        guard noticesEnabled else {
            phase = .idle
            needsNotificationSettings = true
            message = "Permita os avisos nos Ajustes do iPhone para utilizar o leitor."
            captureDiagnostic = "Notificações não autorizadas."
            return
        }
        // Only the system picker can authorize a screen capture. No microphone or camera.
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        configuration.showsCameraControl = false
        picker.defaultConfiguration = configuration
        if !pickerObserving {
            picker.add(self)
            pickerObserving = true
        }
        picker.isActive = true
        phase = .selecting
        captureDiagnostic = "Aguardando o seletor de tela inteira do iOS."
        message = "Autorize a captura da tela inteira no painel do iOS."
        picker.present()
    }

    private func closePicker() {
        picker.isActive = false
        if pickerObserving {
            picker.remove(self)
            pickerObserving = false
        }
    }

    private func start(filter: SCContentFilter) async {
        guard phase == .selecting, stream == nil else { return }
        phase = .starting
        message = "Preparando a leitura local da tela…"
        receivedSamples = 0
        analyzedFrames = 0
        detectedQRs = 0
        lastSampleAt = nil
        captureDiagnostic = "Filtro autorizado. Iniciando a captura."
        notificationDiagnostic = "Nenhum aviso solicitado."
        let token = session
        // The selected system filter is the authority; never construct or bypass it.
        let configuration = SCStreamConfiguration()
        let rect = filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        let nativeW = max(1, rect.width * scale)
        let nativeH = max(1, rect.height * scale)
        let reduction = min(1, 1920 / max(nativeW, nativeH))
        configuration.width = max(2, Int(nativeW * reduction) / 2 * 2)
        configuration.height = max(2, Int(nativeH * reduction) / 2 * 2)
        configuration.capturesAudio = false

        let output = FrameReader { [weak self] report in
            Task { @MainActor in self?.receiveReport(report, session: token) }
        }
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
        stream = newStream
        frameReader = output
        visibleCodes.removeAll()
        missingFrames.removeAll()
        lastAlert.removeAll()

        do {
            try newStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: frameQueue)
            try await newStream.startCapture()
            guard session == token, stream === newStream, phase == .starting else {
                try? await newStream.stopCapture()
                return
            }
            phase = .active
            if receivedSamples == 0 { captureDiagnostic = "Sessão iniciada. Aguardando o primeiro quadro." }
            message = "Leitor ativo. Continue usando o iPhone normalmente."
        } catch {
            guard session == token, stream === newStream else { return }
            try? await newStream.stopCapture()
            stream = nil
            frameReader = nil
            closePicker()
            phase = .idle
            message = "Não foi possível iniciar a leitura. Tente novamente."
            let failure = error as NSError
            captureDiagnostic = "Falha ao iniciar: \(failure.domain) / \(failure.code)."
        }
    }

    func stop() async {
        guard phase != .idle && phase != .stopping else { return }
        // Invalidate callbacks immediately, even if the system takes time to stop.
        session = UUID()
        phase = .stopping
        message = "Encerrando a leitura…"
        let old = stream
        let oldOutput = frameReader
        stream = nil
        frameReader = nil
        if let old {
            try? await old.stopCapture()
            if let oldOutput { try? old.removeStreamOutput(oldOutput, type: .screen) }
        }
        closePicker()
        visibleCodes.removeAll()
        missingFrames.removeAll()
        lastAlert.removeAll()
        phase = .idle
        message = "Leitor desativado."
        captureDiagnostic = "Sessão encerrada pelo usuário."
    }

    private func receiveReport(_ report: FrameReport, session token: UUID) {
        guard session == token, phase == .active || phase == .starting else { return }
        receivedSamples += 1
        lastSampleAt = .now
        switch report {
        case .decoded(let codes):
            analyzedFrames += 1
            detectedQRs += codes.count
            captureDiagnostic = "Quadros recebidos e analisados."
            receive(codes, session: token)
        case .missingImage:
            captureDiagnostic = "Amostra sem imagem disponível."
        case .visionFailed:
            captureDiagnostic = "Falha ao analisar um quadro."
        }
    }

    private func receive(_ codes: [String], session token: UUID) {
        guard session == token, phase == .active || phase == .starting else { return }
        let now = Date().timeIntervalSinceReferenceDate
        // A static screen may emit no frames. Preserve visibility until several
        // actual frames omit the code, rather than expiring it on a wall clock.
        let detected = Set(codes.prefix(8).filter { !$0.isEmpty && $0.utf8.count <= 16_384 })
        for raw in visibleCodes.subtracting(detected) {
            let misses = (missingFrames[raw] ?? 0) + 1
            if misses >= 3 {
                visibleCodes.remove(raw)
                missingFrames.removeValue(forKey: raw)
            } else {
                missingFrames[raw] = misses
            }
        }
        lastAlert = lastAlert.filter { now - $0.value < 120 }
        for raw in detected.sorted() {
            missingFrames.removeValue(forKey: raw)
            let wasVisible = visibleCodes.contains(raw)
            let recentlyAlerted = lastAlert[raw].map { now - $0 < 30 } ?? false
            visibleCodes.insert(raw)
            guard !wasVisible, !recentlyAlerted else { continue }
            lastAlert[raw] = now
            add(raw, notify: true)
        }
    }

    private func add(_ raw: String, notify: Bool) {
        let found = QRFinding(content: raw)
        findings.insert(found, at: 0)
        if findings.count > 20 {
            let expired = findings.removeLast()
            center.removeDeliveredNotifications(withIdentifiers: [expired.id])
            center.removePendingNotificationRequests(withIdentifiers: [expired.id])
        }
        guard notify else { return }
        // No raw QR or query tokens go into persistent notification metadata.
        // URLs are previewed by host only. Full content is ephemeral, in app memory.
        let content = UNMutableNotificationContent()
        if let host = found.host {
            content.title = "QR Code encontrado"
            content.body = host + " · Toque para abrir"
            content.categoryIdentifier = "QR_LINK"
        } else if found.isPix {
            content.title = "Pix encontrado"
            content.body = "Toque para copiar o código de pagamento."
            content.categoryIdentifier = "QR_PIX"
        } else {
            content.title = "QR Code encontrado"
            content.body = "Toque para copiar o conteúdo."
            content.categoryIdentifier = "QR_TEXT"
        }
        content.sound = .default
        content.userInfo = ["qrID": found.id]
        let request = UNNotificationRequest(identifier: found.id, content: content, trigger: nil)
        let token = session
        center.add(request) { [weak self] error in
            Task { @MainActor in
                guard let self, self.session == token else { return }
                if let error {
                    let failure = error as NSError
                    self.notificationDiagnostic = "Falha no aviso: \(failure.domain) / \(failure.code)."
                } else {
                    self.notificationDiagnostic = "Aviso encaminhado ao iOS."
                }
            }
        }
    }

    func handleNotification(id: String, action: NoticeAction) {
        guard let item = findings.first(where: { $0.id == id }) else {
            actionFeedback = "Este resultado expirou. Faça uma nova leitura."
            return
        }
        switch action {
        case .review:
            selected = item
            return
        case .primary:
            if let url = item.url {
                pendingAction = .open(url)
            } else {
                pendingAction = .copy(item.content, isPix: item.isPix)
            }
        case .open:
            guard let url = item.url else { return }
            pendingAction = .open(url)
        case .copy:
            pendingAction = .copy(item.content, isPix: item.isPix)
        }
        selected = nil
        completePendingActionIfActive()
    }

    func completePendingActionIfActive() {
        guard UIApplication.shared.applicationState == .active, let action = pendingAction else { return }
        pendingAction = nil
        switch action {
        case .open(let url):
            actionFeedback = nil
            UIApplication.shared.open(url, options: [:])
        case .copy(let content, let isPix):
            UIPasteboard.general.setItems([["public.utf8-plain-text": content]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
            actionFeedback = isPix ? "Código Pix copiado. Confira o pagamento no seu banco." : "Conteúdo copiado."
        }
    }

    func clearFeedback() { actionFeedback = nil }

    func clearResults() {
        let ids = findings.map(\.id)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        findings.removeAll()
        selected = nil
        pendingAction = nil
        actionFeedback = nil
    }
}

extension ScreenReader: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                          didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            // Ignore changes after cancellation. A new session is always explicit.
            guard self.phase == .selecting else { return }
            await self.start(filter: filter)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            guard self.phase == .selecting else { return }
            self.closePicker()
            self.phase = .idle
            self.message = "Captura cancelada."
            self.captureDiagnostic = "Autorização cancelada pelo usuário."
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            guard self.phase == .selecting else { return }
            self.closePicker()
            self.phase = .idle
            self.message = "O iOS não conseguiu abrir a seleção de tela."
            let failure = error as NSError
            self.captureDiagnostic = "Falha do seletor: \(failure.domain) / \(failure.code)."
        }
    }
}

extension ScreenReader: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.session = UUID()
            self.stream = nil
            self.frameReader = nil
            self.closePicker()
            self.visibleCodes.removeAll()
            self.missingFrames.removeAll()
            self.lastAlert.removeAll()
            self.phase = .idle
            self.message = "A captura foi encerrada pelo iOS. Ative novamente."
            let failure = error as NSError
            self.captureDiagnostic = "Captura encerrada: \(failure.domain) / \(failure.code)."
        }
    }
}
