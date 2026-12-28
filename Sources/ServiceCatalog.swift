import Foundation

enum ServiceCatalog {
    static let presets: [ServicePreset] = [
        // Messaging (VN Core)
        ServicePreset(
            id: "zalo",
            name: "Zalo",
            shortName: "Zalo",
            category: .messaging,
            urlString: "https://chat.zalo.me",
            allowedAuthHosts: ["zalo.me", "id.zalo.me", "chat.zalo.me", "stc-zaloprofile.zdn.vn"],
            adapter: .zalo,
            symbolName: "bubble.left.and.bubble.right.fill",
            colorHex: "#0068FF",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Hỗ trợ đa tài khoản, đọc nhóm chat và gửi tin vào Briefing AI."
        ),
        ServicePreset(
            id: "telegram",
            name: "Telegram",
            shortName: "Telegram",
            category: .messaging,
            urlString: "https://web.telegram.org/k/",
            allowedAuthHosts: ["telegram.org", "web.telegram.org"],
            adapter: .telegram,
            symbolName: "paperplane.fill",
            colorHex: "#24A1DE",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Nhanh, ổn định, hỗ trợ đọc nhóm/channel tốt."
        ),
        ServicePreset(
            id: "messenger",
            name: "Messenger",
            shortName: "Messenger",
            category: .messaging,
            urlString: "https://www.messenger.com",
            allowedAuthHosts: ["messenger.com", "facebook.com", "www.facebook.com"],
            adapter: .messenger,
            symbolName: "bolt.horizontal.circle.fill",
            colorHex: "#0084FF",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Nhắn tin Facebook cá nhân & công việc."
        ),
        ServicePreset(
            id: "fpt-chat",
            name: "FPT Chat",
            shortName: "FPT Chat",
            category: .work,
            urlString: "https://chat.fpt.com",
            allowedAuthHosts: ["chat.fpt.com", "fpt.com", "fpt.com.vn", "fpt.edu.vn", "login.microsoftonline.com", "accounts.google.com"],
            adapter: .fptChat,
            symbolName: "bubble.left.and.text.bubble.right.fill",
            colorHex: "#F37021",
            defaultAlwaysAwake: true,
            userAgentHint: nil,
            notes: "Giữ SSO FPT/Microsoft bên trong app, hỗ trợ quét QR & tóm tắt nhóm công ty."
        ),
        ServicePreset(
            id: "outlook",
            name: "Outlook Mail",
            shortName: "Outlook",
            category: .work,
            urlString: "https://outlook.office.com/mail/",
            allowedAuthHosts: ["outlook.office.com", "outlook.office365.com", "outlook.live.com", "login.microsoftonline.com", "login.live.com", "microsoft.com", "account.microsoft.com"],
            adapter: .outlook,
            symbolName: "envelope.fill",
            colorHex: "#0078D4",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Hỗ trợ mail công ty (Microsoft 365) và cá nhân. Mặc định Khóa Local cho AI."
        ),
        ServicePreset(
            id: "gmail",
            name: "Gmail",
            shortName: "Gmail",
            category: .work,
            urlString: "https://mail.google.com",
            allowedAuthHosts: ["mail.google.com", "accounts.google.com", "myaccount.google.com"],
            adapter: .gmail,
            symbolName: "envelope.badge.fill",
            colorHex: "#EA4335",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Hỗ trợ đọc hộp thư & tóm tắt email cần xử lý."
        ),
        ServicePreset(
            id: "zalo-oa",
            name: "Zalo OA",
            shortName: "Zalo OA",
            category: .sales,
            urlString: "https://oa.zalo.me/chat",
            allowedAuthHosts: ["zalo.me", "oa.zalo.me", "id.zalo.me"],
            adapter: .zalo,
            symbolName: "building.2.crop.circle.fill",
            colorHex: "#0052CC",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Giữ chuyển tab quản lý OA trong cùng cửa sổ."
        ),
        ServicePreset(
            id: "whatsapp",
            name: "WhatsApp",
            shortName: "WhatsApp",
            category: .messaging,
            urlString: "https://web.whatsapp.com",
            allowedAuthHosts: ["web.whatsapp.com", "whatsapp.com"],
            adapter: .whatsapp,
            symbolName: "phone.bubble.left.fill",
            colorHex: "#25D366",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "slack",
            name: "Slack",
            shortName: "Slack",
            category: .work,
            urlString: "https://app.slack.com/client",
            allowedAuthHosts: ["slack.com", "app.slack.com", "accounts.google.com"],
            adapter: .slack,
            symbolName: "number.square.fill",
            colorHex: "#4A154B",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "teams",
            name: "Microsoft Teams",
            shortName: "Teams",
            category: .work,
            urlString: "https://teams.microsoft.com",
            allowedAuthHosts: ["teams.microsoft.com", "login.microsoftonline.com", "microsoft.com"],
            adapter: .teams,
            symbolName: "person.3.fill",
            colorHex: "#5B5FC7",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "lark",
            name: "Lark",
            shortName: "Lark",
            category: .work,
            urlString: "https://www.larksuite.com/messenger/",
            allowedAuthHosts: ["larksuite.com", "feishu.cn", "accounts.google.com"],
            adapter: .generic,
            symbolName: "bird.fill",
            colorHex: "#3370FF",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "google-chat",
            name: "Google Chat",
            shortName: "GChat",
            category: .work,
            urlString: "https://mail.google.com/chat/",
            allowedAuthHosts: ["mail.google.com", "chat.google.com", "accounts.google.com"],
            adapter: .generic,
            symbolName: "ellipsis.message.fill",
            colorHex: "#00AC47",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "discord",
            name: "Discord",
            shortName: "Discord",
            category: .messaging,
            urlString: "https://discord.com/app",
            allowedAuthHosts: ["discord.com"],
            adapter: .discord,
            symbolName: "headphones.circle.fill",
            colorHex: "#5865F2",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "instagram",
            name: "Instagram",
            shortName: "IG",
            category: .messaging,
            urlString: "https://www.instagram.com/direct/inbox/",
            allowedAuthHosts: ["instagram.com", "www.instagram.com", "facebook.com"],
            adapter: .generic,
            symbolName: "camera.circle.fill",
            colorHex: "#E1306C",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "pancake",
            name: "Pancake",
            shortName: "Pancake",
            category: .sales,
            urlString: "https://pages.fm",
            allowedAuthHosts: ["pages.fm", "pancake.vn", "facebook.com"],
            adapter: .generic,
            symbolName: "tray.full.fill",
            colorHex: "#0EA5E9",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "meta-business",
            name: "Meta Business",
            shortName: "Meta",
            category: .sales,
            urlString: "https://business.facebook.com/latest/inbox",
            allowedAuthHosts: ["business.facebook.com", "facebook.com"],
            adapter: .generic,
            symbolName: "briefcase.fill",
            colorHex: "#1877F2",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "shopee-seller",
            name: "Shopee Seller",
            shortName: "Shopee",
            category: .sales,
            urlString: "https://banhang.shopee.vn",
            allowedAuthHosts: ["banhang.shopee.vn", "shopee.vn", "accounts.shopee.vn"],
            adapter: .generic,
            symbolName: "bag.fill",
            colorHex: "#EE4D2D",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "tiktok-shop",
            name: "TikTok Shop",
            shortName: "TT Shop",
            category: .sales,
            urlString: "https://seller-vn.tiktok.com",
            allowedAuthHosts: ["seller-vn.tiktok.com", "tiktok.com"],
            adapter: .generic,
            symbolName: "storefront.fill",
            colorHex: "#111827",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "chatgpt",
            name: "ChatGPT",
            shortName: "ChatGPT",
            category: .ai,
            urlString: "https://chatgpt.com",
            allowedAuthHosts: ["chatgpt.com", "auth.openai.com", "accounts.google.com"],
            adapter: .generic,
            symbolName: "sparkles",
            colorHex: "#10A37F",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "claude",
            name: "Claude",
            shortName: "Claude",
            category: .ai,
            urlString: "https://claude.ai",
            allowedAuthHosts: ["claude.ai", "accounts.google.com"],
            adapter: .generic,
            symbolName: "brain.head.profile",
            colorHex: "#D97757",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "gemini",
            name: "Gemini",
            shortName: "Gemini",
            category: .ai,
            urlString: "https://gemini.google.com",
            allowedAuthHosts: ["gemini.google.com", "accounts.google.com"],
            adapter: .generic,
            symbolName: "sparkle",
            colorHex: "#4285F4",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: nil
        ),
        ServicePreset(
            id: "custom",
            name: "Trang web tùy chỉnh",
            shortName: "Web",
            category: .custom,
            urlString: "https://",
            allowedAuthHosts: [],
            adapter: .generic,
            symbolName: "globe",
            colorHex: "#475569",
            defaultAlwaysAwake: false,
            userAgentHint: nil,
            notes: "Thêm bất kỳ công cụ chat, mail hoặc dashboard web nội bộ nào."
        ),
    ]

