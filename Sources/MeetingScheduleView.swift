import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MeetingScheduleVM: ObservableObject {
    enum ViewMode: String, CaseIterable {
        case list = "Danh sách"
        case month = "Lịch tháng"
    }

    @Published var viewMode: ViewMode = .month
    @Published var displayedMonth: Date = Date()
    @Published var selectedDay: Date = Calendar.current.startOfDay(for: Date())
    @Published var showQuickIngestEditor: Bool = false
    @Published var quickInputText: String = ""
    @Published var isParsing: Bool = false
    @Published var isDropTargeted: Bool = false
    @Published var editingMeeting: ScheduledMeeting? = nil
    @Published var showICSManagerPopover: Bool = false
    @Published var showAutoJoinPopover: Bool = false
    @Published var newFeedName: String = ""
    @Published var newFeedURL: String = ""
    @Published var showPastMeetings: Bool = false
    @Published var statusNote: String = ""
}

struct MeetingScheduleView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = MeetingScheduleVM()
    @ObservedObject private var sleepGuard = SystemSleepGuard.shared

    private var now: Date { Date() }

    private var fontScale: CGFloat {
        CGFloat(min(1.30, max(0.88, app.config.mitFontScale)))
    }

    private func fs(_ base: CGFloat) -> CGFloat {
        round(base * fontScale * 10) / 10
    }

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
        VStack(spacing: 0) {
            // Clean Single-Row Executive Header + Optional Quick-Ingest Drawer
            VStack(alignment: .leading, spacing: 10) {
                headerAndSyncBar
                AutoJoinBotLiveBanner(bot: app.autoJoinBot)
                if vm.showQuickIngestEditor || !vm.statusNote.isEmpty {
                    quickIngestStrip
                }
                if conflictMeetingCount > 0 && vm.viewMode == .list {
                    conflictRadarCard
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            // Main Workspace: 2-Column Month Calendar (Left Grid + Right Detail Panel) OR Balanced List View
            if vm.viewMode == .month {
                monthTwoColumnWorkspace
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        scheduleTimelineSection
                    }
                    .frame(maxWidth: 1040, alignment: .leading)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(Color(NSColor.controlBackgroundColor).opacity(0.28))
            }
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
                vm.selectedDay = Calendar.current.startOfDay(for: saved.startAt)
                vm.displayedMonth = saved.startAt
                app.showToast("Đã lưu lịch họp \"\(saved.title)\"")
            }
        }
    }

    // MARK: - Unified Notion/Apple-Calendar Top Toolbar (Month Nav + Compact Actions in ONE clean bar)

    private var headerAndSyncBar: some View {
        let cal = Calendar.current
        return HStack(alignment: .center, spacing: 10) {
            if vm.viewMode == .month {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        Button {
                            if let prev = cal.date(byAdding: .month, value: -1, to: vm.displayedMonth) {
                                vm.displayedMonth = prev
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: fs(12), weight: .semibold))
                                .foregroundColor(GodaTheme.navy)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().frame(height: 14)

                        Button {
                            if let next = cal.date(byAdding: .month, value: 1, to: vm.displayedMonth) {
                                vm.displayedMonth = next
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: fs(12), weight: .semibold))
                                .foregroundColor(GodaTheme.navy)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.2)))

                    Button("Hôm nay") {
                        vm.displayedMonth = Date()
                        vm.selectedDay = cal.startOfDay(for: Date())
                    }
                    .font(.system(size: fs(11.5), weight: .semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Text(formatMonthTitle(vm.displayedMonth))
                        .font(.system(size: fs(19), weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                        .padding(.leading, 4)
                }
            } else {
                Text("Lịch họp sắp tới")
                    .font(.system(size: fs(19), weight: .bold))
                    .foregroundColor(GodaTheme.navy)
            }

            if upcomingMeetings.count > 0 {
                Text("\(upcomingMeetings.count) sắp tới")
                    .font(.system(size: fs(10.5), weight: .semibold))
                    .foregroundColor(GodaTheme.royalBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(hex: "#EFF6FF"), in: Capsule())
            }
            if conflictMeetingCount > 0 {
                Label("\(conflictMeetingCount) trùng", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: fs(10.5), weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red, in: Capsule())
            }
            if sleepGuard.isPreventingSleep {
                Label("Chống ngủ", systemImage: "bolt.shield.fill")
                    .font(.system(size: fs(10.5), weight: .semibold))
                    .foregroundColor(GodaTheme.goldText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(GodaTheme.goldTint, in: Capsule())
                    .overlay(Capsule().stroke(GodaTheme.goldHover.opacity(0.45), lineWidth: 0.7))
                    .help(sleepGuard.activeReasonLabel)
            }
            if app.isSyncingCalendars || vm.isParsing {
                ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
            }

            Spacer(minLength: 8)

            // Grouped Calendar Sync Menu
            Menu {
                Button {
                    Task { _ = await app.syncOutlookWebCalendar() }
                } label: {
                    Label("Đọc Lịch Outlook (tab đã đăng nhập)", systemImage: "envelope.badge.shield.half.filled")
                }
                Button {
                    app.config.enableAppleCalendarSync = true
                    app.saveConfig()
                    Task { await app.syncAllCalendars(includeApple: true) }
                } label: {
                    Label("Đồng bộ Lịch Mac (Google / Outlook)", systemImage: "arrow.triangle.2.circlepath")
                }
                Button {
                    _ = app.scanChatForScheduledMeetings()
                } label: {
                    Label("Quét link họp từ Chat & Email", systemImage: "text.magnifyingglass")
                }
                Divider()
                Button {
                    vm.showICSManagerPopover = true
                } label: {
                    Label("Quản lý Link ICS (\(app.config.calendarFeeds.count))…", systemImage: "link.circle")
                }
                Toggle("Tự đồng bộ mỗi 15 phút", isOn: $app.config.enableAppleCalendarSync)
                    .onChange(of: app.config.enableAppleCalendarSync) { _, _ in app.saveConfig() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: fs(11), weight: .semibold))
                    Text("Đồng bộ")
                        .font(.system(size: fs(11.5), weight: .semibold))
                }
                .foregroundColor(GodaTheme.navy)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.2)))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .popover(isPresented: $vm.showICSManagerPopover) {
                icsFeedsPopover
            }

            Button {
                vm.showAutoJoinPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.wave.2.fill")
                        .font(.system(size: fs(10.5)))
                        .foregroundColor(GodaTheme.goldBronze)
                    Text("Bot họp")
                        .font(.system(size: fs(11.5), weight: .semibold))
                        .foregroundColor(GodaTheme.navy)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(GodaTheme.goldTint.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(GodaTheme.gold.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $vm.showAutoJoinPopover) {
                autoJoinSettingsPopover
            }
            .help("Cấu hình Bot tự bấm Join, chống ngủ máy và đăng nhập sẵn Webex / Meet / Teams")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    vm.showQuickIngestEditor.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: fs(10.5)))
                    Text("Dán / Ảnh")
                        .font(.system(size: fs(11.5), weight: .semibold))
                }
                .foregroundColor(vm.showQuickIngestEditor ? .white : GodaTheme.navy)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(vm.showQuickIngestEditor ? GodaTheme.goldBronze : Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(vm.showQuickIngestEditor ? GodaTheme.goldBronze : Color.secondary.opacity(0.2)))
            }
            .buttonStyle(.plain)
            .help("Dán đoạn chat, link họp, ảnh chụp màn hình hoặc file .ics để AI tự tạo lịch")

            // Desktop Typography Scaler (A- | 100% | A+)
            HStack(spacing: 2) {
                Button {
                    app.config.mitFontScale = max(0.88, round((app.config.mitFontScale - 0.08) * 100) / 100)
                    app.saveConfig()
                } label: {
                    Text("A-").font(.system(size: 10.5, weight: .bold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                Button {
                    app.config.mitFontScale = 1.0
                    app.saveConfig()
                } label: {
                    Text("\(Int(round(app.config.mitFontScale * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(GodaTheme.navy)
                        .frame(minWidth: 34)
                }
                .buttonStyle(.plain)
                Button {
                    app.config.mitFontScale = min(1.30, round((app.config.mitFontScale + 0.08) * 100) / 100)
                    app.saveConfig()
                } label: {
                    Text("A+").font(.system(size: 11, weight: .bold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.2)))

            // Segmented View Mode Switcher: Tháng | Danh sách
            HStack(spacing: 2) {
                ForEach([MeetingScheduleVM.ViewMode.month, .list], id: \.self) { mode in
                    let selected = vm.viewMode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            vm.viewMode = mode
                        }
                    } label: {
                        Text(mode == .month ? "Tháng" : "Danh sách")
                            .font(.system(size: fs(11.5), weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(selected ? GodaTheme.navy : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundColor(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))

            Button {
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: vm.selectedDay)
                comps.hour = 9; comps.minute = 0
                let start = Calendar.current.date(from: comps) ?? nextCleanHalfHour()
                vm.editingMeeting = ScheduledMeeting(
                    title: "Cuộc họp mới",
                    startAt: start,
                    endAt: start.addingTimeInterval(3600),
                    remindBeforeMinutes: app.config.defaultMeetingRemindMinutes
                )
            } label: {
                Label("Thêm", systemImage: "plus")
                    .font(.system(size: fs(11.5), weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(GodaTheme.royalBlue, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Compact Collapsible Quick-Ingest Strip

    private var quickIngestStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.showQuickIngestEditor.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.caption.bold())
                            .foregroundColor(Color(hex: "#C9853E"))
                        Text("Nhận lịch nhanh (Dán Chat / Link / Ảnh chụp / .ics)")
                            .font(.caption.bold())
                            .foregroundColor(GodaTheme.navy)
                        Image(systemName: vm.showQuickIngestEditor ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    Task { await pasteScreenshotFromClipboard() }
                } label: {
                    Label("Dán ảnh (⌘V)", systemImage: "camera.viewfinder")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(vm.isParsing)

                Button {
                    pickScreenshotOrICSFile()
                } label: {
                    Label("Chọn ảnh / .ics", systemImage: "doc.badge.plus")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(vm.isParsing)

                Button {
                    var comps = Calendar.current.dateComponents([.year, .month, .day], from: vm.selectedDay)
                    comps.hour = 9; comps.minute = 0
                    let start = Calendar.current.date(from: comps) ?? nextCleanHalfHour()
                    vm.editingMeeting = ScheduledMeeting(
                        title: "Cuộc họp mới",
                        startAt: start,
                        endAt: start.addingTimeInterval(3600),
                        remindBeforeMinutes: app.config.defaultMeetingRemindMinutes
                    )
                } label: {
                    Label("Tạo tay", systemImage: "plus")
                        .font(.caption2.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#C9853E"))
                .controlSize(.mini)
            }

            if vm.showQuickIngestEditor {
                HStack(alignment: .bottom, spacing: 8) {
                    TextEditor(text: $vm.quickInputText)
                        .font(.system(size: 12.5))
                        .frame(height: 54)
                        .padding(5)
                        .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: "#C9853E").opacity(0.45), lineWidth: 1))
                        .overlay(alignment: .topLeading) {
                            if vm.quickInputText.isEmpty {
                                Text("Dán đoạn chat mời họp hoặc link Google Meet / MS Teams / Zoom (vd: \"Mai 9h30 họp chốt YEP với chị Dương https://meet.google.com/...\")")
                                    .font(.caption2)
                                    .foregroundColor(.secondary.opacity(0.8))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }

                    Button {
                        Task { await parseTextInput(source: .manual) }
                    } label: {
                        Label("Phân tích AI", systemImage: "wand.and.stars")
                            .font(.caption.bold())
                            .frame(height: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#C9853E"))
                    .controlSize(.small)
                    .disabled(vm.isParsing || vm.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !vm.statusNote.isEmpty {
                Text(vm.statusNote)
                    .font(.caption2)
                    .foregroundColor(Color(hex: "#1E40AF"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(GodaTheme.goldTint.opacity(0.42), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(GodaTheme.gold.opacity(0.48), lineWidth: 1))
    }

    // MARK: - Full-Bleed Edge-to-Edge Apple/Notion-Calendar Month Workspace (ZERO dead whitespace!)

    private var monthTwoColumnWorkspace: some View {
        let days = buildMonthGridDays(for: vm.displayedMonth)
        let weekCount = max(1, days.count / 7)
        let weekdays = ["Thứ 2", "Thứ 3", "Thứ 4", "Thứ 5", "Thứ 6", "Thứ 7", "Chủ nhật"]

        return HStack(spacing: 0) {
            // LEFT COLUMN: Full-bleed edge-to-edge hairline Calendar filling 100% height!
            GeometryReader { geo in
                let headerH: CGFloat = 34
                let footerH: CGFloat = 30
                let rowH = max(92, floor((geo.size.height - headerH - footerH) / CGFloat(weekCount)))

                VStack(spacing: 0) {
                    // Crisp Weekday Header Strip
                    HStack(spacing: 0) {
                        ForEach(Array(weekdays.enumerated()), id: \.offset) { idx, wd in
                            let isWeekend = idx >= 5
                            Text(wd)
                                .font(.system(size: fs(11.5), weight: .semibold))
                                .foregroundColor(isWeekend ? GodaTheme.goldText : Color(hex: "#64748B"))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.trailing, 10)
                                .frame(height: headerH)
                                .background(isWeekend ? Color(hex: "#FAF9F6") : Color(NSColor.windowBackgroundColor))
                                .overlay(alignment: .trailing) {
                                    if idx < 6 { Rectangle().fill(Color(hex: "#E2E8F0")).frame(width: 0.5) }
                                }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color(hex: "#CBD5E1")).frame(height: 0.75)
                    }

                    // Full-Height Edge-to-Edge Hairline Week Rows
                    VStack(spacing: 0) {
                        ForEach(0..<weekCount, id: \.self) { wk in
                            HStack(spacing: 0) {
                                ForEach(0..<7, id: \.self) { col in
                                    let idx = wk * 7 + col
                                    if idx < days.count {
                                        monthDayCell(day: days[idx], cellHeight: rowH, isLastCol: col == 6, isLastRow: wk == weekCount - 1)
                                    }
                                }
                            }
                        }
                    }

                    // Ultra-clean slim bottom status legend
                    HStack(spacing: 16) {
                        legendDot(color: GodaTheme.royalBlue, label: "Họp Online (Meet / Teams / Zoom / Webex)")
                        legendDot(color: GodaTheme.goldBronze, label: "Trực tiếp / Zalo / Khác")
                        legendDot(color: .red, label: "Trùng lịch")
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: footerH)
                    .background(Color(hex: "#F8FAFC"))
                    .overlay(alignment: .top) {
                        Rectangle().fill(Color(hex: "#E2E8F0")).frame(height: 0.5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(NSColor.windowBackgroundColor))

            VerticalDragDivider(
                value: $app.config.mitCalendarSidebarWidth,
                range: 330...540,
                resetValue: 395,
                onEnded: { app.saveConfig() }
            )

            // RIGHT COLUMN: Clean Apple-Calendar-style Day Agenda Inspector
            selectedDayDetailSidebar
                .frame(width: CGFloat(app.config.mitCalendarSidebarWidth))
                .background(Color(NSColor.windowBackgroundColor))
        }
    }

    private func monthDayCell(day: Date, cellHeight: CGFloat, isLastCol: Bool, isLastRow: Bool) -> some View {
        let cal = Calendar.current
        let inMonth = cal.isDate(day, equalTo: vm.displayedMonth, toGranularity: .month)
        let isToday = cal.isDateInToday(day)
        let isSelected = cal.isDate(day, inSameDayAs: vm.selectedDay)
        let weekday = cal.component(.weekday, from: day)
        let isWeekend = (weekday == 1 || weekday == 7)
        let dayEvents = app.scheduledMeetings
            .filter { cal.isDate($0.startAt, inSameDayAs: day) }
            .sorted { $0.startAt < $1.startAt }
        let hasDayConflict = dayEvents.contains { !(conflictsMap[$0.id] ?? []).isEmpty }
        let maxVisibleEvents = cellHeight >= 135 ? 4 : (cellHeight >= 110 ? 3 : 2)

        return Button {
            vm.selectedDay = day
            if !inMonth { vm.displayedMonth = day }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                // Top-Right Date Numeral (Apple Calendar / Notion Calendar layout!)
                HStack(spacing: 4) {
                    if hasDayConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: fs(9.5)))
                            .foregroundColor(.red)
                    }
                    Spacer()
                    let dayNum = cal.component(.day, from: day)
                    let labelStr = (dayNum == 1 && !inMonth) ? "1 Thg \(cal.component(.month, from: day))" : "\(dayNum)"
                    Text(labelStr)
                        .font(.system(size: fs(12.5), weight: isToday || isSelected ? .bold : .medium))
                        .foregroundColor(
                            isToday ? .white : (inMonth ? (isWeekend ? GodaTheme.goldText : GodaTheme.navy) : Color(hex: "#94A3B8").opacity(0.65))
                        )
                        .padding(.horizontal, dayNum == 1 && !inMonth ? 6 : 0)
                        .frame(minWidth: 25, minHeight: 25)
                        .background(
                            isToday
                                ? AnyShapeStyle(GodaTheme.royalBlue)
                                : AnyShapeStyle(Color.clear),
                            in: Capsule()
                        )
                }
                .padding(.bottom, 1)

                ForEach(dayEvents.prefix(maxVisibleEvents)) { ev in
                    let evConflict = !(conflictsMap[ev.id] ?? []).isEmpty
                    let tint: Color = evConflict
                        ? .red
                        : ((ev.platform == .msTeams || ev.platform == .googleMeet || ev.platform == .zoom || ev.platform == .webex) ? GodaTheme.royalBlue : GodaTheme.goldBronze)
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(tint)
                            .frame(width: 3, height: 14)
                        Text(formatTime(ev.startAt))
                            .font(.system(size: fs(10.5), weight: .semibold, design: .monospaced))
                            .foregroundColor(tint)
                        Text(ev.title)
                            .font(.system(size: fs(11), weight: .medium))
                            .foregroundColor(GodaTheme.navy)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                }

                if dayEvents.count > maxVisibleEvents {
                    Text("+\(dayEvents.count - maxVisibleEvents) nữa")
                        .font(.system(size: fs(10), weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.top, 5)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, minHeight: cellHeight, maxHeight: cellHeight, alignment: .topLeading)
            .background(
                isSelected
                    ? Color(hex: "#EFF6FF").opacity(0.75)
                    : (inMonth
                        ? (isWeekend ? Color(hex: "#FAF9F6") : Color(NSColor.windowBackgroundColor))
                        : Color(hex: "#F8FAFC"))
            )
            .overlay(alignment: .top) {
                if isSelected {
                    Rectangle().fill(GodaTheme.royalBlue).frame(height: 2.5)
                }
            }
            .overlay(alignment: .trailing) {
                if !isLastCol { Rectangle().fill(Color(hex: "#E2E8F0")).frame(width: 0.5) }
            }
            .overlay(alignment: .bottom) {
                if !isLastRow { Rectangle().fill(Color(hex: "#E2E8F0")).frame(height: 0.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var selectedDayDetailSidebar: some View {
        let cal = Calendar.current
        let dayMeetings = app.scheduledMeetings
            .filter { cal.isDate($0.startAt, inSameDayAs: vm.selectedDay) }
            .sorted { $0.startAt < $1.startAt }

        return VStack(alignment: .leading, spacing: 0) {
            // Selected Day Header
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(formatVietnameseWeekday(vm.selectedDay))
                        .font(.system(size: fs(11), weight: .bold))
                        .foregroundColor(GodaTheme.goldBronze)
                        .textCase(.uppercase)
                    Text(formatFullDay(vm.selectedDay))
                        .font(.system(size: fs(18), weight: .bold))
                        .foregroundColor(GodaTheme.navy)
                }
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
                    Label("Thêm", systemImage: "plus")
                        .font(.system(size: fs(11.5), weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(GodaTheme.goldBronze)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if dayMeetings.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 30))
                                .foregroundColor(GodaTheme.goldBronze.opacity(0.68))
                            Text("Ngày trống lịch")
                                .font(.system(size: fs(14), weight: .bold))
                                .foregroundColor(GodaTheme.navy)
                            Text("Không có cuộc họp nào vào \(formatFullDay(vm.selectedDay)).")
                                .font(.system(size: fs(12)))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 26)
                        .background(Color(hex: "#F8FAFC"), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.12)))

                        // Helpful Upcoming Jump List inside the right sidebar!
                        if !upcomingMeetings.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("LỊCH SẮP TỚI GẦN NHẤT")
                                    .font(.system(size: fs(10.5), weight: .bold))
                                    .foregroundColor(.secondary)
                                    .padding(.top, 6)
                                ForEach(upcomingMeetings.prefix(5)) { up in
                                    Button {
                                        vm.selectedDay = cal.startOfDay(for: up.startAt)
                                        vm.displayedMonth = up.startAt
                                    } label: {
                                        HStack(spacing: 10) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(formatShortDay(up.startAt))
                                                    .font(.system(size: fs(10.5), weight: .bold))
                                                    .foregroundColor(GodaTheme.royalBlue)
                                                Text(formatTime(up.startAt))
                                                    .font(.system(size: fs(11.5), weight: .semibold, design: .monospaced))
                                                    .foregroundColor(.secondary)
                                            }
                                            .frame(width: 62, alignment: .leading)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(up.title)
                                                    .font(.system(size: fs(12.5), weight: .semibold))
                                                    .foregroundColor(GodaTheme.navy)
                                                    .lineLimit(1)
                                                Text(up.platform.rawValue)
                                                    .font(.system(size: fs(11)))
                                                    .foregroundColor(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        .padding(10)
                                        .background(Color(hex: "#F8FAFC"), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12)))
                                        .contentShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    } else {
                        ForEach(dayMeetings) { item in
                            compactSidebarAgendaCard(item, isPast: item.endAt < now.addingTimeInterval(-1800))
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func compactSidebarAgendaCard(_ item: ScheduledMeeting, isPast: Bool) -> some View {
        let conflicts = conflictsMap[item.id] ?? []
        let hasConflict = !conflicts.isEmpty && !isPast
        let isLiveNow = item.startAt <= now && item.endAt >= now

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("\(formatTime(item.startAt)) – \(formatTime(item.endAt))")
                    .font(.system(size: fs(12.5), weight: .bold, design: .monospaced))
                    .foregroundColor(isLiveNow ? .red : (hasConflict ? .red : GodaTheme.royalBlue))
                Text("(\(item.durationMinutes)p)")
                    .font(.system(size: fs(11)))
                    .foregroundColor(.secondary)
                Spacer()
                if isLiveNow {
                    Text("LIVE")
                        .font(.system(size: fs(9.5), weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.red, in: Capsule())
                }
                Label(item.platform.rawValue, systemImage: item.platform.symbolName)
                    .font(.system(size: fs(10.5), weight: .semibold))
                    .foregroundColor(GodaTheme.royalBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(hex: "#EFF6FF"), in: Capsule())
            }

            Text(item.title)
                .font(.system(size: fs(14.5), weight: .bold))
                .foregroundColor(GodaTheme.navy)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Label(item.calendarName ?? item.source.rawValue, systemImage: item.source.symbolName)
                    .font(.system(size: fs(11)))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            if !item.attendees.isEmpty {
                Label(item.attendees, systemImage: "person.2")
                    .font(.system(size: fs(11)))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            if let urlStr = item.meetingURL, !urlStr.isEmpty {
                meetingLinkActionRow(urlString: urlStr)
            }

            if hasConflict, let c = conflicts.first {
                let slots = MeetingScheduleEngine.suggestFreeSlots(for: item, against: app.scheduledMeetings, now: now, limit: 2)
                VStack(alignment: .leading, spacing: 5) {
                    Label("Trùng \(c.overlapMinutes)p với \"\(c.otherTitle)\"", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: fs(11), weight: .bold))
                        .foregroundColor(.red)
                    if !slots.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(slots) { slot in
                                Button("Dời: \(slot.label)") {
                                    var moved = item
                                    moved.startAt = slot.startAt
                                    moved.endAt = slot.endAt
                                    moved.remindedPre = false
                                    moved.remindedStart = false
                                    app.upsertScheduledMeeting(moved)
                                    vm.selectedDay = Calendar.current.startOfDay(for: slot.startAt)
                                    app.showToast("Đã dời \"\(item.title)\" sang \(slot.label)")
                                }
                                .font(.system(size: fs(10.5)))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }

            if !isPast {
                Divider().opacity(0.6)
                HStack(spacing: 10) {
                    Picker("", selection: Binding(
                        get: { item.remindBeforeMinutes },
                        set: { val in
                            var copy = item; copy.remindBeforeMinutes = val; copy.remindedPre = false
                            app.upsertScheduledMeeting(copy)
                        }
                    )) {
                        Text("Tắt nhắc").tag(0)
                        Text("Nhắc 5p").tag(5)
                        Text("Nhắc 10p").tag(10)
                        Text("Nhắc 15p").tag(15)
                        Text("Nhắc 30p").tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 90)
                    .controlSize(.small)

                    Toggle("Tự mở", isOn: Binding(
                        get: { item.autoOpenAndRecord },
                        set: { val in
                            var copy = item; copy.autoOpenAndRecord = val
                            if !val { copy.attendeeAbsentAutoBrief = false }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.system(size: fs(11.5)))
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Toggle("Họp thay", isOn: Binding(
                        get: { item.attendeeAbsentAutoBrief },
                        set: { val in
                            var copy = item; copy.attendeeAbsentAutoBrief = val
                            if val { copy.autoOpenAndRecord = true }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.system(size: fs(11.5)))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    Button {
                        app.joinAndRecordScheduledMeeting(item, absentMode: item.attendeeAbsentAutoBrief)
                    } label: {
                        Label("Vào họp & Ghi âm", systemImage: "video.badge.waveform")
                            .font(.system(size: fs(12), weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GodaTheme.royalBlue)
                    .controlSize(.regular)

                    if item.source != .appleCalendar {
                        Button {
                            Task {
                                let res = await MeetingScheduleEngine.pushToAppleCalendar(item)
                                app.showToast(res.message)
                            }
                        } label: {
                            Image(systemName: "calendar.badge.plus").font(.system(size: fs(12)))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .help("Đẩy vào Lịch macOS")
                    }

                    Button { vm.editingMeeting = item } label: {
                        Image(systemName: "pencil").font(.system(size: fs(12)))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Sửa lịch họp")

                    Button(role: .destructive) {
                        app.deleteScheduledMeeting(item.id)
                        app.showToast("Đã xóa lịch họp \"\(item.title)\"")
                    } label: {
                        Image(systemName: "trash").font(.system(size: fs(12)))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Xóa lịch họp")
                }
            } else {
                HStack {
                    if let linkedID = item.linkedMeetingRecordID {
                        Button("Mở biên bản") {
                            app.pendingOpenMeetingID = linkedID
                            app.openMeetingsScheduleTab = false
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        app.deleteScheduledMeeting(item.id)
                    } label: {
                        Label("Xóa", systemImage: "trash").font(.system(size: fs(11)))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 13)
        .padding(.trailing, 14)
        .padding(.leading, 16)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .leading) {
            let railColor: Color = hasConflict ? .red : (isLiveNow ? .red : ((item.platform == .msTeams || item.platform == .googleMeet || item.platform == .zoom || item.platform == .webex) ? GodaTheme.royalBlue : GodaTheme.goldBronze))
            RoundedRectangle(cornerRadius: 2)
                .fill(railColor)
                .frame(width: 4)
                .padding(.vertical, 8)
                .padding(.leading, 5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(hasConflict ? Color.red.opacity(0.45) : (isLiveNow ? GodaTheme.goldBronze.opacity(0.75) : Color(hex: "#E2E8F0")), lineWidth: hasConflict || isLiveNow ? 1.4 : 1)
        )
        .shadow(color: Color(hex: "#132248").opacity(0.03), radius: 5, y: 1)
        .opacity(isPast ? 0.72 : 1.0)
    }

    // MARK: - Reusable Clickable Link + 1-Click Copy Button Row

    private func meetingLinkActionRow(urlString: String) -> some View {
        HStack(spacing: 6) {
            Button {
                if let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10.5))
                    Text(urlString)
                        .font(.caption2)
                        .underline()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundColor(Color(hex: "#1E40AF"))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Bấm để mở link phòng họp trên trình duyệt")

            Spacer(minLength: 4)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urlString, forType: .string)
                app.showToast("Đã sao chép link họp — dán gửi đồng nghiệp ngay!")
            } label: {
                Label("Sao chép", systemImage: "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(hex: "#1E40AF"))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(hex: "#EFF6FF"), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Sao chép nhanh link họp để gửi cho đồng nghiệp")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(NSColor.windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(hex: "#1E40AF").opacity(0.2), lineWidth: 0.75))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption2).foregroundColor(.secondary)
        }
    }

    // MARK: - Conflict Radar Card (List View)

    private var conflictRadarCard: some View {
        let conflicting = upcomingMeetings.filter { !(conflictsMap[$0.id] ?? []).isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            Label("Cảnh báo xung đột lịch họp (\(conflicting.count) cuộc họp bị trùng giờ)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.bold())
                .foregroundColor(.red)
            ForEach(conflicting.prefix(3)) { m in
                let confs = conflictsMap[m.id] ?? []
                let slots = MeetingScheduleEngine.suggestFreeSlots(for: m, against: app.scheduledMeetings, now: now, limit: 2)
                HStack(spacing: 8) {
                    Text(formatDayTimeRange(m.startAt, m.endAt))
                        .font(.caption2.bold().monospaced())
                        .foregroundColor(.red)
                    Text(m.title).font(.caption2.bold()).lineLimit(1)
                    if let first = confs.first {
                        Text("trùng \(first.overlapMinutes)p với \"\(first.otherTitle)\"")
                            .font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    ForEach(slots) { slot in
                        Button("Dời: \(slot.label)") {
                            var moved = m; moved.startAt = slot.startAt; moved.endAt = slot.endAt
                            moved.remindedPre = false; moved.remindedStart = false
                            app.upsertScheduledMeeting(moved)
                            app.showToast("Đã dời \"\(m.title)\" sang \(slot.label)")
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.32), lineWidth: 1))
    }

    // MARK: - List View Timeline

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
                    Text("Dán đoạn chat mời họp, dán ảnh chụp màn hình (⌘V), bấm Đọc Lịch Outlook (đã login) hoặc Đồng bộ Lịch Mac ở trên.")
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

                VStack(alignment: .leading, spacing: 5) {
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
                        meetingLinkActionRow(urlString: urlStr)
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
                            var copy = item; copy.remindBeforeMinutes = val; copy.remindedPre = false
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
                            var copy = item; copy.autoOpenAndRecord = val
                            if !val { copy.attendeeAbsentAutoBrief = false }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.caption2)
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Toggle("Họp thay & viết biên bản", isOn: Binding(
                        get: { item.attendeeAbsentAutoBrief },
                        set: { val in
                            var copy = item; copy.attendeeAbsentAutoBrief = val
                            if val { copy.autoOpenAndRecord = true }
                            app.upsertScheduledMeeting(copy)
                        }
                    ))
                    .font(.caption2)
                    .toggleStyle(.switch)
                    .controlSize(.mini)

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
                            Image(systemName: "calendar.badge.plus").font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Đẩy vào Lịch macOS")
                    }

                    Button { vm.editingMeeting = item } label: {
                        Image(systemName: "pencil").font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button(role: .destructive) {
                        app.deleteScheduledMeeting(item.id)
                        app.showToast("Đã xóa lịch họp \"\(item.title)\"")
                    } label: {
                        Image(systemName: "trash").font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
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

    // MARK: - ICS Feed Popover

    private var icsFeedsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Đồng bộ link ICS (Outlook / Google Calendar)", systemImage: "calendar.badge.clock")
                .font(.headline)
                .foregroundColor(GodaTheme.navy)
            Text("Dán link `.ics` từ Google Calendar hoặc Outlook (nếu Outlook công ty khóa link public, hãy dùng nút **Đọc Lịch Outlook (đã login)** màu xanh ngay bên cạnh!).")
                .font(.caption)
                .foregroundColor(.secondary)

            Divider()

            HStack(spacing: 6) {
                TextField("Tên (vd: Google cá nhân)", text: $vm.newFeedName)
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

    // MARK: - Actions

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

    // MARK: - Date & Calendar Grid Helpers

    private func buildMonthGridDays(for monthDate: Date) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // Monday-first Vietnamese calendar
        let comps = cal.dateComponents([.year, .month], from: monthDate)
        guard let firstOfMonth = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else { return [] }
        let weekday = cal.component(.weekday, from: firstOfMonth)
        let leadingBlanks = (weekday + 5) % 7
        let totalCells = ((leadingBlanks + range.count + 6) / 7) * 7
        guard let gridStart = cal.date(byAdding: .day, value: -leadingBlanks, to: firstOfMonth) else { return [] }
        return (0..<totalCells).compactMap { cal.date(byAdding: .day, value: $0, to: gridStart) }
    }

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

    private func formatMonthTitle(_ d: Date) -> String {
        let cal = Calendar.current
        return "Tháng \(cal.component(.month, from: d)), \(cal.component(.year, from: d))"
    }

    private func formatFullDay(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "dd/MM/yyyy"; return f.string(from: d)
    }

    private func formatVietnameseWeekday(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Hôm nay" }
        if cal.isDateInTomorrow(d) { return "Ngày mai" }
        let wd = cal.component(.weekday, from: d)
        switch wd {
        case 1: return "Chủ Nhật"
        case 2: return "Thứ Hai"
        case 3: return "Thứ Ba"
        case 4: return "Thứ Tư"
        case 5: return "Thứ Năm"
        case 6: return "Thứ Sáu"
        default: return "Thứ Bảy"
        }
    }

    private func formatDayTimeRange(_ start: Date, _ end: Date) -> String {
        "\(formatShortDay(start)) \(formatTime(start))–\(formatTime(end))"
    }

    private var detectedWebexPortalURL: String {
        for m in app.scheduledMeetings {
            if let raw = m.meetingURL,
               let url = URL(string: raw),
               let host = url.host?.lowercased(),
               host.contains("webex.com") {
                return "https://\(host)"
            }
        }
        return "https://web.webex.com"
    }

    private var autoJoinSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Bot Tự Vào Họp (Chạy local trên Mac)", systemImage: "person.wave.2.fill")
                    .font(.headline)
                    .foregroundColor(GodaTheme.navy)
                Spacer()
                if sleepGuard.isPreventingSleep {
                    Text("CHỐNG NGỦ BẬT")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(hex: "#C9853E"), in: Capsule())
                }
            }

            Text("Tự mở phòng họp trong trình duyệt tích hợp, chặn popup mở app ngoài, tắt Mic/Cam ảo (khi họp thay), tự bấm Tham gia, giữ máy không ngủ và tự rời phòng + viết biên bản khi xong.")
                .font(.caption2)
                .foregroundColor(.secondary)

            Toggle("Dùng trình duyệt Bot tích hợp (tự bấm Join & rời phòng)", isOn: $app.config.autoJoinUseBuiltInBot)
                .font(.caption)
                .onChange(of: app.config.autoJoinUseBuiltInBot) { _, _ in app.saveConfig() }

            Toggle("Giữ máy Mac không ngủ khi có lịch tự vào họp (IOKit)", isOn: $app.config.autoJoinKeepMacAwake)
                .font(.caption)
                .onChange(of: app.config.autoJoinKeepMacAwake) { _, _ in app.saveConfig() }

            Toggle("Báo thông báo ra máy Mac cho lịch họp & Bot (như tin nhắn mới)", isOn: $app.config.mirrorAppAlertsToSystemNotif)
                .font(.caption)
                .onChange(of: app.config.mirrorAppAlertsToSystemNotif) { _, enabled in
                    if enabled {
                        app.config.enableSystemNotifications = true
                        NotificationManager.shared.systemNotificationsEnabled = true
                        NotificationManager.shared.requestPermission()
                    }
                    app.saveConfig()
                }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Thông tin khách (nếu phòng họp yêu cầu nhập tên/email):")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                TextField("Tên hiển thị (vd: Nhật - GODA MiT)", text: $app.config.autoJoinBotDisplayName)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onChange(of: app.config.autoJoinBotDisplayName) { _, _ in app.saveConfig() }
                TextField("Email công ty (tùy chọn — Webex đôi khi yêu cầu)", text: $app.config.autoJoinBotEmail)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onChange(of: app.config.autoJoinBotEmail) { _, _ in app.saveConfig() }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Đăng nhập sẵn 1 lần (lưu cookie SSO vĩnh viễn cho Bot):")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button {
                        vm.showAutoJoinPopover = false
                        app.autoJoinBot.openSetupBrowser(urlString: detectedWebexPortalURL, title: "Webex (\(URL(string: detectedWebexPortalURL)?.host ?? "webex.com"))")
                    } label: {
                        Label("Webex", systemImage: "video.badge.checkmark").font(.caption2.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: "#0078D4"))
                    .controlSize(.small)

                    Button {
                        vm.showAutoJoinPopover = false
                        app.autoJoinBot.openSetupBrowser(urlString: "https://meet.google.com", title: "Google Meet")
                    } label: {
                        Label("Google Meet", systemImage: "video.fill").font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        vm.showAutoJoinPopover = false
                        app.autoJoinBot.openSetupBrowser(urlString: "https://teams.microsoft.com", title: "Microsoft Teams")
                    } label: {
                        Label("Teams", systemImage: "person.3.fill").font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        vm.showAutoJoinPopover = false
                        app.autoJoinBot.openSetupBrowser(urlString: "https://zoom.us/signin", title: "Zoom")
                    } label: {
                        Label("Zoom", systemImage: "video.circle").font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 450)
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

// MARK: - Active Auto-Join Bot Live Banner

private struct AutoJoinBotLiveBanner: View {
    @ObservedObject var bot: MeetingAutoJoinController

    var body: some View {
        if bot.isActive && !bot.isSetupLoginMode {
            HStack(spacing: 10) {
                Circle()
                    .fill(bot.phase == .inMeeting ? Color.green : Color(hex: "#C9853E"))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(bot.isAbsentMode ? "Bot Họp thay đang hoạt động:" : "Bot Tự vào họp đang chạy:")
                            .font(.caption.bold())
                            .foregroundColor(GodaTheme.navy)
                        Text(bot.currentMeetingTitle)
                            .font(.caption.bold())
                            .lineLimit(1)
                        Text(bot.phase.rawValue)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(bot.phase == .inMeeting ? .green : Color(hex: "#1E40AF"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((bot.phase == .inMeeting ? Color.green : Color(hex: "#1E40AF")).opacity(0.12), in: Capsule())
                    }
                    if !bot.statusDetail.isEmpty {
                        Text(bot.statusDetail)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    bot.focusWindow()
                } label: {
                    Label("Xem phòng họp", systemImage: "macwindow")
                        .font(.caption2.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    bot.onManualLeaveAndStop?()
                } label: {
                    Label("Rời phòng & Dừng", systemImage: "phone.down.fill")
                        .font(.caption2.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(GodaTheme.goldTint, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(GodaTheme.goldHover.opacity(0.55), lineWidth: 1))
        }
    }
}
