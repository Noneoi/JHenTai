import Foundation
import UserNotifications

final class GalleryDownloadNotifications: NSObject, UNUserNotificationCenterDelegate {
  static let shared = GalleryDownloadNotifications()
  static let category = "ordinary-download-summary"
  private let responseKey = "galleryDownloadNotificationResponse"
  private let center = UNUserNotificationCenter.current()
  private var enabled = false
  private var preferenceRevision = 0
  private lazy var responses = UserDefaults.standard.dictionary(forKey: responseKey) ?? [:]

  // Access state and notify the Flutter window on the main thread.
  var onOpen: (() -> Void)? {
    didSet {
      if responses["pending"] as? Bool == true { onOpen?() }
    }
  }

  func start() {
    center.delegate = self
  }

  func setEnabled(_ value: Bool) {
    if enabled != value {
      enabled = value
      preferenceRevision += 1
    }
  }

  func takeOpenRequest() -> Bool {
    guard responses["pending"] as? Bool == true else { return false }
    responses["pending"] = false
    UserDefaults.standard.set(responses, forKey: responseKey)
    return true
  }

  func getStatus(requestPermission: Bool = false, completion: @escaping ([String: Any]) -> Void) {
    let revision = preferenceRevision
    center.getNotificationSettings { settings in
      DispatchQueue.main.async {
        if requestPermission && self.enabled && self.preferenceRevision == revision && settings.authorizationStatus == .notDetermined {
          self.center.requestAuthorization(options: [.alert]) { _, error in
            self.center.getNotificationSettings { updated in
              DispatchQueue.main.async {
                let requestFailed = error != nil && updated.authorizationStatus == .notDetermined
                completion(Self.status(updated, requestFailed: requestFailed))
              }
            }
          }
        } else {
          completion(Self.status(settings))
        }
      }
    }
  }

  func showSummary(
    id: String, completed: Int, failed: Int, language: String, completion: @escaping (String, [String: Any]) -> Void
  ) {
    let revision = preferenceRevision
    center.getNotificationSettings { settings in
      DispatchQueue.main.async {
        let status = Self.status(settings)
        guard self.enabled, self.preferenceRevision == revision else {
          completion("disabled", status)
          return
        }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
          completion("notAuthorized", status)
          return
        }
        guard status["alertsEnabled"] as? Bool == true || settings.notificationCenterSetting == .enabled else {
          completion("systemDisabled", status)
          return
        }
        let content = UNMutableNotificationContent()
        let (title, body) = Self.summaryText(language, completed: completed, failed: failed)
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.category
        content.threadIdentifier = Self.category
        self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
          DispatchQueue.main.async { completion(error == nil ? "scheduled" : "failed", status) }
        }
      }
    }
  }

  private static func status(_ settings: UNNotificationSettings, requestFailed: Bool = false) -> [String: Any] {
    let authorization: String
    switch settings.authorizationStatus {
    case .notDetermined: authorization = "notDetermined"
    case .denied: authorization = "denied"
    case .authorized: authorization = "authorized"
    case .provisional: authorization = "provisional"
    @unknown default: authorization = "unknown"
    }
    return [
      "authorization": authorization,
      "alertsEnabled": settings.alertSetting == .enabled && settings.alertStyle != .none,
      "notificationCenterEnabled": settings.notificationCenterSetting == .enabled,
      "requestFailed": requestFailed,
    ]
  }

  private static func labels(_ language: String) -> (String, String, String) {
    switch language {
    case "zh-CN": return ("下载", "已完成", "失败")
    case "zh-TW": return ("下載", "已完成", "失敗")
    case "ko-KR": return ("다운로드", "완료", "실패")
    case "pt-BR": return ("Transferências", "com sucesso", "com falha")
    case "ru-RU": return ("Загрузки", "завершено", "с ошибкой")
    default: return ("Downloads", "completed", "failed")
    }
  }

  private static func summaryText(_ language: String, completed: Int, failed: Int) -> (String, String) {
    let (title, doneLabel, failedLabel) = labels(language)
    return (title, "\(completed) \(doneLabel) · \(failed) \(failedLabel)")
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let request = response.notification.request
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          request.content.categoryIdentifier == Self.category else {
      completionHandler()
      return
    }
    DispatchQueue.main.async {
      defer { completionHandler() }
      var opened = self.responses["opened"] as? [String] ?? []
      guard !opened.contains(request.identifier) else { return }
      opened.append(request.identifier)
      self.responses = ["pending": true, "opened": Array(opened.suffix(64))]
      UserDefaults.standard.set(self.responses, forKey: self.responseKey)
      self.onOpen?()
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let isDownload = notification.request.content.categoryIdentifier == Self.category
    DispatchQueue.main.async {
      guard isDownload, self.enabled else {
        completionHandler([])
        return
      }
      if #available(macOS 11.0, *) {
        completionHandler([.banner, .list])
      } else {
        completionHandler(.alert)
      }
    }
  }
}
