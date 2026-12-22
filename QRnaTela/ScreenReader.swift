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
private final class FrameReader: NSObject, SCStreamOutput {
    private let onRead: ([String]) -> Void
    private var lastProcessed: TimeInterval = -.infinity
    init(onRead: @escaping ([String]) -> Void) { self.onRead = onRead }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastProcessed >= 0.35 else { return }
        lastProcessed = now
        autoreleasepool {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            do {
                try VNImageRequestHandler(cvPixelBuffer: image, options: [:]).perform([request])
                let contents = (request.results ?? []).compactMap(\.payloadStringValue)
                onRead(Array(Set(contents)).sorted())
            } catch {
                // A bad frame is discarded; do not log pixels or their contents.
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
    @Published private(set) var photoBusy = false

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
    private var pendingURL: URL?

    var isActive: Bool { phase == .active }
    var isBusy: Bool { phase != .idle && phase != .active }

    private override init() { super.init() }

    func refreshNotificationStatus() async {
        let settings = await center.notificationSettings()
        noticesEnabled = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
            && settings.alertSetting != .disabled
    }

    func begin() async {
        guard phase == .idle else { return }
        phase = .permission
        message = "Verificando a autorização para avisos."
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
            message = "Ative os avisos do QRNATELA em Ajustes para receber os links em outros aplicativos."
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
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.capturesAudio = false
        configuration.captureMicrophone = false

        let output = FrameReader { [weak self] codes in
            Task { @MainActor in self?.receive(codes, session: token) }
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
            message = "Leitor ativo. Você pode sair deste app e abrir qualquer outro."
        } catch {
            guard session == token, stream === newStream else { return }
            try? await newStream.stopCapture()
            stream = nil
            frameReader = nil
            closePicker()
            phase = .idle
            message = "Não foi possível iniciar a leitura. Confira a autorização de captura e tente novamente."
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
        message = "Leitor desativado. A captura foi encerrada."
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
        content.title = "QR Code encontrado"
        if let host = found.host {
            content.body = host + " · Toque para abrir o link."
            content.categoryIdentifier = "QR_LINK"
        } else {
            content.body = "Toque para conferir o conteúdo."
            content.categoryIdentifier = "QR_TEXT"
        }
        content.sound = .default
        content.userInfo = ["qrID": found.id]
        let request = UNNotificationRequest(identifier: found.id, content: content, trigger: nil)
        center.add(request, withCompletionHandler: nil)
    }

    func handleNotification(id: String, open: Bool) {
        guard let item = findings.first(where: { $0.id == id }) else {
            message = "Este resultado não está mais disponível. Faça uma nova leitura."
            return
        }
        selected = item
        if open, let url = item.url {
            pendingURL = url
            openPendingURLIfActive()
        }
    }

    func openPendingURLIfActive() {
        guard UIApplication.shared.applicationState == .active, let url = pendingURL else { return }
        pendingURL = nil
        UIApplication.shared.open(url, options: [:])
    }

    func clearResults() {
        let ids = findings.map(\.id)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        findings.removeAll()
        selected = nil
        pendingURL = nil
    }

    func scanPhoto(_ data: Data) async {
        guard !photoBusy else { return }
        photoBusy = true
        let results: [String] = await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                do {
                    try VNImageRequestHandler(data: data, options: [:]).perform([request])
                    return Array(Set((request.results ?? []).compactMap(\.payloadStringValue))).sorted()
                } catch { return [] }
            }
        }.value
        photoBusy = false
        guard !results.isEmpty else {
            message = "Nenhum QR Code legível encontrado na imagem."
            return
        }
        for raw in results.prefix(8) where !raw.isEmpty && raw.utf8.count <= 16_384 {
            add(raw, notify: false)
        }
        selected = findings.first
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
            self.message = "Captura cancelada. Nenhuma tela está sendo lida."
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            guard self.phase == .selecting else { return }
            self.closePicker()
            self.phase = .idle
            self.message = "O iOS não conseguiu abrir a seleção de tela."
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
            self.message = "A captura foi encerrada pelo iOS. Ative novamente quando precisar."
        }
    }
}
