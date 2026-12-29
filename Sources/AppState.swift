import AppKit
import Foundation
import LocalAuthentication
import ServiceManagement
import SwiftUI

enum MainScreen: Equatable {
    case account(UUID)
    case godaAI
    case meetings
    case settings
}

@MainActor
final class AppState: ObservableObject {
    @Published var config: AppConfig
    @Published var activeScreen: MainScreen = .godaAI
    @Published var isSidebarCollapsed: Bool = false
    @Published var isSplitView: Bool = false
    @Published var secondaryAccountID: UUID?

    @Published var notifications: [NotificationItem] = []
    @Published var downloads: [DownloadRecord] = []
    @Published var totalUnread: Int = 0
    @Published var isLocked: Bool = false

    @Published var showAddAccountSheet: Bool = false
    @Published var editingAccount: ChatAccount?
    @Published var showCommandPalette: Bool = false
    @Published var showNotificationsDrawer: Bool = false
    @Published var showDownloadsPopover: Bool = false
    @Published var showQuickRepliesPopover: Bool = false
    @Published var pendingOpenMeetingID: UUID? = nil
    @Published var pendingToggleMeetingRecord: Bool = false
    @Published var showAskGodaSheet: Bool = false
    @Published var showTriageSheet: Bool = false
    @Published var showOnboardingSheet: Bool = false
    @Published var followUps: [FollowUpItem] = []
    @Published var toastMessage: String?

    let pool = WebViewPool()
    let digest = DigestManager()
    let updateManager = UpdateManager.shared

    private let configURL: URL
    private var sleepTimer: Timer?
    private var scheduleTimer: Timer?
    private var autoCaptureTimer: Timer?
    private var badgePollTimer: Timer?
    private var lastDirectNotifyAt: [UUID: Date] = [:]

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("GODA Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        configURL = dir.appendingPathComponent("config.json")

        if let data = try? Data(contentsOf: configURL),
           let loaded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            config = loaded
        } else {
            let workWS = Workspace(name: "Tất cả", symbol: "square.grid.2x2", colorHex: "#1D4ED8")
            let fptWS = Workspace(name: "FPT & Mail", symbol: "building.2", colorHex: "#F37021")
            let starter = ServiceCatalog.starterAccounts()
            config = AppConfig(
                workspaces: [workWS, fptWS],
                accounts: starter,
                selectedWorkspaceID: workWS.id,
                selectedAccountID: starter.first?.id,
                schedules: [
                    DigestSchedule(name: "Bản tin đầu ngày", enabled: true, frequency: .dailyMorning, hour: 8, minute: 0, lookbackHours: 16),
                    DigestSchedule(name: "Tổng kết cuối ngày", enabled: false, frequency: .dailyEvening, hour: 17, minute: 30, lookbackHours: 10),
                    DigestSchedule(name: "Báo cáo đầu tuần", enabled: true, frequency: .weeklyMonday, hour: 8, minute: 15, lookbackHours: 72),
                ]
            )
            saveConfig()
        }

        if let first = config.selectedAccountID ?? config.accounts.first?.id {
            activeScreen = .account(first)
        } else {
            activeScreen = .godaAI
        }

        notifications = DatabaseStore.shared.fetchNotifications()
        followUps = DatabaseStore.shared.fetchFollowUps()
        NotificationManager.shared.defaultAutoDismissSeconds = config.notificationAutoDismissSeconds
        isLocked = config.enableTouchIDLock

        updateManager.autoCheckEnabled = { [weak self] in self?.config.autoCheckUpdates ?? true }
        updateManager.autoInstallEnabled = { [weak self] in self?.config.autoInstallUpdates ?? false }

        wireCallbacks()
        startTimers()
        observeScreenSleep()
        startMeetingDetector()
        _ = LicenseManager.shared
        DatabaseStore.shared.pruneOlderThan(days: config.aiSettings.retentionDays)
        _ = purgeExpiredMeetingAttachments()
        _ = purgeExpiredMeetingAudio()
        if config.enableLocalMCP {
            LocalMCPServer.shared.start(port: config.localMCPPort)
        }
        if !config.hasCompletedOnboarding && DatabaseStore.shared.fetchRecentMessages(limit: 1).isEmpty && DatabaseStore.shared.fetchMeetings(limit: 1).isEmpty {
            showOnboardingSheet = true
        }