    static func preset(for id: String) -> ServicePreset? {
        presets.first { $0.id == id }
    }

    static func allowedHosts(for account: ChatAccount) -> [String] {
        var hosts = preset(for: account.serviceID)?.allowedAuthHosts ?? []
        if let u = URL(string: account.urlString), let h = u.host?.lowercased(), !hosts.contains(h) {
            hosts.append(h)
        }
        // Common SSO identity providers so logins stay inside the account's isolated session
        hosts.append(contentsOf: ["login.microsoftonline.com", "login.live.com", "accounts.google.com", "appleid.apple.com"])
        return Array(Set(hosts))
    }

    static func starterAccounts() -> [ChatAccount] {
        [
            ChatAccount(serviceID: "zalo", name: "Zalo Cá nhân", urlString: "https://chat.zalo.me", adapter: .zalo, category: .messaging, colorHex: "#0068FF", symbolName: "bubble.left.and.bubble.right.fill", alwaysAwake: false, autoSleepMinutes: 25, includeInDigest: true, allowCloudAI: false, sortOrder: 0),
            ChatAccount(serviceID: "zalo", name: "Zalo Agency", urlString: "https://chat.zalo.me", adapter: .zalo, category: .messaging, colorHex: "#0284C7", symbolName: "bubble.left.and.bubble.right.fill", alwaysAwake: false, autoSleepMinutes: 25, includeInDigest: true, allowCloudAI: false, sortOrder: 1),
            ChatAccount(serviceID: "telegram", name: "Telegram", urlString: "https://web.telegram.org/k/", adapter: .telegram, category: .messaging, colorHex: "#24A1DE", symbolName: "paperplane.fill", alwaysAwake: false, autoSleepMinutes: 30, includeInDigest: true, allowCloudAI: false, sortOrder: 2),
            ChatAccount(serviceID: "messenger", name: "Messenger", urlString: "https://www.messenger.com", adapter: .messenger, category: .messaging, colorHex: "#0084FF", symbolName: "bolt.horizontal.circle.fill", alwaysAwake: false, autoSleepMinutes: 25, includeInDigest: true, allowCloudAI: false, sortOrder: 3),
            ChatAccount(serviceID: "fpt-chat", name: "FPT Chat", urlString: "https://chat.fpt.com", adapter: .fptChat, category: .work, colorHex: "#F37021", symbolName: "bubble.left.and.text.bubble.right.fill", alwaysAwake: true, autoSleepMinutes: 60, includeInDigest: true, allowCloudAI: false, sortOrder: 4),
            ChatAccount(serviceID: "outlook", name: "Outlook", urlString: "https://outlook.office.com/mail/", adapter: .outlook, category: .work, colorHex: "#0078D4", symbolName: "envelope.fill", alwaysAwake: false, autoSleepMinutes: 30, includeInDigest: true, allowCloudAI: false, sortOrder: 5),
        ]
    }
}
