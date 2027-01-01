import Foundation
import Security

enum ProFeature: String, CaseIterable, Identifiable {
    case joystick
    case gpx
    case unlimitedSaved
    case realisticDriving
    case extraThemes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .joystick: return "Live Virtual Joystick"
        case .gpx: return "GPX Import & Export"
        case .unlimitedSaved: return "Unlimited Saved Places"
        case .realisticDriving: return "Traffic, Loop & GPS Drift"
        case .extraThemes: return "Extra Accent Themes"
        }
    }

    var icon: String {
        switch self {
        case .joystick: return "gamecontroller.fill"
        case .gpx: return "doc.badge.arrow.up"
        case .unlimitedSaved: return "bookmark.fill"
        case .realisticDriving: return "car.fill"
        case .extraThemes: return "paintpalette.fill"
        }
    }

    var summary: String {
        switch self {
        case .joystick: return "Smooth 360° live steering with adjustable speed."
        case .gpx: return "Import .gpx tracks and export routes to share."
        case .unlimitedSaved: return "Save more than 5 favorite spots and routes."
        case .realisticDriving: return "Stop-and-go traffic, loop, bounce, and natural drift."
        case .extraThemes: return "Unlock Orange, Pink, Mint, and Purple accents."
        }
    }
}

/// Manages supporter/donation unlocks using Keychain storage and an optional
/// remote HTTPS license-verification endpoint.
@MainActor
final class ProManager: ObservableObject {
    // MARK: - Supporter Payment & Verification Configuration
    static let upiID = "9892587837@fam"
    static let upiPayeeName = "PinDrop"
    static let suggestedAmountINR = "199"
    static let usdcBaseAddress = "0xF00B1564D88AA0cdcBcf7CAfFdf57f2ff260Fbe3"

    /// Live HTTPS endpoint that accepts POST {"key": "..."} and returns {"valid": true}.
    static let verifyEndpointURL: String = "https://pindrop-supporter-verify.kenlandon8-600.workers.dev/verify"

    static let freeSavedLimit = 5
    static let freeAccentCount = 3 // Blue, Indigo, Teal

    private static let keychainService = "com.pindrop.app.supporter"
    private static let keychainAccount = "license_key"
    private static let unlockedKey = "pro_unlocked_cached"
    private static let verifiedAtKey = "pro_verified_at"

    @Published private(set) var isSupporter: Bool = true
    @Published private(set) var activeKey: String?
    @Published private(set) var isVerifying: Bool = false
    @Published var statusMessage: String?

    init() {
        activeKey = readKeychain()
        isSupporter = true
    }

    func isUnlocked(_ feature: ProFeature) -> Bool {
        isSupporter
    }

    func canSaveMore(currentCount: Int) -> Bool {
        isSupporter || currentCount < Self.freeSavedLimit
    }

    func canUseAccent(index: Int) -> Bool {
        isSupporter || index < Self.freeAccentCount
    }

    /// Generates a standard UPI payment deep link (`upi://pay?...`).
    static func upiURL(amount: String = suggestedAmountINR, note: String = "PinDrop Supporter") -> URL? {
        var comps = URLComponents()
        comps.scheme = "upi"
        comps.host = "pay"
        comps.queryItems = [
            URLQueryItem(name: "pa", value: upiID),
            URLQueryItem(name: "pn", value: upiPayeeName),
            URLQueryItem(name: "am", value: amount),
            URLQueryItem(name: "cu", value: "INR"),
            URLQueryItem(name: "tn", value: note)
        ]
        return comps.url
    }

    func redeem(key rawKey: String) async -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count >= 8 else {
            statusMessage = "Please enter a valid supporter key."
            return false
        }

        // If no remote verification endpoint is configured yet, tell the user clearly.
        guard !Self.verifyEndpointURL.isEmpty,
              let url = URL(string: Self.verifyEndpointURL),
              url.scheme == "https" else {
            statusMessage = "Configure verifyEndpointURL in ProManager.swift to enable online key checks."
            return false
        }

        isVerifying = true
        defer { isVerifying = false }

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 12
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["key": key])

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                statusMessage = "Key verification failed. Double-check your key and try again."
                return false
            }
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let valid = (json["valid"] as? Bool) ?? false
            guard valid else {
                statusMessage = (json["message"] as? String) ?? "That supporter key is not valid."
                return false
            }

            saveKeychain(key)
            activeKey = key
            isSupporter = true
            UserDefaults.standard.set(true, forKey: Self.unlockedKey)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.verifiedAtKey)
            statusMessage = "Thank you for supporting PinDrop!"
            return true
        } catch {
            statusMessage = "Network error: \(error.localizedDescription)"
            return false
        }
    }

    func removeKey() {
        deleteKeychain()
        activeKey = nil
        isSupporter = true
        UserDefaults.standard.set(true, forKey: Self.unlockedKey)
        UserDefaults.standard.removeObject(forKey: Self.verifiedAtKey)
        statusMessage = "Supporter key removed."
    }

    // MARK: - Keychain Helpers

    private func saveKeychain(_ value: String) {
        let data = Data(value.utf8)
        deleteKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func readKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