        // Gently wake any accounts pinned "Luôn thức" so they stay online right after launch
        let pinnedAwake = config.accounts.filter { $0.alwaysAwake }
        if !pinnedAwake.isEmpty {
            Task { @MainActor in
                for acc in pinnedAwake {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard self.config.accounts.contains(where: { $0.id == acc.id && $0.alwaysAwake }) else { continue }
                    self.pool.session(for: acc).wakeIfNeeded()
                }
            }
        }

        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self.updateManager.checkSilentlyIfDue()
        }
    }

    var unreadNotificationsCount: Int {
        notifications.filter { !$0.isRead }.count
    }

    var waitingFollowUpsCount: Int {
        followUps.filter { $0.status == .waiting }.count
    }

    func toggleFocusMode() {
        config.manualDoNotDisturb.toggle()
        saveConfig()
        if config.manualDoNotDisturb {
            sleepAllBackgroundAccounts()
            showToast("Đã bật Chế độ tập trung (tắt thông báo & ngủ tab nền)")
        } else {
            showToast("Đã tắt Chế độ tập trung — nhận thông báo bình thường")
        }
    }

    func addFollowUp(title: String, accountID: UUID?, accountName: String, threadTitle: String, note: String, inHours: Int) {
        let item = FollowUpItem(
            title: title,
            accountID: accountID,
            accountName: accountName,
            threadTitle: threadTitle,
            note: note,
            dueAt: Date().addingTimeInterval(Double(max(1, inHours)) * 3600)
        )
        followUps.insert(item, at: 0)
        followUps.sort { $0.dueAt < $1.dueAt }
        DatabaseStore.shared.saveFollowUp(item)
    }

    func markFollowUpDone(_ id: UUID) {
        guard let idx = followUps.firstIndex(where: { $0.id == id }) else { return }
        followUps[idx].status = .done
        DatabaseStore.shared.saveFollowUp(followUps[idx])
    }

    func snoozeFollowUp(_ id: UUID, hours: Int = 24) {
        guard let idx = followUps.firstIndex(where: { $0.id == id }) else { return }
        followUps[idx].dueAt = Date().addingTimeInterval(Double(max(1, hours)) * 3600)
        followUps[idx].status = .waiting
        followUps[idx].notified = false
        DatabaseStore.shared.saveFollowUp(followUps[idx])
        followUps.sort { $0.dueAt < $1.dueAt }
    }

    func deleteFollowUp(_ id: UUID) {
        followUps.removeAll(where: { $0.id == id })
        DatabaseStore.shared.deleteFollowUp(id: id)
    }

    func checkDueFollowUps() {
        let now = Date()
        for idx in followUps.indices {
            if followUps[idx].status == .waiting && !followUps[idx].notified && followUps[idx].dueAt <= now {
                followUps[idx].notified = true
                let item = followUps[idx]
                DatabaseStore.shared.saveFollowUp(item)
                NotificationManager.shared.postBriefingNotification(
                    title: "Đến hạn nhắc việc: \(item.title)",
                    body: "\(item.accountName)\(item.threadTitle.isEmpty ? "" : " • \(item.threadTitle)") — bấm ⌘⇧U để xử lý."
                )
            }
        }
    }

    var activeAccount: ChatAccount? {
        guard case .account(let id) = activeScreen else { return nil }
        return config.accounts.first(where: { $0.id == id })
    }

    var secondaryAccount: ChatAccount? {
        guard let sid = secondaryAccountID else { return nil }
        return config.accounts.first(where: { $0.id == sid })
    }

    var isFocusQuietNow: Bool {
        if config.manualDoNotDisturb { return true }
        guard config.enableFocusQuietHours else { return false }
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: Date())
        if !config.focusDays.contains(weekday) { return false }
        let hour = cal.component(.hour, from: Date())
        if config.focusStartHour > config.focusEndHour {
            return hour >= config.focusStartHour || hour < config.focusEndHour
        }
        return hour >= config.focusStartHour && hour < config.focusEndHour
    }

    private func observeScreenSleep() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.config.enableTouchIDLock, self.config.lockOnScreenSleep else { return }
                self.isLocked = true
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.config.enableTouchIDLock, self.config.lockOnScreenSleep else { return }
                self.isLocked = true
            }
        }
    }

    private func wireCallbacks() {
        pool.openFilesAfterDownload = config.openFilesAfterDownload

        pool.onNotification = { [weak self] account, title, body in
            guard let self else { return }
            let item = NotificationItem(
                accountID: account.id,
                accountName: account.name,
                threadID: nil,
                title: title.isEmpty ? account.name : title,
                body: body,
                receivedAt: Date(),
                isRead: false
            )
            self.notifications.insert(item, at: 0)
            if self.notifications.count > 200 { self.notifications.removeLast() }
            DatabaseStore.shared.saveNotification(item)

            if account.includeInDigest && (!title.isEmpty || !body.isEmpty) {
                let msg = CapturedMessage(
                    id: "notif_\(item.id.uuidString)",
                    accountID: account.id,
                    accountName: account.name,
                    adapter: account.adapter.rawValue,
                    threadID: "notif:" + title.lowercased().prefix(40),
                    threadTitle: title.isEmpty ? account.name : title,
                    sender: title.isEmpty ? account.name : title,
                    isMe: false,
                    content: body,
                    links: Self.extractLinks(from: body),
                    capturedAt: item.receivedAt,
                    source: "notification"
                )
                DatabaseStore.shared.saveMessages([msg])
            }

            self.lastDirectNotifyAt[account.id] = Date()

            if !self.isFocusQuietNow {
                let allowPreview = self.config.showNotificationPreviewGlobally && !(self.isLocked && self.config.hidePreviewWhenLocked)
                NotificationManager.shared.postChatNotification(
                    account: account,
                    title: title,
                    body: body,
                    showPreviewGlobally: allowPreview,
                    soundEnabled: self.config.notificationSoundEnabled,
                    autoDismissSeconds: self.config.notificationAutoDismissSeconds
                )
            }
        }

        pool.onBadgeChanged = { [weak self] accID, count in
            guard let self else { return }
            let previous = self.pool.lastBadges[accID] ?? 0
            self.pool.lastBadges[accID] = count
            let total = self.pool.totalUnread()
            NotificationCenter.default.post(name: .godaRefreshStatusBar, object: nil)
            self.totalUnread = total
            self.objectWillChange.send()
            NotificationManager.shared.updateDockBadge(total: self.config.showDockBadge ? total : 0)

            // Fallback live notification when web apps (Zalo / Messenger / Outlook in WKWebView)
            // increase unread count WITHOUT calling `window.Notification`!
            // Ignore initial 12s after tab wake/launch so pre-existing unread counts don't spam startup alerts.
            let awakeSeconds = self.pool.existingSession(for: accID).map { Date().timeIntervalSince($0.lastWokeAt) } ?? 0
            if awakeSeconds >= 12.0, count > previous,
               let account = self.config.accounts.first(where: { $0.id == accID }),
               account.notificationsEnabled {
                let isActivelyViewing = NSApp.isActive && self.activeAccount?.id == accID
                let recentDirectNotif = self.lastDirectNotifyAt[accID].map { Date().timeIntervalSince($0) < 6.0 } ?? false
                if !isActivelyViewing && !recentDirectNotif {
                    let delta = count - previous
                    let title = delta == 1 ? "Có tin nhắn mới" : "Có \(delta) tin nhắn mới"
                    let body = "Tổng \(count) mục chưa đọc trong \(account.name) — bấm để mở xem."
                    let item = NotificationItem(
                        accountID: account.id,
                        accountName: account.name,
                        threadID: nil,
                        title: title,
                        body: body,
                        receivedAt: Date(),
                        isRead: false
                    )
                    self.notifications.insert(item, at: 0)
                    if self.notifications.count > 200 { self.notifications.removeLast() }
                    DatabaseStore.shared.saveNotification(item)
                    if !self.isFocusQuietNow {
                        let allowPreview = self.config.showNotificationPreviewGlobally && !(self.isLocked && self.config.hidePreviewWhenLocked)
                        NotificationManager.shared.postChatNotification(
                            account: account,
                            title: title,
                            body: body,
                            showPreviewGlobally: allowPreview,
                            soundEnabled: self.config.notificationSoundEnabled,
                            autoDismissSeconds: self.config.notificationAutoDismissSeconds
                        )
                    }
                }
            }
        }

        pool.onFaviconChanged = { [weak self] _ in
            self?.objectWillChange.send()
        }

        pool.onDownloadStarted = { [weak self] record in
            self?.downloads.insert(record, at: 0)
        }

        pool.onDownloadFinished = { [weak self] id, url, failed in
            guard let self, let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
            self.downloads[idx].finishedAt = Date()
            self.downloads[idx].destinationURL = url
            self.downloads[idx].isFailed = failed
            self.showToast(failed ? "Tải file thất bại: \(url.lastPathComponent)" : "Đã tải: \(url.lastPathComponent)")
        }

        NotificationManager.shared.onOpenAccount = { [weak self] id in
            self?.selectAccount(id)
        }
        NotificationManager.shared.onOpenBriefing = { [weak self] in
            self?.activeScreen = .godaAI
        }
    }

    @Published var pendingAutoStartMeetingLabel: String? = nil
    @Published var activeRecordingMeetingID: UUID? = nil
    @Published var lastSegmentsMeetingID: UUID? = nil
    @Published var meetingsRevision: Int = 0
    let meetingDetector = MeetingDetector.shared
    let meetingRecorder = MeetingRecorder.shared

    private func startMeetingDetector() {
        meetingDetector.isCurrentlyRecording = { [weak self] in
            self?.meetingRecorder.isRecording ?? false
        }
        meetingDetector.autoStopEnabledProvider = { [weak self] in
            self?.meetingRecorder.autoStopWhenCallEnds ?? true
        }
        meetingDetector.detectModeProvider = { [weak self] in
            self?.config.aiSettings.godaMitAutoDetectMode ?? .suggest
        }
        meetingDetector.onAutoStartMeeting = { [weak self] label in
            guard let self else { return }
            self.startDetectedMeeting(label: label)
        }
        meetingDetector.onAutoStopMeeting = { [weak self] in
            self?.stopActiveMeetingRecording(autoStopped: true)
        }
        meetingDetector.startMonitoring()
    }

    func stopActiveMeetingRecording(autoStopped: Bool = false) {
        guard meetingRecorder.isRecording else { return }
        let targetID = activeRecordingMeetingID
        let res = meetingRecorder.stopRecording()
        meetingDetector.notifyRecordingStopped()
        activeRecordingMeetingID = nil
        if let targetID { lastSegmentsMeetingID = targetID }

        var savedRecord: MeetingRecord?
        if let targetID,
           var rec = DatabaseStore.shared.fetchMeetings().first(where: { $0.id == targetID }) {
            rec.audioFilePath = res.audioURL?.path
            rec.durationSeconds = res.duration
            if !res.liveText.isEmpty {
                rec.transcript = rec.transcript.isEmpty ? res.liveText : (rec.transcript + "\n" + res.liveText)
            }
            rec.updatedAt = Date()
            DatabaseStore.shared.saveMeeting(rec)
            savedRecord = rec
            meetingsRevision += 1
        }

        showToast(autoStopped
                  ? "Cuộc gọi đã kết thúc — đã tự dừng & lưu bản ghi 2 kênh!"
                  : "Đã dừng & lưu bản ghi 2 kênh (Mic + Loa)")

        if meetingRecorder.autoRefineDualTrack,
           let audioURL = res.audioURL,
           let pair = MeetingRecorder.dualTrackURLs(for: audioURL),
           let targetID,
           (savedRecord?.allowCloudAI ?? false) {
            let sttMode = config.aiSettings.godaMitDefaultSTTMode
            let aiSettingsSnapshot = config.aiSettings
            let isOfflineSharedMic = MeetingRecorder.isSilentAudioTrack(url: pair.sys)

            if isOfflineSharedMic {
                Task { [weak self] in
                    guard let self else { return }
                    if let text = await self.meetingRecorder.transcribeOfflineSharedMic(
                        audioURL: pair.mic,
                        allowCloud: true,
                        settings: aiSettingsSnapshot
                    ) {
                        self.updateSavedMeetingTranscript(id: targetID, transcript: text)
                        self.showToast("Đã tách đa người nói họp trực tiếp (chung mic) — bấm 'Gán tên' hoặc 'AI Viết biên bản'!")
                    }
                }
            } else if sttMode == .deepgramDiarize && !KeychainStore.load(.deepgramAPIKey).isEmpty {
                Task { [weak self] in
                    guard let self else { return }
                    if let text = await self.meetingRecorder.transcribeDualTrackHybridDeepgram(
                        mergedURL: audioURL,
                        allowCloud: true,
                        model: aiSettingsSnapshot.deepgramModel,
                        glossary: aiSettingsSnapshot.godaMitGlossary
                    ) {
                        self.updateSavedMeetingTranscript(id: targetID, transcript: text)
                        self.showToast("Đã tách đa người nói — bấm 'Gán tên' để đặt tên thật!")
                    }
                }
            } else if !KeychainStore.load(.groqAPIKey).isEmpty {
                Task { [weak self] in
                    guard let self else { return }
                    if let text = await self.meetingRecorder.transcribeDualTrackGroq(
                        mergedURL: audioURL,
                        allowCloud: true,
                        settings: aiSettingsSnapshot
                    ) {
                        self.updateSavedMeetingTranscript(id: targetID, transcript: text)
                        self.showToast("Đã tinh chỉnh transcript chuẩn 2 kênh (Bạn & Người bên kia)!")
                    }
                }
            }
        }
    }

    private func updateSavedMeetingTranscript(id: UUID, transcript: String) {
        guard var rec = DatabaseStore.shared.fetchMeetings().first(where: { $0.id == id }) else { return }
        rec.transcript = transcript
        rec.updatedAt = Date()
        DatabaseStore.shared.saveMeeting(rec)
        lastSegmentsMeetingID = id
        meetingsRevision += 1
    }

    func startDetectedMeeting(label: String) {
        meetingDetector.dismissBanner()
        pendingAutoStartMeetingLabel = label
        activeScreen = .meetings
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
            win.makeKeyAndOrderFront(nil)
        }
        showToast("Mở GODA MiT — bắt đầu ghi âm \(label)")
    }

    private var lastAutoWakeDayKey: String = ""
    private var lastAutoSleepDayKey: String = ""
    private var lastAttachmentPurgeAt: Date = Date()

    @discardableResult
    func purgeExpiredMeetingAttachments(now: Date = Date()) -> (removedCount: Int, freedBytes: Int64) {
        let all = DatabaseStore.shared.fetchMeetings()
        let res = MeetingAttachmentManager.purgeExpiredAttachments(in: all, now: now)
        if !res.changedIDs.isEmpty {
            let changedSet = Set(res.changedIDs)
            for m in res.updatedMeetings where changedSet.contains(m.id) {
                DatabaseStore.shared.saveMeeting(m)
            }
            meetingsRevision += 1
        }
        lastAttachmentPurgeAt = now
        return (res.removedCount, res.freedBytes)
    }

    @discardableResult
    func purgeExpiredMeetingAudio(now: Date = Date()) -> (expiredMeetings: Int, deletedFiles: Int, freedBytes: Int64) {
        let all = DatabaseStore.shared.fetchMeetings()
        let res = MeetingAudioStorage.purgeExpiredAndOrphanRecordings(
            in: all,
            retentionDays: config.meetingAudioRetentionDays,
            now: now
        )
        if !res.changedIDs.isEmpty {
            let changedSet = Set(res.changedIDs)
            for m in res.updatedMeetings where changedSet.contains(m.id) {
                DatabaseStore.shared.saveMeeting(m)
            }
            meetingsRevision += 1
        }
        return (res.expiredMeetingsCount, res.deletedFilesCount, res.freedBytes)
    }

    @discardableResult
    func purgeAllExpiredMeetingStorage(now: Date = Date()) -> (deletedFiles: Int, freedBytes: Int64) {
        let att = purgeExpiredMeetingAttachments(now: now)
        let aud = purgeExpiredMeetingAudio(now: now)
        return (att.removedCount + aud.deletedFiles, att.freedBytes + aud.freedBytes)
    }

    private func startTimers() {
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkSleepWakeSchedule()
                if Date().timeIntervalSince(self.lastAttachmentPurgeAt) >= 6 * 3600 {
                    _ = self.purgeAllExpiredMeetingStorage()
                }
                let activeID = self.activeAccount?.id
                self.pool.checkAutoSleep(
                    activeAccountID: activeID,
                    defaultMinutes: self.config.defaultAutoSleepMinutes,
                    maxAwake: self.config.maxAwakeAccounts
                )
            }
        }

        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                var copy = self.config.schedules
                let changed = await self.digest.checkDueSchedules(
                    schedules: &copy,
                    accounts: self.config.accounts,
                    watchedThreads: self.config.watchedThreads,
                    pool: self.pool,
                    aiSettings: self.config.aiSettings
                )
                if changed {
                    self.config.schedules = copy
                    self.saveConfig()
                }
                self.checkDueFollowUps()
            }
        }

        autoCaptureTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.config.aiSettings.autoCaptureOnScroll, let acc = self.activeAccount, acc.includeInDigest else { return }
                let session = self.pool.session(for: acc)
                let msgs = await session.extractCurrentMessages()
                DatabaseStore.shared.saveMessages(msgs)
            }
        }

        badgePollTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pool.pollAwakeBadges()
            }
        }
    }

    func saveConfig() {
        pool.openFilesAfterDownload = config.openFilesAfterDownload
        pool.syncAccounts(config.accounts)
        NotificationManager.shared.updateDockBadge(total: config.showDockBadge ? totalUnread : 0)
        NotificationCenter.default.post(name: .godaRefreshStatusBar, object: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    func selectAccount(_ id: UUID) {
        guard let acc = config.accounts.first(where: { $0.id == id }) else { return }
        config.selectedAccountID = id
        activeScreen = .account(id)
        NotificationManager.shared.clearDeliveredNotifications(for: id)
        pool.session(for: acc).wakeIfNeeded()
        // Enforce max concurrent awake accounts immediately when switching!
        pool.checkAutoSleep(activeAccountID: id, defaultMinutes: config.defaultAutoSleepMinutes, maxAwake: config.maxAwakeAccounts)
        objectWillChange.send()
        saveConfig()
    }

    func addAccount(_ acc: ChatAccount) {
        var next = acc
        next.sortOrder = config.accounts.count
        config.accounts.append(next)
        selectAccount(next.id)
        showToast("Đã thêm \(next.name)")
    }

    func duplicateAccount(_ acc: ChatAccount) {
        var copy = acc
        copy.id = UUID()
        copy.storeUUID = UUID() // Fresh isolated login session!
        copy.name = "\(acc.name) (2)"
        copy.createdAt = Date()
        copy.sortOrder = config.accounts.count
        config.accounts.append(copy)
        selectAccount(copy.id)
        showToast("Đã nhân bản tài khoản \(copy.name) (phiên đăng nhập riêng)")
    }

    func setCurrentPageAsHome(_ acc: ChatAccount) {
        let session = pool.session(for: acc)
        guard let url = session.webView.url?.absoluteString, url.hasPrefix("http") else {
            showToast("Chưa có URL trang hiện tại")
            return
        }
        var copy = acc
        copy.urlString = url
        updateAccount(copy)
        showToast("Đã đặt trang hiện tại làm trang chủ của \(acc.name)")
    }

    func updateAccount(_ updated: ChatAccount) {
        guard let idx = config.accounts.firstIndex(where: { $0.id == updated.id }) else { return }
        config.accounts[idx] = updated
        pool.existingSession(for: updated.id)?.updateAccount(updated)
        objectWillChange.send()
        saveConfig()
    }

    func toggleAlwaysAwake(_ acc: ChatAccount) {
        var copy = acc
        copy.alwaysAwake.toggle()
        updateAccount(copy)
        if copy.alwaysAwake {
            pool.session(for: copy).wakeIfNeeded()
            showToast("Đã bật Luôn thức cho \(copy.name) (không tự ngủ)")
        } else {
            showToast("Đã tắt Luôn thức cho \(copy.name) (tự ngủ sau \(copy.autoSleepMinutes)p)")
        }
    }

    func sleepAccount(_ id: UUID) {
        pool.removeSession(for: id)
        if case .account(let cur) = activeScreen, cur == id {
            activeScreen = .godaAI
        }
        showToast("Đã giải phóng RAM tài khoản (phiên đăng nhập vẫn giữ nguyên)")
    }

    func sleepAllBackgroundAccounts() {
        let keptAwake = config.accounts.filter {
            $0.alwaysAwake && $0.id != activeAccount?.id && pool.existingSession(for: $0.id) != nil
        }.count
        pool.sleepAllExcept(activeAccount?.id)
        if keptAwake > 0 {
            showToast("Đã cho ngủ tab nền (giữ nguyên \(keptAwake) tài khoản Luôn thức)")
        } else {
            showToast("Đã cho ngủ mọi tab nền — giải phóng RAM ngay!")
        }
    }

    func deleteAccount(_ id: UUID) {
        pool.removeSession(for: id)
        config.accounts.removeAll { $0.id == id }
        config.watchedThreads.removeAll { $0.accountID == id }
        if case .account(let cur) = activeScreen, cur == id {
            if let first = config.accounts.first {
                activeScreen = .account(first.id)
            } else {
                activeScreen = .godaAI
            }
        }
        if secondaryAccountID == id {
            secondaryAccountID = nil
            isSplitView = false
        }
        saveConfig()
    }

    private func checkSleepWakeSchedule() {
        guard config.enableSleepWakeSchedule else { return }
        let cal = Calendar.current
        let now = Date()
        let weekday = cal.component(.weekday, from: now) // 1=Sun ... 7=Sat
        if config.sleepWakeWeekdaysOnly && (weekday == 1 || weekday == 7) {
            return
        }
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let dayKey = df.string(from: now)

        if hour == config.autoWakeHour && minute == config.autoWakeMinute && lastAutoWakeDayKey != dayKey {
            lastAutoWakeDayKey = dayKey
            let toWake = config.accounts.filter { $0.alwaysAwake || $0.includeInDigest }
            Task { @MainActor in
                for acc in toWake {
                    self.pool.session(for: acc).wakeIfNeeded()
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                self.showToast("Đã tự đánh thức \(toWake.count) tài khoản theo lịch (\(String(format: "%02d:%02d", self.config.autoWakeHour, self.config.autoWakeMinute)))")
            }
        }

        if hour == config.autoSleepHour && minute == config.autoSleepMinute && lastAutoSleepDayKey != dayKey {
            lastAutoSleepDayKey = dayKey
            let activeID = activeAccount?.id
            if config.sleepAlwaysAwakeOnSchedule {
                for acc in config.accounts where acc.id != activeID {
                    pool.removeSession(for: acc.id)
                }
                showToast("Đã tự cho ngủ các tài khoản nền theo lịch (\(String(format: "%02d:%02d", config.autoSleepHour, config.autoSleepMinute)))")
            } else {
                pool.sleepAllExcept(activeID)
                showToast("Đã tự cho ngủ tab nền (giữ tài khoản Luôn thức) theo lịch")
            }
        }
    }

    func moveAccount(from id: UUID, offset: Int) {
        guard let idx = config.accounts.firstIndex(where: { $0.id == id }) else { return }
        let newIdx = max(0, min(config.accounts.count - 1, idx + offset))
        guard newIdx != idx else { return }
        let item = config.accounts.remove(at: idx)
        config.accounts.insert(item, at: newIdx)
        for i in config.accounts.indices { config.accounts[i].sortOrder = i }
        saveConfig()
    }

    func reorderAccount(draggedID: UUID, onto targetID: UUID, persist: Bool = false) {
        guard draggedID != targetID,
              let fromIdx = config.accounts.firstIndex(where: { $0.id == draggedID }),
              let toIdx = config.accounts.firstIndex(where: { $0.id == targetID }) else {
            if persist { saveConfig() }
            return
        }
        let moved = config.accounts.remove(at: fromIdx)
        config.accounts.insert(moved, at: toIdx)
        for i in config.accounts.indices { config.accounts[i].sortOrder = i }
        objectWillChange.send()
        if persist { saveConfig() }
    }

    func toggleSplitView() {
        isSplitView.toggle()
        if isSplitView && secondaryAccountID == nil {
            secondaryAccountID = config.accounts.first(where: { $0.id != activeAccount?.id })?.id
        }
    }

    func togglePinThread(accountID: UUID, threadID: String, threadTitle: String) {
        if let idx = config.watchedThreads.firstIndex(where: { $0.accountID == accountID && $0.threadID == threadID }) {
            config.watchedThreads.remove(at: idx)
        } else {
            config.watchedThreads.append(WatchedThread(accountID: accountID, threadID: threadID, threadTitle: threadTitle, pinnedForDigest: true))
        }
        saveConfig()
    }

    func summarizeAccount(_ acc: ChatAccount, lookbackHours: Int = 48) {
        activeScreen = .godaAI
        showToast("Đang bắt đầu tóm tắt \(acc.name)…")
        Task {
            _ = await digest.runDigest(
                accounts: [acc],
                watchedThreads: config.watchedThreads,
                pool: pool,
                aiSettings: config.aiSettings,
                periodLabel: "\(acc.name) • \(lookbackHours <= 24 ? "\(lookbackHours)h" : "\(lookbackHours / 24) ngày")",
                lookbackHours: lookbackHours,
                includeOnlyPinned: false,
                sweepLiveWebViews: true,
                explicitAccounts: true
            )
        }
    }

    /// Jumps from a GODA AI action item / risk / thread card directly to its source account & thread!
    func jumpToSource(accountName: String, fallbackAccountNames: [String] = [], threadTitle: String, searchHint: String? = nil) {
        let lowTarget = accountName.lowercased()
        let match = config.accounts.first(where: { $0.name.lowercased() == lowTarget })
            ?? config.accounts.first(where: { lowTarget.contains($0.name.lowercased()) || $0.name.lowercased().contains(lowTarget) })
            ?? fallbackAccountNames.compactMap { n in config.accounts.first(where: { $0.name.lowercased() == n.lowercased() }) }.first
            ?? config.accounts.first

        guard let acc = match else {
            showToast("Không tìm thấy tài khoản nguồn")
            return
        }

        let query = (searchHint?.isEmpty == false ? searchHint! : threadTitle)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(query, forType: .string)

        selectAccount(acc.id)
        let session = pool.session(for: acc)
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let jumped = await session.openThreadByTitle(threadTitle)
            if jumped {
                showToast("Đã mở \"\(threadTitle)\" trong \(acc.name)")
            } else {
                showToast("Đã mở \(acc.name) & copy từ khóa \"\(String(query.prefix(32)))\" — nhấn ⌘F để nhảy nhanh!")
            }
        }
    }

    func summarizeActiveAccountNow() {
        guard let acc = activeAccount else {
            activeScreen = .godaAI
            return
        }
        summarizeAccount(acc)
    }

    func markAllNotificationsRead() {
        for i in notifications.indices { notifications[i].isRead = true }
        DatabaseStore.shared.markAllNotificationsRead()
    }

    func markAccountAllRead(_ acc: ChatAccount) {
        notifications.removeAll { $0.accountID == acc.id }
        DatabaseStore.shared.clearNotifications(accountID: acc.id)
        let session = pool.session(for: acc)
        if session.isSleeping {
            showToast("Đang đánh thức \(acc.name) để quét đọc hết…")
            session.wakeIfNeeded()
        } else {
            showToast("Đang thống kê & mở đọc các nhóm chưa đọc của \(acc.name)…")
        }
        Task {
            if session.isLoading {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
            }
            let count = await session.markAllReadInWeb(maxChannels: 45) { done in
                Task { @MainActor in
                    if done == 1 || done % 3 == 0 {
                        self.toastMessage = "Đang đọc hết \(acc.name): đã mở \(done) kênh…"
                    }
                }
            }
            totalUnread = pool.totalUnread()
            NotificationManager.shared.updateDockBadge(total: config.showDockBadge ? totalUnread : 0)
            if count > 0 {
                showToast("Đã vào đọc \(count) kênh chưa đọc trên \(acc.name)!")
            } else {
                showToast("Không còn nhóm có badge chưa đọc hiển thị trên \(acc.name)")
            }
        }
    }

    func markEverythingAllRead() {
        notifications.removeAll()
        DatabaseStore.shared.clearAllNotifications()
        Task {
            var totalClicked = 0
            for acc in config.accounts {
                let s = pool.session(for: acc)
                if !s.isSleeping {
                    totalClicked += await s.markAllReadInWeb(maxChannels: 30) { _ in }
                }
            }
            totalUnread = pool.totalUnread()
            NotificationManager.shared.updateDockBadge(total: config.showDockBadge ? totalUnread : 0)
            showToast(totalClicked > 0 ? "Đã xóa thông báo & mở đọc \(totalClicked) kênh chưa đọc" : "Đã xóa toàn bộ thông báo cục bộ")
        }
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showToast("Không cập nhật được mở cùng macOS: \(error.localizedDescription)")
        }
        saveConfig()
    }

    func unlockWithTouchID() {
        let ctx = LAContext()
        var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Mở khóa GODA Chat") { success, _ in
                Task { @MainActor in
                    if success { self.isLocked = false }
                }
            }
        } else {
            isLocked = false
        }
    }

    func resetDefaultsKeepAccounts() {
        let keptAccounts = config.accounts
        let keptWS = config.workspaces
        let keptSchedules = config.schedules
        let keptThreads = config.watchedThreads
        config = AppConfig(
            workspaces: keptWS,
            accounts: keptAccounts,
            selectedWorkspaceID: keptWS.first?.id,
            selectedAccountID: keptAccounts.first?.id,
            schedules: keptSchedules,
            watchedThreads: keptThreads
        )
        saveConfig()
        showToast("Đã đặt lại cài đặt mặc định (giữ nguyên tài khoản & phiên đăng nhập)")
    }

    func exportConfigJSON() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "goda-chat-backup.json"
        panel.allowedContentTypes = [.json]
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(self.config) {
                try? data.write(to: url)
                self.showToast("Đã xuất cấu hình (không gồm API key)")
            }
        }
    }

    func importConfigJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            if let data = try? Data(contentsOf: url),
               let imported = try? JSONDecoder().decode(AppConfig.self, from: data) {
                self.config = imported
                self.saveConfig()
                self.showToast("Đã khôi phục cấu hình thành công")
            } else {
                self.showToast("File cấu hình không hợp lệ")
            }
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.toastMessage == msg { self.toastMessage = nil }
        }
    }

    private static func extractLinks(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>"')]+"#, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }.prefix(8).map { $0 }
    }
}
