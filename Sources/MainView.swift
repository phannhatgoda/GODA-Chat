import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

final class SidebarDragVM: ObservableObject {
    @Published var draggingAccountID: UUID? = nil
}

struct AccountReorderDropDelegate: DropDelegate {
    let targetID: UUID
    let app: AppState
    let dragVM: SidebarDragVM

    func dropEntered(info: DropInfo) {
        guard let draggedID = dragVM.draggingAccountID, draggedID != targetID else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            app.reorderAccount(draggedID: draggedID, onto: targetID, persist: false)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if let draggedID = dragVM.draggingAccountID {
            app.reorderAccount(draggedID: draggedID, onto: targetID, persist: true)
        } else {
            app.saveConfig()
        }
        dragVM.draggingAccountID = nil
        return true
    }
}

struct WebViewContainer: NSViewRepresentable {
    @ObservedObject var session: AccountWebSession

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.wantsLayer = true
        attach(session.webView, to: holder)
        return holder
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if nsView.subviews.first !== session.webView {
            nsView.subviews.forEach { $0.removeFromSuperview() }
            attach(session.webView, to: nsView)
        }
    }

    private func attach(_ wv: WKWebView, to holder: NSView) {
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            wv.topAnchor.constraint(equalTo: holder.topAnchor),
            wv.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
    }
}

/// Reusable tactile vertical drag divider with resize cursor & double-click reset.
final class DragDividerVM: ObservableObject {
    @Published var isHovering = false
    var dragStartValue: CGFloat?
}

struct VerticalDragDivider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let resetValue: Double
    var inverted: Bool = false
    var onEnded: (() -> Void)?
    @StateObject private var vm = DragDividerVM()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(vm.isHovering ? Color(hex: "#1E40AF").opacity(0.65) : Color.secondary.opacity(0.18))
                .frame(width: vm.isHovering ? 2.5 : 1)
            // Wider invisible hit zone so grabbing is effortless
            Rectangle()
                .fill(Color.clear)
                .frame(width: 9)
        }
        .frame(width: 9)
        .contentShape(Rectangle())
        .onHover { hovering in
            vm.isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { gesture in
                    if vm.dragStartValue == nil {
                        vm.dragStartValue = CGFloat(value)
                    }
                    let delta = inverted ? -gesture.translation.width : gesture.translation.width
                    let next = Double((vm.dragStartValue ?? CGFloat(value)) + delta)
                    value = min(range.upperBound, max(range.lowerBound, next))
                }
                .onEnded { _ in
                    vm.dragStartValue = nil
                    onEnded?()
                }
        )
        .onTapGesture(count: 2) {
            value = resetValue
            onEnded?()
        }
        .help("Kéo qua lại để đổi độ rộng (bấm đúp để đặt lại)")
    }
}

final class HoverStateVM: ObservableObject {
    @Published var isHovering = false
}

