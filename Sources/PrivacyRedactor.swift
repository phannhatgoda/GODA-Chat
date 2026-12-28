import Foundation

enum PrivacyRedactor {
    struct Result {
        let text: String
        let redactionCount: Int
    }

    static func redact(_ input: String, settings: AISettings) -> Result {
        guard settings.redactPIIBeforeCloud else {
            return Result(text: input, redactionCount: 0)
        }
        var output = input
        var count = 0

        func replacePattern(_ pattern: String, with replacement: String, options: NSRegularExpression.Options = [.caseInsensitive]) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            let matches = regex.numberOfMatches(in: output, options: [], range: range)
            if matches > 0 {
                count += matches
                output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: replacement)
            }
        }

        if settings.redactBankAndOTP {
            // API keys / secrets / bearer tokens
            replacePattern(#"(sk-[A-Za-z0-9\-_]{16,}|AIza[0-9A-Za-z\-_]{20,}|gsk_[A-Za-z0-9]{16,}|ghp_[A-Za-z0-9]{20,}|gz_[A-Za-z0-9\-_]{16,})"#, with: "[SECRET_KEY]")
            // OTP / password mentions
            replacePattern(#"(?i)(otp|mã xác nhận|mã bảo mật|mật khẩu|password|pass)\s*(?:[:=\-]|\blà\b)?\s*([^\s,;]{4,24})"#, with: "$1: [ĐÃ_ẨN]")
            // Credit card / long bank account numbers (12-19 digits with optional spaces/dashes)
            replacePattern(#"\b(?:\d[ -]?){13,19}\b"#, with: "[SỐ_THẺ/TK]")
        }

        if settings.redactIDNumbers {
            // Vietnam CCCD (12 digits) or CMND (9 digits preceded by label)
            replacePattern(#"(?i)(cccd|cmnd|căn cước|mst|mã số thuế)\s*[:=\-]*\s*(\d{9,14})"#, with: "$1: [ĐÃ_ẨN]")
        }

        if settings.redactEmails {
            replacePattern(#"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, with: "[EMAIL]")
        }

        if settings.redactPhones {
            // VN phone numbers (+84 or 0 followed by 9-10 digits)
            replacePattern(#"(?:\+84|0)(?:\s|\.|-)?(?:3|5|7|8|9)(?:[\s.\-]?\d){8}\b"#, with: "[SĐT]")
        }

        if settings.redactTokensInURLs {
            // Mask sensitive query parameters inside URLs
            replacePattern(#"([?&](?:token|access_token|key|api_key|sig|signature|auth|password|code)=)[^&\s"'<>]+"#, with: "$1[ẨN]")
        }

        return Result(text: output, redactionCount: count)
    }
}
