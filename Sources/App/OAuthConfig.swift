import Foundation

/// Loads build-time obfuscated OAuth credentials bundled from local `secrets.properties`.
/// Official keys are never committed to Git and never displayed in the app UI.
enum OAuthConfig {
    private struct DecodedSecrets: Decodable {
        let google_ios_client_id: String?
        let adobe_lightroom_client_id: String?
        let adobe_lightroom_client_secret: String?
        let adobe_lightroom_redirect_uri: String?
    }

    private static let loaded: DecodedSecrets = {
        guard let url = Bundle.main.url(forResource: "oauth_config", withExtension: "dat"),
              let raw = try? Data(contentsOf: url),
              raw.count > 36,
              raw.prefix(4) == Data("CD01".utf8) else {
            return DecodedSecrets(
                google_ios_client_id: nil,
                adobe_lightroom_client_id: nil,
                adobe_lightroom_client_secret: nil,
                adobe_lightroom_redirect_uri: nil
            )
        }
        let pad = Array(raw[4..<36])
        let cipher = Array(raw[36...])
        var plain = [UInt8](repeating: 0, count: cipher.count)
        for i in 0..<cipher.count {
            plain[i] = cipher[i] ^ pad[i % pad.count]
        }
        let plainData = Data(plain)
        return (try? JSONDecoder().decode(DecodedSecrets.self, from: plainData))
            ?? DecodedSecrets(
                google_ios_client_id: nil,
                adobe_lightroom_client_id: nil,
                adobe_lightroom_client_secret: nil,
                adobe_lightroom_redirect_uri: nil
            )
    }()

    static var builtInGoogleClientID: String {
        (loaded.google_ios_client_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var builtInAdobeClientID: String {
        (loaded.adobe_lightroom_client_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var builtInAdobeClientSecret: String {
        (loaded.adobe_lightroom_client_secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var builtInAdobeRedirectURI: String {
        let configured = (loaded.adobe_lightroom_redirect_uri ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? "https://garfnadeck.github.io/canondrop/lightroom-callback.html" : configured
    }

    static var builtInAdobeCallbackScheme: String {
        let uri = builtInAdobeRedirectURI
        if let scheme = URL(string: uri)?.scheme, !scheme.isEmpty, scheme != "http", scheme != "https" {
            return scheme
        }
        return "cloud.tsbp.canondrop"
    }

    static var hasBuiltInGoogleClientID: Bool { !builtInGoogleClientID.isEmpty }
    static var hasBuiltInAdobeClientID: Bool { !builtInAdobeClientID.isEmpty }
}