struct MainView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var dragVM = SidebarDragVM()

    private var sidebarExpanded: Bool {
        app.config.sidebarWidth >= 136
    }

    var body: some View {
        ZStack {
            if app.isLocked {
                lockScreen
            } else {
                HStack(spacing: 0) {
                    if !app.isSidebarCollapsed {
                        sidebarRail
                            .frame(width: CGFloat(app.config.sidebarWidth))
                        VerticalDragDivider(
                            value: $app.config.sidebarWidth,
                            range: 68...240,
                            resetValue: 84,
                            onEnded: { app.saveConfig() }
                        )
                    }

                    VStack(spacing: 0) {
                        topToolbar
                        if app.meetingDetector.showSuggestionBanner, let label = app.meetingDetector.detectedLabel {
                            HStack(spacing: 10) {
                                Image(systemName: "waveform.and.mic")
                                    .foregroundColor(GodaTheme.navy)
                                Text("Phát hiện **\(label)** đang bật Micro & Loa — ghi biên bản bằng GODA MiT?")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(GodaTheme.navy)
                                Spacer()
                                Button("Ghi âm ngay") {
                                    app.startDetectedMeeting(label: label)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(GodaTheme.royalBlue)
                                .controlSize(.small)
                                Button("Bỏ qua") {
                                    app.meetingDetector.dismissBanner()
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(GodaTheme.goldTint)
                            .overlay(Rectangle().frame(height: 1).foregroundColor(GodaTheme.gold), alignment: .bottom)
                        }
                        if let upcoming = app.activeUpcomingBanner {
                            let minsLeft = max(0, Int(ceil(upcoming.startAt.timeIntervalSinceNow / 60.0)))
                            let hasConflict = !(app.scheduledConflictsMap[upcoming.id] ?? []).isEmpty
                            HStack(spacing: 10) {
                                Image(systemName: "calendar.badge.clock")
                                    .foregroundColor(Color(hex: "#1E40AF"))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(minsLeft == 0
                                         ? "Đến giờ họp: **\(upcoming.title)** (\(upcoming.platform.rawValue))"
                                         : "Sắp họp sau \(minsLeft) phút: **\(upcoming.title)** (\(upcoming.platform.rawValue))")
                                        .font(.system(size: 12.5))
                                        .foregroundColor(GodaTheme.navy)
                                        .lineLimit(1)
                                    if hasConflict {
                                        Text("⚠️ Cảnh báo trùng lịch với cuộc họp khác — bấm 'Mở lịch' để xem khung giờ trống")
                                            .font(.caption2.bold())
                                            .foregroundColor(.red)
                                    }
                                }
                                Spacer()
                                Button(upcoming.attendeeAbsentAutoBrief ? "Họp thay & Ghi âm ngay" : "Vào họp & Ghi âm ngay") {
                                    app.joinAndRecordScheduledMeeting(upcoming, absentMode: upcoming.attendeeAbsentAutoBrief)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color(hex: "#1E40AF"))
                                .controlSize(.small)
                                Button("Mở lịch") {
                                    app.openMeetingsScheduleTab = true
                                    app.activeScreen = .meetings
                                }
                                .controlSize(.small)
                                Button("Đóng") {
                                    app.activeUpcomingBanner = nil
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color(hex: "#EFF6FF"))
                            .overlay(Rectangle().frame(height: 1).foregroundColor(Color(hex: "#1E40AF").opacity(0.35)), alignment: .bottom)
                        }
                        if app.config.showAddressBar, let acc = app.activeAccount {
                            addressBar(for: acc)
                        }
                        Divider()
                        mainContent
                    }
                }
                .overlay(alignment: .trailing) {
                    if app.showNotificationsDrawer {
                        HStack(spacing: 0) {
                            VerticalDragDivider(
                                value: $app.config.notificationsDrawerWidth,
                                range: 280...540,
                                resetValue: 340,
                                inverted: true,
                                onEnded: { app.saveConfig() }
                            )
                            NotificationsDrawer()
                                .frame(width: CGFloat(app.config.notificationsDrawerWidth))
                        }
                        .shadow(color: .black.opacity(0.18), radius: 14, x: -4, y: 0)
                        .transition(.move(edge: .trailing))
                    }
                }
                .overlay(alignment: .bottom) {
                    if let toast = app.toastMessage {
                        Text(toast)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color(hex: "#0F172A").opacity(0.92), in: Capsule())
                            .padding(.bottom, 16)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.16), value: app.isSidebarCollapsed)
        .animation(.easeInOut(duration: 0.16), value: app.showNotificationsDrawer)
        .animation(.easeInOut(duration: 0.16), value: app.toastMessage)
        .sheet(isPresented: $app.showAddAccountSheet) {
            AccountEditorSheet(existing: nil)
                .environmentObject(app)
        }
        .sheet(item: $app.editingAccount) { acc in
            AccountEditorSheet(existing: acc)
                .environmentObject(app)
        }
        .sheet(isPresented: $app.showCommandPalette) {
            CommandPaletteView()
                .environmentObject(app)
        }
        .sheet(isPresented: $app.showAskGodaSheet) {
            AskGodaView()
                .environmentObject(app)
        }
        .sheet(isPresented: $app.showTriageSheet) {
            UnifiedTriageView()
                .environmentObject(app)
        }
        .sheet(isPresented: $app.showOnboardingSheet) {
            OnboardingView(isSandboxPreview: app.onboardingPreviewSandbox)
                .environmentObject(app)
        }
    }

    // MARK: - Sidebar Rail
    private var sidebarRail: some View {
        VStack(spacing: 6) {
            SidebarActionTile(
                title: "GODA AI",
                symbol: "sparkles.rectangle.stack.fill",
                isActive: app.activeScreen == .godaAI,
                expanded: sidebarExpanded,
                tint: GodaTheme.navy,
                activeGradient: GodaTheme.navyGradient,
                iconColor: app.activeScreen == .godaAI ? GodaTheme.goldHighlight : GodaTheme.navy
            ) {
                app.activeScreen = .godaAI
            }
            .padding(.horizontal, 6)
            .padding(.top, 10)
            .help("Trung tâm GODA AI — Tóm tắt & Lịch định kỳ (⌘⇧B)")

            SidebarActionTile(
                title: "GODA MiT",
                symbol: "waveform.and.mic",
                isActive: app.activeScreen == .meetings,
                expanded: sidebarExpanded,
                tint: GodaTheme.goldBronze,
                activeGradient: GodaTheme.goldGradient,
                iconColor: app.activeScreen == .meetings ? GodaTheme.navy : GodaTheme.goldText
            ) {
                app.activeScreen = .meetings
            }
            .padding(.horizontal, 6)
            .help("GODA MiT — Ghi âm, biên bản AI, xuất .docx & gửi nhanh (⌘⇧M)")

            Divider().padding(.horizontal, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(app.config.accounts) { acc in
                        let existing = app.pool.existingSession(for: acc.id)
                        SidebarAccountTile(
                            account: acc,
                            session: existing,
                            persistedUnread: app.pool.lastBadges[acc.id] ?? 0,
                            isSelected: app.activeScreen == .account(acc.id),
                            isSecondary: app.isSplitView && app.secondaryAccountID == acc.id,
                            expanded: sidebarExpanded
                        ) {
                            app.selectAccount(acc.id)
                        }
                        .padding(.horizontal, 6)
                        .opacity(dragVM.draggingAccountID == acc.id ? 0.45 : 1.0)
                        .onDrag {
                            dragVM.draggingAccountID = acc.id
                            return NSItemProvider(object: acc.id.uuidString as NSString)
                        }
                        .onDrop(
                            of: [UTType.text],
                            delegate: AccountReorderDropDelegate(targetID: acc.id, app: app, dragVM: dragVM)
                        )
                        .contextMenu {
                            let isSleepingNow = (app.pool.existingSession(for: acc.id)?.isSleeping ?? true)
                            Button(isSleepingNow ? "Đánh thức" : "Cho ngủ (giải phóng RAM)") {
                                if isSleepingNow {
                                    app.selectAccount(acc.id)
                                } else {
                                    app.sleepAccount(acc.id)
                                }
                            }
                            Button(acc.alwaysAwake ? "Bỏ ghim Luôn thức" : "Luôn thức (không tự ngủ)") {
                                app.toggleAlwaysAwake(acc)
                            }
                            Button("Tải lại") { app.pool.session(for: acc).reload() }
                            Divider()
                            Button("Về trang chủ") { app.pool.session(for: acc).loadHome() }
                            Button("Đặt trang này làm trang chủ") { app.setCurrentPageAsHome(acc) }
                            Divider()
                            Button("Tóm tắt riêng bằng GODA AI") { app.summarizeAccount(acc) }
                            Button("Đánh dấu đã đọc hết") { app.markAccountAllRead(acc) }
                            Button("Mở cạnh nhau (Split View)") {
                                app.secondaryAccountID = acc.id
                                app.isSplitView = true
                            }
                            Button(acc.isMuted ? "Bật âm thanh" : "Tắt âm thanh") {
                                var copy = acc; copy.isMuted.toggle(); app.updateAccount(copy)
                            }
                            Button(acc.reduceMotion ? "Bật lại hiệu ứng chuyển động" : "Tắt hiệu ứng chuyển động (tiết kiệm RAM)") {
                                var copy = acc; copy.reduceMotion.toggle(); app.updateAccount(copy)
                                app.showToast(copy.reduceMotion ? "Đã tắt hiệu ứng chuyển động cho \(acc.name)" : "Đã bật lại hiệu ứng cho \(acc.name)")
                            }
                            Button(acc.allowCloudAI ? "Khóa Chỉ AI Local" : "Cho phép AI Cloud (lọc PII)") {
                                var copy = acc; copy.allowCloudAI.toggle(); app.updateAccount(copy)
                            }
                            Divider()
                            Button("Nhân bản tài khoản…") { app.duplicateAccount(acc) }
                            Button("Chuyển lên trên") { app.moveAccount(from: acc.id, offset: -1) }
                            Button("Chuyển xuống dưới") { app.moveAccount(from: acc.id, offset: 1) }
                            Button("Cài đặt tài khoản…") { app.editingAccount = acc }
                            Divider()
                            Button("Gỡ khỏi GODA Chat…", role: .destructive) { app.deleteAccount(acc.id) }
                        }
                    }

                    // Full-box Add button
                    Button {
                        app.showAddAccountSheet = true
                    } label: {
                        Group {
                            if sidebarExpanded {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(width: 30, height: 30)
                                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                    Text("Thêm tài khoản")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                            } else {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.secondary.opacity(0.10))
                                    .frame(height: 42)
                                    .frame(maxWidth: .infinity)
                                    .overlay(
                                        Image(systemName: "plus")
                                            .font(.system(size: 17, weight: .medium))
                                            .foregroundColor(.secondary)
                                    )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .help("Thêm tài khoản không giới hạn (⌘N)")
                }
                .padding(.vertical, 4)
            }

            Spacer(minLength: 4)
            Divider().padding(.horizontal, 10)

            // Bottom utility rail (Bell, Focus/DND, Gear) with full-box hit area
            VStack(spacing: 4) {
                SidebarUtilityButton(
                    icon: app.unreadNotificationsCount > 0 ? "bell.badge.fill" : "bell",
                    label: "Thông báo",
                    badge: app.unreadNotificationsCount,
                    isActive: app.showNotificationsDrawer,
                    expanded: sidebarExpanded
                ) {
                    app.showNotificationsDrawer.toggle()
                }
                .help("Hộp thông báo chung (⌘⇧I)")

                SidebarUtilityButton(
                    icon: app.isFocusQuietNow ? "moon.fill" : "clock",
                    label: app.isFocusQuietNow ? "Đang yên tĩnh" : "Lịch & Tập trung",
                    badge: 0,
                    isActive: app.activeScreen == .godaAI,
                    expanded: sidebarExpanded
                ) {
                    app.activeScreen = .godaAI
                }
                .help("Lịch tóm tắt định kỳ & GODA AI")

                SidebarUtilityButton(
                    icon: app.updateManager.hasUpdateAvailable ? "arrow.down.circle.fill" : "gearshape",
                    label: app.updateManager.hasUpdateAvailable ? "Có bản mới!" : "Cài đặt",
                    badge: 0,
                    isActive: app.activeScreen == .settings,
                    expanded: sidebarExpanded,
                    tint: app.updateManager.hasUpdateAvailable ? .green : nil
                ) {
                    app.activeScreen = .settings
                }
                .help(app.updateManager.hasUpdateAvailable ? "Đã có bản cập nhật mới — mở Cài đặt" : "Cài đặt & Bảo mật AI")
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 10)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Top Toolbar
    private var topToolbar: some View {
        HStack(spacing: 10) {
            Button {
                app.isSidebarCollapsed.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help("Ẩn/hiện thanh bên")

            if let acc = app.activeAccount {
                HStack(spacing: 7) {
                    if let img = app.pool.existingSession(for: acc.id)?.favicon {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 19, height: 19)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    } else {
                        Circle()
                            .fill(Color(hex: acc.colorHex))
                            .frame(width: 19, height: 19)
                            .overlay(
                                Image(systemName: acc.symbolName)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.white)
                            )
                    }
                    Text(acc.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if !acc.allowCloudAI {
                        Label("Local", systemImage: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.12), in: Capsule())
                            .help("Tài khoản này chỉ dùng AI Local — không gửi dữ liệu lên Cloud API")
                    }
                    if app.pool.existingSession(for: acc.id)?.isLoading == true {
                        ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                    }
                }
            } else if app.activeScreen == .godaAI {
                Label("GODA AI — Tóm tắt đa nguồn & Lịch định kỳ", systemImage: "sparkles")
                    .font(.system(size: 13.5, weight: .semibold))
            } else if app.activeScreen == .meetings {
                Label("GODA MiT — Ghi âm & Biên bản cuộc họp AI", systemImage: "waveform.and.mic")
                    .font(.system(size: 13.5, weight: .semibold))
            } else {
                Label("Cài đặt", systemImage: "gearshape.fill")
                    .font(.system(size: 13.5, weight: .semibold))
            }

            Spacer()

            if app.digest.isRunning {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6).frame(width: 14, height: 14)
                    Text(app.digest.statusText.isEmpty ? "Đang tóm tắt…" : app.digest.statusText)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(hex: "#1E40AF").opacity(0.08), in: Capsule())
            }

            if let acc = app.activeAccount {
                Button {
                    app.summarizeAccount(acc)
                } label: {
                    Label("Tóm tắt AI", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#1E40AF"))
                .controlSize(.small)
                .help("Đọc và tóm tắt riêng tài khoản \(acc.name) (⌘⇧S)")

                Button {
                    app.markAccountAllRead(acc)
                } label: {
                    Label("Đọc hết", systemImage: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Xóa toàn bộ thông báo & đánh dấu đã đọc hết các nhóm/chat của \(acc.name)")

                Button {
                    app.showQuickRepliesPopover.toggle()
                } label: {
                    Image(systemName: "text.bubble")
                }
                .buttonStyle(.borderless)
                .help("Mẫu câu trả lời nhanh")
                .popover(isPresented: $app.showQuickRepliesPopover) {
                    QuickRepliesPopover(targetAccount: acc)
                        .environmentObject(app)
                }

                Button {
                    app.toggleSplitView()
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .foregroundColor(app.isSplitView ? Color(hex: "#1E40AF") : .primary)
                }
                .buttonStyle(.borderless)
                .help("Mở 2 tài khoản song song (⌘D)")

                Button {
                    app.pool.session(for: acc).reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Tải lại trang (⌘R)")

                Button {
                    var copy = acc; copy.isMuted.toggle(); app.updateAccount(copy)
                } label: {
                    Image(systemName: acc.isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                        .foregroundColor(acc.isMuted ? .orange : .primary)
                }
                .buttonStyle(.borderless)
                .help(acc.isMuted ? "Đang tắt tiếng" : "Tắt tiếng tab này")

                Button {
                    app.toggleAlwaysAwake(acc)
                } label: {
                    Image(systemName: acc.alwaysAwake ? "bolt.fill" : "bolt")
                        .foregroundColor(acc.alwaysAwake ? Color(hex: "#C9853E") : .primary)
                }
                .buttonStyle(.borderless)
                .help(acc.alwaysAwake ? "Đang ghim Luôn thức (bấm để tắt)" : "Ghim Luôn thức (không bao giờ tự ngủ)")

                Button {
                    app.sleepAccount(acc.id)
                } label: {
                    Image(systemName: "moon.zzz")
                }
                .buttonStyle(.borderless)
                .help("Cho ngủ tài khoản này (giải phóng ngay ~500 MB RAM)")
            }

            Button {
                app.showDownloadsPopover.toggle()
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .help("Tệp đã tải về")
            .popover(isPresented: $app.showDownloadsPopover) {
                DownloadsPopover()
                    .environmentObject(app)
            }

            Button {
                app.showCommandPalette = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass")
                    Text("⌘K").font(.system(size: 10.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Bảng lệnh nhanh (⌘K)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private func addressBar(for acc: ChatAccount) -> some View {
        let session = app.pool.session(for: acc)
        return HStack(spacing: 8) {
            Button { session.webView.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
            Button { session.webView.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
            Text(session.webView.url?.absoluteString ?? acc.urlString)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            Button("Đặt làm trang chủ") { app.setCurrentPageAsHome(acc) }
                .controlSize(.mini)
            Button {
                app.config.showAddressBar = false
                app.saveConfig()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
    }

    // MARK: - Main Content Area
    @ViewBuilder
    private var mainContent: some View {
        switch app.activeScreen {
        case .account(let id):
            if let acc = app.config.accounts.first(where: { $0.id == id }) {
                if app.isSplitView, let sec = app.secondaryAccount, sec.id != acc.id {
                    GeometryReader { geo in
                        let leftWidth = max(280, min(geo.size.width - 289, geo.size.width * CGFloat(app.config.splitViewRatio)))
                        HStack(spacing: 0) {
                            WebViewContainer(session: app.pool.session(for: acc))
                                .frame(width: leftWidth)

                            SplitRatioDivider(ratio: $app.config.splitViewRatio, totalWidth: geo.size.width) {
                                app.saveConfig()
                            }

                            VStack(spacing: 0) {
                                HStack(spacing: 6) {
                                    Picker("", selection: Binding(
                                        get: { app.secondaryAccountID ?? sec.id },
                                        set: { app.secondaryAccountID = $0 }
                                    )) {
                                        ForEach(app.config.accounts.filter { $0.id != acc.id }) { item in
                                            Text(item.name).tag(item.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 190)
                                    Spacer()
                                    Button {
                                        app.isSplitView = false
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(NSColor.controlBackgroundColor))
                                Divider()
                                WebViewContainer(session: app.pool.session(for: sec))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    WebViewContainer(session: app.pool.session(for: acc))
                }
            } else {
                BriefingView(digest: app.digest)
            }
        case .godaAI:
            BriefingView(digest: app.digest)
        case .meetings:
            MeetingsView()
        case .settings:
            SettingsView()
        }
    }

    private var lockScreen: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48))
                .foregroundColor(Color(hex: "#1E40AF"))
            Text("GODA Chat đang khóa")
                .font(.title2.bold())
            Text("Xác thực bằng Touch ID hoặc mật khẩu máy để tiếp tục.")
                .foregroundColor(.secondary)
            Button("Mở khóa bằng Touch ID") {
                app.unlockWithTouchID()
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(hex: "#1E40AF"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

struct SplitRatioDivider: View {
    @Binding var ratio: Double
    let totalWidth: CGFloat
    var onEnded: (() -> Void)?
    @StateObject private var vm = DragDividerVM()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(vm.isHovering ? Color(hex: "#1E40AF").opacity(0.65) : Color.secondary.opacity(0.2))
                .frame(width: vm.isHovering ? 3 : 1)
            Rectangle()
                .fill(Color.clear)
                .frame(width: 9)
        }
        .frame(width: 9)
        .contentShape(Rectangle())
        .onHover { h in
            vm.isHovering = h
            if h { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if vm.dragStartValue == nil { vm.dragStartValue = CGFloat(ratio) }
                    guard totalWidth > 0 else { return }
                    let next = Double((vm.dragStartValue ?? 0.5) + (g.translation.width / totalWidth))
                    ratio = min(0.75, max(0.25, next))
                }
                .onEnded { _ in
                    vm.dragStartValue = nil
                    onEnded?()
                }
        )
        .onTapGesture(count: 2) {
            ratio = 0.5
            onEnded?()
        }
    }
}

struct SidebarActionTile: View {
    let title: String
    let symbol: String
    let isActive: Bool
    let expanded: Bool
    let tint: Color
    var activeGradient: LinearGradient = GodaTheme.navyGradient
    let iconColor: Color
    let action: () -> Void
    @StateObject private var hover = HoverStateVM()

    var body: some View {
        Button(action: action) {
            Group {
                if expanded {
                    HStack(spacing: 9) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isActive
                                      ? activeGradient
                                      : LinearGradient(colors: [GodaTheme.goldTint, GodaTheme.navy.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                                .frame(width: 34, height: 34)
                            Image(systemName: symbol)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(iconColor)
                        }
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(isActive ? GodaTheme.navy : .primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                } else {
                    VStack(spacing: 3) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isActive
                                      ? activeGradient
                                      : LinearGradient(colors: [GodaTheme.goldTint, GodaTheme.navy.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                                .frame(width: 44, height: 44)
                            Image(systemName: symbol)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundColor(iconColor)
                        }
                        Text(title)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(isActive ? GodaTheme.navy : .secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(hover.isHovering ? GodaTheme.gold.opacity(0.14) : Color.clear)
            )
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
    }
}

struct SidebarAccountTile: View {
    let account: ChatAccount
    let session: AccountWebSession?
    var persistedUnread: Int = 0
    let isSelected: Bool
    let isSecondary: Bool
    let expanded: Bool
    let action: () -> Void
    @StateObject private var hover = HoverStateVM()

    private var isSleeping: Bool { session?.isSleeping ?? true }
    private var unreadCount: Int { session?.unreadCount ?? persistedUnread }
    private var favicon: NSImage? { session?.favicon }

    var body: some View {
        Button(action: action) {
            Group {
                if expanded {
                    HStack(spacing: 9) {
                        avatarIcon(size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(account.name)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                            Text(isSleeping ? "Đang ngủ" : (account.alwaysAwake ? "Luôn thức" : (account.allowCloudAI ? "Cloud OK" : "Local")))
                                .font(.system(size: 9.5))
                                .foregroundColor(isSleeping ? .secondary : (account.alwaysAwake ? Color(hex: "#C9853E") : (account.allowCloudAI ? .orange : .green)))
                        }
                        Spacer(minLength: 2)
                        if unreadCount > 0 {
                            Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: "#0068FF"), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                } else {
                    VStack(spacing: 3) {
                        avatarIcon(size: 46)
                        Text(account.name)
                            .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected
                          ? Color(hex: account.colorHex).opacity(0.16)
                          : (hover.isHovering ? Color.primary.opacity(0.06) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color(hex: account.colorHex).opacity(0.85) : (isSecondary ? Color(hex: "#F0B55C") : Color.clear),
                        lineWidth: 1.5
                    )
            )
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help("\(account.name) \(isSleeping ? "(Đang ngủ — tiết kiệm RAM)" : (account.alwaysAwake ? "(Luôn thức)" : "(Đang chạy)")) • \(account.allowCloudAI ? "AI Cloud cho phép" : "Chỉ AI Local")")
    }

    private func avatarIcon(size: CGFloat) -> some View {
        ZStack {
            Group {
                if let img = favicon {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.72, height: size * 0.72)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(hex: account.colorHex))
                        .frame(width: size * 0.82, height: size * 0.82)
                        .overlay(
                            Image(systemName: account.symbolName)
                                .font(.system(size: size * 0.36, weight: .semibold))
                                .foregroundColor(.white)
                        )
                }
            }
            .saturation(isSleeping ? 0.18 : 1.0)
            .opacity(isSleeping ? 0.68 : 1.0)

            if !expanded && unreadCount > 0 {
                Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color(hex: "#0068FF"), in: Capsule())
                    .offset(x: size * 0.35, y: -size * 0.35)
            }

            if isSleeping {
                Circle()
                    .fill(Color(NSColor.windowBackgroundColor))
                    .frame(width: 15, height: 15)
                    .overlay(
                        Image(systemName: "moon.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(.secondary)
                    )
                    .offset(x: size * 0.32, y: size * 0.32)
            } else if account.alwaysAwake {
                Circle()
                    .fill(Color(NSColor.windowBackgroundColor))
                    .frame(width: 15, height: 15)
                    .overlay(
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(Color(hex: "#C9853E"))
                    )
                    .offset(x: size * 0.32, y: size * 0.32)
            }

            if !account.allowCloudAI {
                Circle()
                    .fill(Color(hex: "#F0B55C"))
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color(NSColor.windowBackgroundColor), lineWidth: 1.5))
                    .offset(x: -size * 0.32, y: size * 0.32)
            }
        }
        .frame(width: size, height: size)
    }
}

struct SidebarUtilityButton: View {
    let icon: String
    let label: String
    let badge: Int
    let isActive: Bool
    let expanded: Bool
    var tint: Color?
    let action: () -> Void
    @StateObject private var hover = HoverStateVM()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 15.5))
                        .foregroundColor(tint ?? (isActive ? Color(hex: "#1E40AF") : .secondary))
                        .frame(width: 28, height: 26)
                    if !expanded && badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color(hex: "#1E40AF"), in: Capsule())
                            .offset(x: 6, y: -2)
                    }
                }
                if expanded {
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(tint ?? (isActive ? Color(hex: "#1E40AF") : .secondary))
                        .lineLimit(1)
                    Spacer()
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(hex: "#1E40AF"), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, expanded ? 8 : 0)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hover.isHovering ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
    }
}
