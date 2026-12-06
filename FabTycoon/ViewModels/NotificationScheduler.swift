import Foundation
import UserNotifications

// MARK: - ローカル通知（design/improvement-plan-2026-12-06.md §2.3.1、S3）
// 対象は 2 件だけ：研究完了（research.complete）とオフライン上限到達（offline.cap）。市場イベントは対象外。
// 同じ識別子で予約すると置き換わるので、予約し直しも同じ関数で済む。
// UNUserNotificationCenter の delegate は置かない（アプリが前面にある間は通知を出さない。起動中の研究完了は既存のバナーで伝わる）。
// 許可は設定画面のトグルをオンにした時だけ求める（勝手にダイアログを出さない）。オン／オフは UserDefaults の
// notificationsEnabled（既定 false、セーブには入れない）。予約・取り消しを呼ぶかどうかの判定は GameStore 側で行う。

enum NotificationScheduler {
    static let researchCompleteId = "research.complete"
    static let offlineCapId = "offline.cap"
    /// 設定のキー（SettingsView の @AppStorage と同じ）
    static let enabledKey = "notificationsEnabled"

    /// 設定で通知がオンか
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    private static var center: UNUserNotificationCenter { .current() }

    /// 通知の許可を求める（設定のトグルをオンにした時だけ呼ぶ）。結果はメインスレッドで返す
    static func requestAuthorization(completion: @escaping (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    /// 研究完了の通知を予約する（同じ識別子なので前の予約は置き換わる）。発火時刻が過去なら予約しない
    static func scheduleResearchCompletion(name: String, at date: Date) {
        let content = UNMutableNotificationContent()
        content.body = "研究「\(name)」が完了しました"
        content.sound = .default
        schedule(id: researchCompleteId, content: content, at: date)
    }

    /// 研究完了の通知を、予約中・配信済みの両方から消す
    static func cancelResearchCompletion() {
        cancel(id: researchCompleteId)
    }

    /// オフライン上限到達の通知を予約する（同じ識別子なので前の予約は置き換わる）。発火時刻が過去なら予約しない
    static func scheduleOfflineCap(at date: Date) {
        // 上限の時間（予約時点から発火時刻まで。呼び出し側は Date() + offlineCapSeconds を渡す）
        let hours = Int((date.timeIntervalSinceNow / 3_600).rounded())
        let content = UNMutableNotificationContent()
        content.body = "放置で進む時間の上限（\(hours)時間）に達しました"
        content.sound = .default
        schedule(id: offlineCapId, content: content, at: date)
    }

    /// オフライン上限到達の通知を、予約中・配信済みの両方から消す
    static func cancelOfflineCap() {
        cancel(id: offlineCapId)
    }

    /// 2 件とも、予約中・配信済みの両方から消す
    static func cancelAll() {
        let ids = [researchCompleteId, offlineCapId]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    private static func schedule(id: String, content: UNMutableNotificationContent, at date: Date) {
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else {
            // 発火時刻が過ぎていれば予約しない（古い予約も残さない）
            center.removePendingNotificationRequests(withIdentifiers: [id])
            return
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request) { error in
            if let error {
                print("[NotificationScheduler] schedule \(id) failed: \(error)")
            }
        }
    }

    private static func cancel(id: String) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}
