#!/usr/bin/env swift
import CryptoKit
import Foundation

/// Local owner-only Ed25519 license key generator for GODA Chat Pro.
/// Reads your private key from `~/.config/goda-chat/license_ed25519.priv` (NEVER commit that file!).
///
/// Usage:
///   swift scripts/issue_license.swift "Anh Nam" pro 365
///   swift scripts/issue_license.swift "Chị Lan" lifetime 0
let args = CommandLine.arguments
guard args.count >= 2 else {
    print("Usage: swift scripts/issue_license.swift \"<Customer Name>\" [pro|team|lifetime] [days_valid_or_0_for_lifetime] [email]")
    exit(1)
}

let name = args[1]
let plan = args.count >= 3 ? args[2] : "pro"
let daysValid = args.count >= 4 ? (Int(args[3]) ?? 365) : 365
let email: String? = args.count >= 5 ? args[4] : nil

let privPath = NSHomeDirectory() + "/.config/goda-chat/license_ed25519.priv"
guard let b64 = try? String(contentsOfFile: privPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      let raw = Data(base64Encoded: b64),
      let privKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
    fputs("ERROR: Private key not found at \(privPath)\n", stderr)
    exit(2)
}

let df = DateFormatter()
df.locale = Locale(identifier: "en_US_POSIX")
df.dateFormat = "yyyy-MM-dd"
let issuedAt = df.string(from: Date())
let exp: String? = (daysValid > 0 && plan != "lifetime")
    ? df.string(from: Calendar.current.date(byAdding: .day, value: daysValid, to: Date())!)
    : nil

struct Payload: Codable {
    var name: String
    var email: String?
    var plan: String
    var exp: String?
    var issuedAt: String
}

func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

let payload = Payload(name: name, email: email, plan: plan, exp: exp, issuedAt: issuedAt)
let payloadData = try JSONEncoder().encode(payload)
let sigData = try privKey.signature(for: payloadData)
let keyString = "GODA-PRO-\(base64URLEncode(payloadData)).\(base64URLEncode(sigData))"

print("Customer : \(name)")
print("Plan     : \(plan)")
print("Expires  : \(exp ?? "Lifetime")")
print("Key      : \(keyString)")
