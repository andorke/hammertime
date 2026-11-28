import AppKit
import Foundation
import UserNotifications

@MainActor
final class AgentNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    var onSelectTerminal: ((UUID, UUID) -> Void)?

    private var isConfigured = false

    private static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func activateIfSupported() {
        guard Self.isBundledApp, !isConfigured else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Self.requestAuthorization()
    }

    private nonisolated static func requestAuthorization() {
        Task.detached {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    func post(
        title: String,
        body: String?,
        workspaceID: UUID?,
        tabID: UUID?
    ) {
        guard Self.isBundledApp else { return }
        activateIfSupported()

        let content = UNMutableNotificationContent()
        content.title = title
        if let body, !body.isEmpty {
            content.body = body
        }
        content.sound = .default

        var userInfo: [AnyHashable: Any] = [:]
        if let workspaceID {
            userInfo["workspace_id"] = workspaceID.uuidString
        }
        if let tabID {
            userInfo["tab_id"] = tabID.uuidString
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(
            identifier: "phasm-agent-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let workspaceID = (userInfo["workspace_id"] as? String).flatMap(UUID.init(uuidString:))
        let tabID = (userInfo["tab_id"] as? String).flatMap(UUID.init(uuidString:))

        Task { @MainActor [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            if let workspaceID, let tabID {
                self?.onSelectTerminal?(workspaceID, tabID)
            }
        }
        completionHandler()
    }
}
