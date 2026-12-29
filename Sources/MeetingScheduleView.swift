import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MeetingScheduleVM: ObservableObject {
    enum ViewMode: String, CaseIterable {
        case list = "Danh sách"
        case month = "Lịch tháng"
    }

    @Published var viewMode: ViewMode = .list
    @Published var displayedMonth: Date = Date()
    @Published var selectedDay: Date = Calendar.current.startOfDay(for: Date())
    @Published var quickInputText: String = ""
    @Published var isParsing: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var editingMeeting: ScheduledMeeting? = nil
    @Published var showICSManagerPopover: Bool = false
    @Published var newFeedName: String = ""
    @Published var newFeedURL: String = ""
    @Published var showPastMeetings: Bool = false
    @Published var statusNote: String = ""
}

struct MeetingScheduleView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = MeetingScheduleVM()

    private var now: Date { Date() }

    private var conflictsMap: [UUID: [MeetingScheduleEngine.ScheduleConflict]] {
        app.scheduledConflictsMap
    }

    private var upcomingMeetings: [ScheduledMeeting] {
        app.scheduledMeetings
            .filter { $0.status != .completed && $0.status != .skipped && $0.endAt >= now.addingTimeInterval(-1800) }
            .sorted { $0.startAt < $1.startAt }
    }

    private var pastMeetings: [ScheduledMeeting] {
        app.scheduledMeetings
            .filter { $0.status == .completed || $0.status == .skipped || $0.endAt < now.addingTimeInterval(-1800) }
            .sorted { $0.startAt > $1.startAt }
    }

    private var conflictMeetingCount: Int {
        upcomingMeetings.filter { !(conflictsMap[$0.id] ?? []).isEmpty }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerAndSyncBar
                quickIngestCard
                if conflictMeetingCount > 0 {
                    conflictRadarCard
                }
                if vm.viewMode == .month {
                    monthCalendarSection
                } else {
                    scheduleTimelineSection
                }
            }
            .padding(18)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .overlay {
            if vm.isDropTargeted {
                ZStack {
                    Color(hex: "#1E40AF").opacity(0.08)
                    VStack(spacing: 10) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundColor(Color(hex: "#1E40AF"))
                        Text("Thả ảnh chụp lịch họp, file .ics hoặc link họp vào đây")
                            .font(.headline)
                            .foregroundColor(GodaTheme.navy)
                        Text("GODA MiT sẽ tự OCR / phân tích giờ họp, phát hiện trùng lịch và cài nhắc họp")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                            .foregroundColor(Color(hex: "#C9853E"))
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image, .url, .plainText], isTargeted: $vm.isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .sheet(item: $vm.editingMeeting) { item in
            ScheduledMeetingEditorSheet(
                initial: item,
                allMeetings: app.scheduledMeetings
            ) { saved in
                app.upsertScheduledMeeting(saved)
                app.showToast("Đã lưu lịch họp \"\(saved.title)\"")
            }
        }
    }

    // MARK: - Header & Calendar Sync Strip

    private var headerAndSyncBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Label("Lịch họp thông minh — GODA MiT", systemImage: "calendar.badge.clock")
                            .font(.title3.bold())
                            .foregroundColor(GodaTheme.navy)
                        Text("\(upcomingMeetings.count) sắp tới")
                            .font(.caption2.bold())
                            .foregroundColor(Color(hex: "#1E40AF"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(hex: "#EFF6FF"), in: Capsule())
                        if conflictMeetingCount > 0 {
                            Label("\(conflictMeetingCount) lịch trùng", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.bold())
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.red, in: Capsule())
                        }
                    }
                    Text("Nhận lịch từ link, đoạn chat, ảnh chụp màn hình hoặc đồng bộ trực tiếp Lịch Outlook & Google — tự phát hiện xung đột, nhắc họp, mở link & ghi âm tự động.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if app.isSyncingCalendars {
                    ProgressView().scaleEffect(0.65).frame(width: 16, height: 16)
                }

                // View Mode Switcher: Danh sách | Lịch tháng
                HStack(spacing: 4) {
                    ForEach(MeetingScheduleVM.ViewMode.allCases, id: \.self) { mode in
                        let selected = vm.viewMode == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                vm.viewMode = mode
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode == .month ? "calendar" : "list.bullet")
                                    .font(.caption2)
                                Text(mode.rawValue)
                                    .font(.caption.bold())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(selected ? Color(hex: "#1E40AF") : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundColor(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task { _ = await app.syncOutlookWebCalendar() }
                } label: {
                    Label("Đọc Lịch Outlook (đã login)", systemImage: "envelope.badge.shield.half.filled")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#0078D4"))
                .controlSize(.small)
                .disabled(app.isSyncingCalendars)
                .help("Đọc trực tiếp lịch họp từ tab Outlook công ty đang đăng nhập trong GODA Chat — KHÔNG cần link public hay quyền IT!")

                Button {
                    app.config.enableAppleCalendarSync = true
                    app.saveConfig()
                    Task { await app.syncAllCalendars(includeApple: true) }
                } label: {
                    Label("Lịch Mac (Google/Outlook)", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
                .controlSize(.small)
                .disabled(app.isSyncingCalendars)
                .help("Kéo tự động tất cả sự kiện từ ứng dụng Lịch macOS (bao gồm Google Calendar & Outlook/Microsoft 365 đã kết nối trong Cài đặt Mac)")

                Button {
                    vm.showICSManagerPopover.toggle()
                } label: {
                    Label("Link ICS (\(app.config.calendarFeeds.count))", systemImage: "link.circle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $vm.showICSManagerPopover) {
                    icsFeedsPopover
                }

                Button {
                    _ = app.scanChatForScheduledMeetings()
                } label: {
                    Label("Quét từ Chat/Email", systemImage: "text.magnifyingglass")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Tự động tìm lời mời họp có ngày/giờ rõ ràng trong tin nhắn Zalo, FPT Chat, Outlook gần đây")

                Spacer()

                Toggle("Tự đồng bộ 15p", isOn: $app.config.enableAppleCalendarSync)
                    .font(.caption)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .onChange(of: app.config.enableAppleCalendarSync) { _, _ in app.saveConfig() }
            }
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.14)))
    }

    // MARK: - Smart Quick-Ingest Card (Paste Chat / Link / Screenshot OCR / .ics)

    private var quickIngestCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Nhận lịch họp nhanh (Dán Chat / Link / Ảnh chụp màn hình / File .ics)", systemImage: "sparkles.rectangle.stack")
                    .font(.subheadline.bold())
                    .foregroundColor(Color(hex: "#C9853E"))
                Spacer()
                if vm.isParsing {
                    HStack(spacing: 5) {
                        ProgressView().scaleEffect(0.55).frame(width: 12, height: 12)
                        Text("Đang phân tích lịch…").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }

            TextEditor(text: $vm.quickInputText)
                .font(.system(size: 12.5))
                .frame(height: 68)
                .padding(6)
                .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(hex: "#C9853E").opacity(0.4), lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if vm.quickInputText.isEmpty {
                        Text("Ví dụ: \"Mai 9h30-10h30 họp chốt YEP 2026 với chị Dương qua Google Meet https://meet.google.com/abc-defg-hij\" — hoặc bấm Dán ảnh chụp (⌘V) / kéo thả ảnh lịch họp vào đây…")
                            .font(.caption)
                            .foregroundColor(.secondary.opacity(0.75))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }

            HStack(spacing: 8) {
                Button {
                    Task { await parseTextInput(source: .manual) }
                } label: {
                    Label("Phân tích & Thêm lịch (AI)", systemImage: "wand.and.stars")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
                .disabled(vm.isParsing || vm.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { await pasteScreenshotFromClipboard() }
                } label: {
                    Label("Dán ảnh chụp (⌘V)", systemImage: "camera.viewfinder")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(vm.isParsing)
                .help("Chụp màn hình lịch họp / tin nhắn mời họp (⌘⇧⌃4) rồi bấm nút này — Apple Vision OCR + AI tự đọc ngày giờ & link!")

                Button {
                    pickScreenshotOrICSFile()
                } label: {
                    Label("Chọn ảnh / .ics", systemImage: "doc.badge.plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(vm.isParsing)

                Spacer()

                Button {
                    let start = nextCleanHalfHour()
                    vm.editingMeeting = ScheduledMeeting(
                        title: "Cuộc họp mới",
                        startAt: start,
                        endAt: start.addingTimeInterval(3600),
                        remindBeforeMinutes: app.config.defaultMeetingRemindMinutes
                    )
                } label: {
                    Label("Tạo tay", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !vm.statusNote.isEmpty {
                Text(vm.statusNote)
                    .font(.caption2)
                    .foregroundColor(Color(hex: "#1E40AF"))
            }
        }
        .padding(14)
        .background(GodaTheme.goldTint.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(GodaTheme.gold.opacity(0.55), lineWidth: 1))
    }

    // MARK: - Conflict Radar Card

    private var conflictRadarCard: some View {
        let conflicting = upcomingMeetings.filter { !(conflictsMap[$0.id] ?? []).isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Cảnh báo xung đột lịch họp (\(conflicting.count) cuộc họp bị trùng giờ)", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
                    .foregroundColor(.red)
                Spacer()
            }
            ForEach(conflicting.prefix(4)) { m in
                let confs = conflictsMap[m.id] ?? []
                let slots = MeetingScheduleEngine.suggestFreeSlots(for: m, against: app.scheduledMeetings, now: now, limit: 2)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(formatDayTimeRange(m.startAt, m.endAt))
                            .font(.caption.bold().monospaced())
                            .foregroundColor(.red)
                        Text(m.title)
                            .font(.caption.bold())
                            .lineLimit(1)
                        if let first = confs.first {
                            Text("trùng \(first.overlapMinutes)p với \"\(first.otherTitle)\" (\(first.otherRangeText))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if !slots.isEmpty {
                        HStack(spacing: 6) {
                            Text("Gợi ý dời sang:")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            ForEach(slots) { slot in
                                Button(slot.label) {
                                    var moved = m
                                    moved.startAt = slot.startAt
                                    moved.endAt = slot.endAt
                                    moved.remindedPre = false
                                    moved.remindedStart = false
                                    app.upsertScheduledMeeting(moved)
                                    app.showToast("Đã dời \"\(m.title)\" sang \(slot.label)")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.32), lineWidth: 1))
    }

    // MARK: - Monthly Calendar Grid View (Full Month Overview + Selected Day Detail)

    private var monthCalendarSection: some View {
        let cal = Calendar.current
        let monthTitle = formatMonthTitle(vm.displayedMonth)
        let days = buildMonthGridDays(for: vm.displayedMonth)
        let monthMeetings = app.scheduledMeetings.filter {
            cal.isDate($0.startAt, equalTo: vm.displayedMonth, toGranularity: .month)
        }
        let selectedDayMeetings = app.scheduledMeetings
            .filter { cal.isDate($0.startAt, inSameDayAs: vm.selectedDay) }
            .sorted { $0.startAt < $1.startAt }
        let weekdays = ["Thứ 2", "Thứ 3", "Thứ 4", "Thứ 5", "Thứ 6", "Thứ 7", "Chủ Nhật"]

        return VStack(alignment: .leading, spacing: 14) {
            // Month navigation toolbar
            HStack(spacing: 10) {
                Button {
                    if let prev = cal.date(byAdding: .month, value: -1, to: vm.displayedMonth) {
                        vm.displayedMonth = prev
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.bold())
                        .padding(6)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Text(monthTitle)
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                    .frame(minWidth: 140)

                Button {
                    if let next = cal.date(byAdding: .month, value: 1, to: vm.displayedMonth) {
                        vm.displayedMonth = next
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .padding(6)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button("Hôm nay") {
                    vm.displayedMonth = Date()
                    vm.selectedDay = cal.startOfDay(for: Date())
                }
                .controlSize(.small)

                Text("\(monthMeetings.count) cuộc họp trong tháng")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button {
                    var comps = cal.dateComponents([.year, .month, .day], from: vm.selectedDay)
                    comps.hour = 9; comps.minute = 0
                    let s = cal.date(from: comps) ?? Date()
                    vm.editingMeeting = ScheduledMeeting(
                        title: "Cuộc họp mới",
                        startAt: s,
                        endAt: s.addingTimeInterval(3600),
                        remindBeforeMinutes: app.config.defaultMeetingRemindMinutes
                    )
                } label: {
                    Label("+ Thêm lịch ngày \(formatFullDay(vm.selectedDay))", systemImage: "plus.circle.fill")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
            }

            // 7-column calendar grid
            VStack(spacing: 0) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(weekdays, id: \.self) { wd in
                        Text(wd)
                            .font(.caption2.bold())
                            .foregroundColor(wd == "Chủ Nhật" ? Color(hex: "#C9853E") : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.75))
                            .overlay(Rectangle().stroke(Color.secondary.opacity(0.12), lineWidth: 0.5))
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(days, id: \.self) { day in
                        let inMonth = cal.isDate(day, equalTo: vm.displayedMonth, toGranularity: .month)
                        let isToday = cal.isDateInToday(day)
                        let isSelected = cal.isDate(day, inSameDayAs: vm.selectedDay)
                        let dayEvents = app.scheduledMeetings
                            .filter { cal.isDate($0.startAt, inSameDayAs: day) }
                            .sorted { $0.startAt < $1.startAt }
                        let hasDayConflict = dayEvents.contains { !(conflictsMap[$0.id] ?? []).isEmpty }

                        Button {
                            vm.selectedDay = day
                            if !inMonth { vm.displayedMonth = day }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Text("\(cal.component(.day, from: day))")
                                        .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium))
                                        .foregroundColor(isToday ? .white : (inMonth ? .primary : .secondary.opacity(0.45)))
                                        .frame(width: 22, height: 22)
                                        .background(isToday ? Color(hex: "#1E40AF") : Color.clear, in: Circle())
                                    Spacer()
                                    if hasDayConflict {
                                        Circle().fill(Color.red).frame(width: 6, height: 6)
                                    }
                                }

                                ForEach(dayEvents.prefix(3)) { ev in
                                    let evConflict = !(conflictsMap[ev.id] ?? []).isEmpty
                                    let pillTint: Color = evConflict
                                        ? .red
                                        : (ev.platform == .msTeams || ev.platform == .googleMeet ? Color(hex: "#1E40AF") : Color(hex: "#C9853E"))
                                    HStack(spacing: 3) {
                                        Text(formatTime(ev.startAt))
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        Text(ev.title)
                                            .font(.system(size: 9.5, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundColor(pillTint)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(pillTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                }

                                if dayEvents.count > 3 {
                                    Text("+\(dayEvents.count - 3) cuộc họp nữa")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(.secondary)
                                }

                                Spacer(minLength: 0)
                            }
                            .padding(5)
                            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                            .background(
                                isSelected
                                    ? Color(hex: "#EFF6FF").opacity(0.85)
                                    : (inMonth ? Color(NSColor.windowBackgroundColor) : Color(NSColor.controlBackgroundColor).opacity(0.35))
                            )
                            .overlay(
                                Rectangle().stroke(
                                    isSelected ? Color(hex: "#1E40AF").opacity(0.75) : Color.secondary.opacity(0.14),
                                    lineWidth: isSelected ? 1.5 : 0.5
                                )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))

            // Selected Day Details Panel
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Chi tiết ngày \(formatFullDay(vm.selectedDay)) (\(selectedDayMeetings.count) cuộc họp)", systemImage: "list.bullet.rectangle")
                        .font(.subheadline.bold())
                        .foregroundColor(GodaTheme.navy)
                    Spacer()
                }
                if selectedDayMeetings.isEmpty {
                    Text("Ngày \(formatFullDay(vm.selectedDay)) hiện chưa có cuộc họp nào — khung giờ trống hoàn toàn.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(selectedDayMeetings) { item in
                        scheduledMeetingRowCard(item, isPast: item.endAt < now.addingTimeInterval(-1800))
                    }
                }
            }
            .padding(12)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func buildMonthGridDays(for monthDate: Date) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // Monday-first Vietnamese calendar
        let comps = cal.dateComponents([.year, .month], from: monthDate)
        guard let firstOfMonth = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else { return [] }
        let weekday = cal.component(.weekday, from: firstOfMonth) // 1=Sun, 2=Mon...7=Sat
        let leadingBlanks = (weekday + 5) % 7 // Mon=0, Tue=1 ... Sun=6
        let totalCells = ((leadingBlanks + range.count + 6) / 7) * 7
        guard let gridStart = cal.date(byAdding: .day, value: -leadingBlanks, to: firstOfMonth) else { return [] }
        return (0..<totalCells).compactMap { cal.date(byAdding: .day, value: $0, to: gridStart) }
    }

    private func formatMonthTitle(_ d: Date) -> String {
        let cal = Calendar.current
        return "Tháng \(cal.component(.month, from: d)) / \(cal.component(.year, from: d))"
    }

    private func formatFullDay(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "dd/MM/yyyy"; return f.string(from: d)
    }

    // MARK: - Schedule Timeline

    private var scheduleTimelineSection: some View {
        let cal = Calendar.current
        let today = upcomingMeetings.filter { cal.isDateInToday($0.startAt) }
        let tomorrow = upcomingMeetings.filter { cal.isDateInTomorrow($0.startAt) }
        let later = upcomingMeetings.filter { !cal.isDateInToday($0.startAt) && !cal.isDateInTomorrow($0.startAt) }

        return VStack(alignment: .leading, spacing: 14) {
            if upcomingMeetings.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 36))
                        .foregroundColor(Color(hex: "#1E40AF").opacity(0.55))
                    Text("Chưa có lịch họp sắp tới")
                        .font(.headline)
                    Text("Dán đoạn chat mời họp, dán ảnh chụp màn hình (⌘V), đồng bộ Lịch Mac (Google/Outlook) hoặc bấm Quét lịch từ Chat/Email ở trên.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                if !today.isEmpty {
                    meetingGroupSection(title: "Hôm nay (\(today.count))", tint: Color(hex: "#1E40AF"), items: today)
                }
                if !tomorrow.isEmpty {
                    meetingGroupSection(title: "Ngày mai (\(tomorrow.count))", tint: Color(hex: "#C9853E"), items: tomorrow)
                }
                if !later.isEmpty {
                    meetingGroupSection(title: "Sắp tới (\(later.count))", tint: .secondary, items: later)
                }
            }

            if !pastMeetings.isEmpty {
                DisclosureGroup(isExpanded: $vm.showPastMeetings) {
                    VStack(spacing: 8) {
                        ForEach(pastMeetings.prefix(15)) { m in
                            scheduledMeetingRowCard(m, isPast: true)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Đã qua / Hoàn thành (\(pastMeetings.count))")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func meetingGroupSection(title: String, tint: Color, items: [ScheduledMeeting]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.bold())
                .foregroundColor(tint)
                .textCase(.uppercase)
            ForEach(items) { item in
                scheduledMeetingRowCard(item, isPast: false)
            }
        }
    }

    private func scheduledMeetingRowCard(_ item: ScheduledMeeting, isPast: Bool) -> some View {
        let conflicts = conflictsMap[item.id] ?? []
        let hasConflict = !conflicts.isEmpty && !isPast
        let minsUntil = Int(ceil(item.startAt.timeIntervalSince(now) / 60.0))
        let isLiveNow = item.startAt <= now && item.endAt >= now

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                // Time column
                VStack(alignment: .leading, spacing: 2) {
                    Text(formatTime(item.startAt))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(isLiveNow ? .red : (hasConflict ? .red : GodaTheme.navy))
                    Text("→ \(formatTime(item.endAt))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(formatShortDay(item.startAt))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .frame(width: 68, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        if isLiveNow {
                            Text("ĐANG DIỄN RA")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.red, in: Capsule())
                        } else if !isPast && minsUntil > 0 && minsUntil <= 180 {
                            Text(minsUntil >= 60 ? "Còn \(minsUntil / 60)g\(minsUntil % 60)p" : "Còn \(minsUntil) phút")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(minsUntil <= 15 ? .white : Color(hex: "#1E40AF"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(minsUntil <= 15 ? Color(hex: "#C9853E") : Color(hex: "#EFF6FF"), in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        Label(item.platform.rawValue, systemImage: item.platform.symbolName)
                            .font(.caption2.bold())
                            .foregroundColor(Color(hex: "#1E40AF"))
                        Label(item.calendarName ?? item.source.rawValue, systemImage: item.source.symbolName)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if !item.attendees.isEmpty {
                            Label(item.attendees, systemImage: "person.2")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if let urlStr = item.meetingURL, !urlStr.isEmpty {
                        Text(urlStr)
                            .font(.caption2)
                            .foregroundColor(.blue)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if hasConflict, let c = conflicts.first {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.red)
                                .font(.caption2)
                            Text("Trùng \(c.overlapMinutes)p với \"\(c.otherTitle)\" (\(c.otherRangeText))")
                                .font(.caption2.bold())
                                .foregroundColor(.red)
                        }
                    }
                }
            }

            if !isPast {
                Divider()
                HStack(spacing: 10) {
                    Picker("Nhắc:", selection: Binding(
                        get: { item.remindBeforeMinutes },
                        set: { val in
                            var copy = item
                            copy.remindBeforeMinutes = val
                            copy.remindedPre = false
                            app.upsertScheduledMeeting(copy)
                        }
                    )) {
                        Text("Tắt nhắc").tag(0)
                        Text("Trước 5p").tag(5)
                        Text("Trước 10p").tag(10)
                        Text("Trước 15p").tag(15)
                        Text("Trước 30p").tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 96)
                    .controlSize(.mini)

                    Toggle("Tự mở & ghi âm", isOn: Binding(
                        get: { item.autoOpenAndRecord },
                        set: { val in
                            var copy = item
                            copy.autoOpenAndRecord = val
                            if !val { copy.attendeeAbsentAutoBrief = false }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.caption2)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help("Đến giờ họp tự mở link họp & bật ghi âm GODA MiT")

                    Toggle("Họp thay & viết biên bản", isOn: Binding(
                        get: { item.attendeeAbsentAutoBrief },
                        set: { val in
                            var copy = item
                            copy.attendeeAbsentAutoBrief = val
                            if val { copy.autoOpenAndRecord = true }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.caption2)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help("Chế độ vắng mặt: đến giờ tự mở link, ghi âm âm thanh hệ thống, hết giờ tự dừng, chép lời & AI tự soạn biên bản gửi thông báo (lưu ý: nếu phòng họp yêu cầu duyệt vào phòng, cần có phiên trình duyệt đã login)")

                    Spacer()

                    Button {
                        app.joinAndRecordScheduledMeeting(item, absentMode: item.attendeeAbsentAutoBrief)
                    } label: {
                        Label("Vào họp & Ghi âm", systemImage: "video.badge.waveform")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#1E40AF"))
                    .controlSize(.mini)

                    if item.source != .appleCalendar {
                        Button {
                            Task {
                                let res = await MeetingScheduleEngine.pushToAppleCalendar(item)
                                app.showToast(res.message)
                            }
                        } label: {
                            Image(systemName: "calendar.badge.plus")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Đẩy lịch họp này vào Lịch macOS (đồng bộ sang Google/Outlook Calendar)")
                    }

                    Button {
                        vm.editingMeeting = item
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Chỉnh sửa lịch họp")

                    Button(role: .destructive) {
                        app.deleteScheduledMeeting(item.id)
                        app.showToast("Đã xóa lịch họp \"\(item.title)\"")
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Xóa lịch họp")
                }
            } else {
                HStack {
                    if let linkedID = item.linkedMeetingRecordID {
                        Button("Mở biên bản đã ghi") {
                            app.pendingOpenMeetingID = linkedID
                            app.openMeetingsScheduleTab = false
                        }
                        .controlSize(.mini)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        app.deleteScheduledMeeting(item.id)
                    } label: {
                        Label("Xóa", systemImage: "trash").font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(12)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(hasConflict ? Color.red.opacity(0.55) : (isLiveNow ? Color(hex: "#C9853E").opacity(0.7) : Color.secondary.opacity(0.16)), lineWidth: hasConflict || isLiveNow ? 1.5 : 1)
        )
        .opacity(isPast ? 0.72 : 1.0)
    }

    // MARK: - ICS Feed Popover (Outlook & Google Calendar .ics URLs)

    private var icsFeedsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Đồng bộ link ICS (Outlook / Google Calendar)", systemImage: "calendar.badge.clock")
                .font(.headline)
                .foregroundColor(GodaTheme.navy)
            Text("Dán link `.ics` (Outlook Web › Cài đặt › Lịch › Chia sẻ lịch › Xuất bản ICS, hoặc Google Calendar › Địa chỉ bí mật dạng iCal). GODA Chat tự kéo lịch mới mỗi 15 phút.")
                .font(.caption)
                .foregroundColor(.secondary)

            Divider()

            HStack(spacing: 6) {
                TextField("Tên (vd: Outlook Công ty)", text: $vm.newFeedName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                TextField("https://...basic.ics hoặc webcal://...", text: $vm.newFeedURL)
                    .textFieldStyle(.roundedBorder)
                Button("Thêm") {
                    let name = vm.newFeedName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let url = vm.newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { return }
                    let feed = CalendarFeedSource(name: name.isEmpty ? "Lịch ICS" : name, icsURL: url)
                    app.config.calendarFeeds.append(feed)
                    app.saveConfig()
                    vm.newFeedName = ""
                    vm.newFeedURL = ""
                    Task { await app.syncAllCalendars() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
                .controlSize(.small)
                .disabled(vm.newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !app.config.calendarFeeds.isEmpty {
                VStack(spacing: 6) {
                    ForEach(app.config.calendarFeeds) { feed in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { feed.enabled },
                                set: { val in
                                    if let idx = app.config.calendarFeeds.firstIndex(where: { $0.id == feed.id }) {
                                        app.config.calendarFeeds[idx].enabled = val
                                        app.saveConfig()
                                    }
                                }
                            ))
                            .labelsHidden()
                            .controlSize(.mini)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(feed.name).font(.caption.bold())
                                Text(feed.icsURL).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                app.config.calendarFeeds.removeAll(where: { $0.id == feed.id })
                                app.saveConfig()
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(6)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Đồng bộ ngay") {
                    Task { await app.syncAllCalendars() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.small)
                .disabled(app.isSyncingCalendars)
            }
        }
        .padding(14)
        .frame(width: 470)
    }

    // MARK: - Actions (Parse Text, Clipboard OCR, Drop Files/.ics)

    private func parseTextInput(source: ScheduledMeetingSource) async {
        let txt = vm.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        vm.isParsing = true
        vm.statusNote = ""
        defer { vm.isParsing = false }
        let allowCloud = app.config.aiSettings.godaMitDefaultAIMode.isCloud || app.config.aiSettings.allowFallbackToCloud
        let parsed = await MeetingScheduleEngine.parseMeetingInviteWithAI(
            text: txt,
            referenceDate: Date(),
            source: source,
            settings: app.config.aiSettings,
            allowCloud: allowCloud,
            defaultRemindMinutes: app.config.defaultMeetingRemindMinutes
        )
        vm.quickInputText = ""
        vm.editingMeeting = parsed
    }

    private func pasteScreenshotFromClipboard() async {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb) {
            vm.isParsing = true
            vm.statusNote = "Đang đọc ảnh chụp màn hình bằng Apple Vision OCR…"
            let ocr = await Task.detached(priority: .userInitiated) {
                MeetingScheduleEngine.extractTextFromImage(img)
            }.value
            vm.isParsing = false
            guard !ocr.isEmpty else {
                vm.statusNote = "Không đọc được chữ từ ảnh trong clipboard — hãy chụp rõ vùng ngày giờ & tiêu đề."
                return
            }
            vm.quickInputText = ocr
            vm.statusNote = "Đã đọc OCR từ ảnh chụp (\(ocr.count) ký tự) — đang phân tích lịch họp…"
            await parseTextInput(source: .screenshot)
            vm.statusNote = ""
            return
        }
        if let str = pb.string(forType: .string), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            vm.quickInputText = str
            await parseTextInput(source: .manual)
            return
        }
        app.showToast("Clipboard chưa có ảnh chụp màn hình hoặc văn bản mời họp")
    }

    private func pickScreenshotOrICSFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "ics") ?? .data]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            Task { await ingestLocalFile(url) }
        }
    }

    private func ingestLocalFile(_ url: URL) async {
        let ext = url.pathExtension.lowercased()
        if ext == "ics" {
            let rawOpt = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
            guard let raw = rawOpt else {
                app.showToast("Không đọc được file .ics")
                return
            }
            let parsed = MeetingScheduleEngine.parseICS(
                raw,
                calendarName: url.deletingPathExtension().lastPathComponent,
                defaultRemindMinutes: app.config.defaultMeetingRemindMinutes
            )
            if parsed.isEmpty {
                app.showToast("Không tìm thấy sự kiện họp trong file .ics này")
            } else if parsed.count == 1 {
                vm.editingMeeting = parsed[0]
            } else {
                let merged = MeetingScheduleEngine.mergeSyncedMeetings(existing: app.scheduledMeetings, incoming: parsed)
                app.scheduledMeetings = merged
                DatabaseStore.shared.saveScheduledMeetings(merged)
                app.showToast("Đã nhập \(parsed.count) cuộc họp từ file .ics!")
            }
            return
        }

        vm.isParsing = true
        vm.statusNote = "Đang chạy OCR trên ảnh \(url.lastPathComponent)…"
        let ocr = await Task.detached(priority: .userInitiated) {
            MeetingScheduleEngine.extractTextFromImageURL(url)
        }.value
        vm.isParsing = false
        guard !ocr.isEmpty else {
            vm.statusNote = "Không đọc được chữ từ ảnh này."
            return
        }
        vm.quickInputText = ocr
        await parseTextInput(source: .screenshot)
        vm.statusNote = ""
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        var handled = false
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = {
                        if let u = item as? URL { return u }
                        if let d = item as? Data { return URL(dataRepresentation: d, relativeTo: nil) }
                        if let s = item as? String { return URL(string: s) }
                        return nil
                    }()
                    guard let fileURL = url, fileURL.isFileURL else { return }
                    Task { @MainActor in await self.ingestLocalFile(fileURL) }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                p.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let s: String? = (item as? URL)?.absoluteString ?? (item as? String)
                    guard let s, !s.isEmpty else { return }
                    Task { @MainActor in
                        self.vm.quickInputText = s
                        await self.parseTextInput(source: .manual)
                    }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                p.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let s: String? = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    Task { @MainActor in
                        self.vm.quickInputText = s
                        await self.parseTextInput(source: .manual)
                    }
                }
            }
        }
        return handled
    }

    // MARK: - Date Formatting Helpers

    private func nextCleanHalfHour() -> Date {
        let now = Date()
        let cal = Calendar.current
        let mins = cal.component(.minute, from: now)
        let add = mins < 30 ? (30 - mins) : (60 - mins)
        return cal.date(byAdding: .minute, value: add, to: now) ?? now.addingTimeInterval(1800)
    }

    private func formatTime(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    private func formatShortDay(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Hôm nay" }
        if cal.isDateInTomorrow(d) { return "Ngày mai" }
        let f = DateFormatter(); f.dateFormat = "dd/MM"; return f.string(from: d)
    }

    private func formatDayTimeRange(_ start: Date, _ end: Date) -> String {
        "\(formatShortDay(start)) \(formatTime(start))–\(formatTime(end))"
    }
}

// MARK: - Confirm / Edit Scheduled Meeting Sheet

final class ScheduledMeetingEditorVM: ObservableObject {
    @Published var item: ScheduledMeeting
    init(item: ScheduledMeeting) { self.item = item }
}

struct ScheduledMeetingEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm: ScheduledMeetingEditorVM
    let allMeetings: [ScheduledMeeting]
    let onSave: (ScheduledMeeting) -> Void

    init(initial: ScheduledMeeting, allMeetings: [ScheduledMeeting], onSave: @escaping (ScheduledMeeting) -> Void) {
        _vm = StateObject(wrappedValue: ScheduledMeetingEditorVM(item: initial))
        self.allMeetings = allMeetings
        self.onSave = onSave
    }

    private var previewConflicts: [MeetingScheduleEngine.ScheduleConflict] {
        var list = allMeetings.filter { $0.id != vm.item.id }
        list.append(vm.item)
        return MeetingScheduleEngine.detectConflicts(in: list)[vm.item.id] ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Xác nhận & Lưu lịch họp", systemImage: "calendar.badge.plus")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                Text(vm.item.source.rawValue)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(hex: "#EFF6FF"), in: Capsule())
            }

            if !previewConflicts.isEmpty {
                let slots = MeetingScheduleEngine.suggestFreeSlots(for: vm.item, against: allMeetings, limit: 2)
                VStack(alignment: .leading, spacing: 5) {
                    Label("Cảnh báo trùng giờ với \"\(previewConflicts[0].otherTitle)\" (\(previewConflicts[0].otherRangeText))!", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundColor(.red)
                    if !slots.isEmpty {
                        HStack(spacing: 6) {
                            Text("Đổi nhanh sang giờ trống:")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            ForEach(slots) { slot in
                                Button(slot.label) {
                                    vm.item.startAt = slot.startAt
                                    vm.item.endAt = slot.endAt
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Form {
                TextField("Tiêu đề cuộc họp", text: $vm.item.title)
                DatePicker("Bắt đầu", selection: $vm.item.startAt)
                    .onChange(of: vm.item.startAt) { _, newStart in
                        if vm.item.endAt <= newStart {
                            vm.item.endAt = newStart.addingTimeInterval(3600)
                        }
                    }
                DatePicker("Kết thúc", selection: $vm.item.endAt)
                Picker("Nền tảng", selection: $vm.item.platform) {
                    ForEach(MeetingPlatform.allCases) { p in Text(p.rawValue).tag(p) }
                }
                TextField("Link họp (Meet / Teams / Zoom…)", text: Binding(
                    get: { vm.item.meetingURL ?? "" },
                    set: { v in
                        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                        vm.item.meetingURL = t.isEmpty ? nil : t
                        if !t.isEmpty {
                            vm.item.platform = MeetingScheduleEngine.extractMeetingLink(from: t).platform
                        }
                    }
                ))
                TextField("Người tham dự", text: $vm.item.attendees)
                TextField("Ghi chú / Nội dung chuẩn bị", text: $vm.item.notes)

                Picker("Nhắc trước giờ họp", selection: $vm.item.remindBeforeMinutes) {
                    Text("Tắt nhắc").tag(0)
                    Text("5 phút").tag(5)
                    Text("10 phút").tag(10)
                    Text("15 phút").tag(15)
                    Text("30 phút").tag(30)
                }

                Toggle("Tự mở link họp & bật ghi âm khi đến giờ", isOn: $vm.item.autoOpenAndRecord)
                Toggle("Chế độ vắng mặt: tự họp thay, dừng ghi & AI viết biên bản báo cáo", isOn: $vm.item.attendeeAbsentAutoBrief)
                    .onChange(of: vm.item.attendeeAbsentAutoBrief) { _, val in
                        if val { vm.item.autoOpenAndRecord = true }
                    }
            }

            HStack {
                Spacer()
                Button("Hủy") { dismiss() }
                Button("Lưu lịch họp") {
                    onSave(vm.item)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
                .disabled(vm.item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 520, height: 500)
    }
}
