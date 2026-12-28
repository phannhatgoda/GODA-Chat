import EventKit
import Foundation

/// Clean native macOS EventKit bridge to push action items from GODA AI / GODA MiT
/// straight into Apple Reminders with optional due date parsing (`YYYY-MM-DD`).
enum RemindersBridge {
    static func parseDueDateComponents(from raw: String?) -> DateComponents? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.lowercased() != "null" else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        guard let date = df.date(from: s) else { return nil }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        comps.hour = 9
        comps.minute = 0
        return comps
    }

    static func pushReminder(title: String, notes: String, dueDateString: String? = nil) async -> (ok: Bool, message: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            return (false, "Tiêu đề đầu việc trống.")
        }

        let store = EKEventStore()
        let granted: Bool
        do {
            if #available(macOS 14.0, *) {
                granted = try await store.requestFullAccessToReminders()
            } else {
                granted = try await withCheckedThrowingContinuation { cont in
                    store.requestAccess(to: .reminder) { ok, err in
                        if let err { cont.resume(throwing: err) }
                        else { cont.resume(returning: ok) }
                    }
                }
            }
        } catch {
            return (false, "Không xin được quyền Lời nhắc: \(error.localizedDescription)")
        }
        guard granted else {
            return (false, "Chưa cấp quyền Lời nhắc (Cài đặt hệ thống › Quyền riêng tư › Lời nhắc).")
        }

        let reminder = EKReminder(eventStore: store)
        reminder.title = cleanTitle
        reminder.notes = notes.isEmpty ? nil : notes
        reminder.calendar = store.defaultCalendarForNewReminders()
        if let comps = parseDueDateComponents(from: dueDateString) {
            reminder.dueDateComponents = comps
            if let d = Calendar.current.date(from: comps) {
                reminder.addAlarm(EKAlarm(absoluteDate: d))
            }
        }

        do {
            try store.save(reminder, commit: true)
            let dueHint = dueDateString.flatMap { $0.isEmpty || $0.lowercased() == "null" ? nil : " (hạn \($0))" } ?? ""
            return (true, "Đã thêm vào Apple Reminders\(dueHint)!")
        } catch {
            return (false, "Lỗi lưu Lời nhắc: \(error.localizedDescription)")
        }
    }
}
