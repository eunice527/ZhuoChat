import Combine
import Foundation
import UIKit
import UserNotifications

@MainActor
final class PushNotificationCoordinator: ObservableObject {
    static let shared = PushNotificationCoordinator()

    enum Status: Equatable {
        case off, checking, waitingForApple, registering, unregistering, denied
        case registered(quiet: Bool)
        case failed(String)
    }

    private static let enabledKey = "pushNotificationsEnabled"
    private static let pendingKey = "pushRegistrationMayExist"

    // The toggle records intent. Only an acknowledgement from this connection
    // for the current APNs token can put the UI in the registered state.
    @Published private(set) var isEnabled: Bool
    @Published private(set) var status: Status
    @Published private(set) var permissionDenied = false
    @Published var pendingConversationID: String?

    private weak var store: ChatStore?
    private var deviceToken: String?
    private var appleRegistered = false
    private var tokenTimeout: Task<Void, Never>?
    private var registeredConnection: UInt64?
    private var updating = false
    private var needsUpdate = false
    private var requestPermission = false

    private init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isEnabled = enabled
        status = enabled ? .checking : .off
    }

    // Remember an outstanding removal across launches, never the device token.
    private var mayBeRegistered: Bool {
        get { UserDefaults.standard.bool(forKey: Self.pendingKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.pendingKey) }
    }

    private static var environment: String? {
        switch Bundle.main.object(forInfoDictionaryKey: "ZhuoAPNsEnvironment") as? String {
        case "development": return "sandbox"
        case "production": return "production"
        default: return nil
        }
    }

    func setEnabled(_ enabled: Bool, using store: ChatStore) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if !enabled {
            stopAppleRegistration()
            permissionDenied = false
        }
        status = enabled ? .checking : (mayBeRegistered ? .unregistering : .off)
        refresh(using: store, askPermission: enabled)
    }

    // Serialize writes even if a toggle, app activation or token change arrives
    // during a POST. Do not make chat polling wait for notification setup.
    func refresh(using store: ChatStore, askPermission: Bool = false) {
        self.store = store
        if askPermission { requestPermission = true }
        needsUpdate = true
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            while needsUpdate {
                needsUpdate = false
                let ask = requestPermission
                requestPermission = false
                await update(using: store, askPermission: ask)
            }
        }
    }

    private func update(using store: ChatStore, askPermission: Bool) async {
        var allowed = false
        var quiet = false
        if isEnabled {
            let center = UNUserNotificationCenter.current()
            var settings = await center.notificationSettings()
            guard isEnabled else { return }
            if settings.authorizationStatus == .notDetermined && askPermission {
                do {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                    settings = await center.notificationSettings()
                } catch {
                    if isEnabled { status = .failed("无法请求通知权限，请稍后重试。") }
                    return
                }
                guard isEnabled else { return }
            }
            let auth = settings.authorizationStatus
            permissionDenied = auth == .denied
            allowed = auth == .authorized || auth == .provisional || auth == .ephemeral
            quiet = auth == .provisional || settings.alertSetting == .disabled
        }

        let inactive: Status = !isEnabled ? .off : (permissionDenied ? .denied : .failed("请允许琢发送通知。"))
        if !allowed && !mayBeRegistered {
            stopAppleRegistration()
            deviceToken = nil
            status = inactive
            return
        }
        guard store.configured else {
            if !allowed { stopAppleRegistration() }
            status = .failed("请先保存电脑地址和连接凭证。")
            return
        }
        guard let environment = Self.environment else {
            status = .failed("安装包缺少推送环境设置。")
            return
        }
        guard let token = deviceToken, !allowed || appleRegistered else {
            requestDeviceToken()
            return
        }
        let version = store.pushConnectionVersion
        if allowed && registeredConnection == version {
            status = .registered(quiet: quiet)
            return
        }
        if !allowed { stopAppleRegistration() }
        status = allowed ? .registering : .unregistering
        let wasRegistered = mayBeRegistered
        // A lost response does not prove that the server failed to save the token.
        if allowed { mayBeRegistered = true }
        let enabled = isEnabled
        do {
            try await store.syncPushNotifications(deviceToken: token, environment: environment, enabled: allowed)
            guard store.pushConnectionVersion == version, deviceToken == token else { return }
            mayBeRegistered = allowed
            guard enabled == isEnabled else { return }
            if allowed && appleRegistered {
                registeredConnection = version
                status = .registered(quiet: quiet)
            } else if !allowed {
                deviceToken = nil
                status = inactive
            }
        } catch {
            guard store.pushConnectionVersion == version, deviceToken == token else { return }
            let api = error as? APIError
            if allowed && !wasRegistered, let code = api?.statusCode,
               [400, 401, 403, 404, 405, 409, 503].contains(code) {
                mayBeRegistered = false
            }
            guard enabled == isEnabled else { return }
            switch api?.statusCode {
            case 503 where allowed:
                status = .failed("电脑端尚未配置推送或签名不可用，请配置后重试。")
            case 409 where allowed:
                status = .failed("电脑端与安装包的推送环境不一致。")
            case 404, 405:
                status = .failed("电脑端暂不支持消息通知，请更新后重试。")
            default:
                let reason = api?.message ?? "请检查网络连接后重试。"
                status = .failed((allowed ? "通知注册失败。" : "本机已停用，电脑端注销失败。") + reason)
            }
        }
    }

    private func requestDeviceToken() {
        guard tokenTimeout == nil else { return }
        status = .waitingForApple
        tokenTimeout = Task {
            do { try await Task.sleep(for: .seconds(20)) }
            catch { return }
            didFailToRegister(reason: "向 Apple 注册超时，请检查网络后重试。")
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    private func stopAppleRegistration() {
        if appleRegistered || tokenTimeout != nil || UIApplication.shared.isRegisteredForRemoteNotifications {
            UIApplication.shared.unregisterForRemoteNotifications()
        }
        tokenTimeout?.cancel()
        tokenTimeout = nil
        appleRegistered = false
        registeredConnection = nil
    }

    func didRegister(deviceToken data: Data) {
        guard !data.isEmpty else { didFailToRegister(reason: "Apple 未返回设备令牌，请重试。"); return }
        guard isEnabled || mayBeRegistered else { stopAppleRegistration(); return }
        let token = data.map { String(format: "%02x", $0) }.joined()
        tokenTimeout?.cancel()
        tokenTimeout = nil
        guard !appleRegistered || deviceToken != token else { return }
        deviceToken = token
        appleRegistered = true
        registeredConnection = nil
        if let store { refresh(using: store) }
    }

    func didFailToRegister(reason: String) {
        guard tokenTimeout != nil else { return }
        tokenTimeout?.cancel()
        tokenTimeout = nil
        status = .failed(reason)
    }
}

final class ZhuoAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotificationCoordinator.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        let code = (error as NSError).code
        PushNotificationCoordinator.shared.didFailToRegister(
            reason: "Apple 注册失败（\(code)），请检查网络或安装包的推送权限后重试。"
        )
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The foreground chat already receives the message via its normal stream.
        []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = response.notification.request.content.userInfo["conversation_id"] as? String,
              !id.isEmpty else { return }
        await MainActor.run { PushNotificationCoordinator.shared.pendingConversationID = id }
    }
}
