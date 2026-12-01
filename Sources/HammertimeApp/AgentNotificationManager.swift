import AppKit
import Foundation
import UserNotifications

@MainActor
final class AgentNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    var onSelectTerminal: ((UUID, UUID) -> Void)?

    private var isConfigured = false
    private var authorizationTask: Task<Bool, Never>?

    private static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func activateIfSupported() {
        guard Self.isBundledApp, !isConfigured else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        _ = ensureAuthorizationTask()
    }

    private func ensureAuthorizationTask() -> Task<Bool, Never> {
        if let existing = authorizationTask {
            return existing
        }
        let task = Task.detached { () -> Bool in
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }
        authorizationTask = task
        return task
    }

    func post(
        title: String,
        body: String?,
        workspaceID: UUID?,
        tabID: UUID?
    ) {
        guard Self.isBundledApp else { return }
        activateIfSupported()

        let authTask = ensureAuthorizationTask()
        let identifier = "hammertime-agent-\(UUID().uuidString)"
        let workspaceIDString = workspaceID?.uuidString
        let tabIDString = tabID?.uuidString

        Task { @MainActor in
            let granted = await authTask.value
            guard granted else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            if let body, !body.isEmpty {
                content.body = body
            }
            content.sound = .default

            var userInfo: [AnyHashable: Any] = [:]
            if let workspaceIDString {
                userInfo["workspace_id"] = workspaceIDString
            }
            if let tabIDString {
                userInfo["tab_id"] = tabIDString
            }
            content.userInfo = userInfo

            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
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

        let finish = SendableCompletion(completionHandler)
        Task { @MainActor [weak self] in
            defer { finish.call() }
            NSApp.activate(ignoringOtherApps: true)
            if let workspaceID, let tabID {
                self?.onSelectTerminal?(workspaceID, tabID)
            }
        }
    }
}

private final class SendableCompletion: @unchecked Sendable {
    let call: () -> Void
    init(_ call: @escaping () -> Void) {
        self.call = call
    }
}
