import SwiftUI
import UIKit
import UserNotifications

@main
struct QRnaTelaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var reader = ScreenReader.shared

    var body: some Scene {
        WindowGroup {
            ReaderView(reader: reader)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let open = UNNotificationAction(identifier: "OPEN_URL", title: "Abrir link",
                                        options: [.foreground, .authenticationRequired])
        let copy = UNNotificationAction(identifier: "COPY_QR", title: "Copiar",
                                        options: [.foreground, .authenticationRequired])
        let copyPix = UNNotificationAction(identifier: "COPY_QR", title: "Copiar Pix",
                                           options: [.foreground, .authenticationRequired])
        let review = UNNotificationAction(identifier: "REVIEW_QR", title: "Ver conteúdo",
                                          options: [.foreground, .authenticationRequired])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "QR_LINK", actions: [open, review],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: "QR_PIX", actions: [copyPix, review],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: "QR_TEXT", actions: [copy, review],
                                   intentIdentifiers: [], options: [])
        ])
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["qrID"] as? String
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completionHandler() }
            guard let id, action != UNNotificationDismissActionIdentifier else { return }
            let intent: ScreenReader.NoticeAction
            switch action {
            case "OPEN_URL": intent = .open
            case "COPY_QR": intent = .copy
            case "REVIEW_QR": intent = .review
            default: intent = .primary
            }
            ScreenReader.shared.handleNotification(id: id, action: intent)
        }
    }
}
