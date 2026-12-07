import Foundation
import Observation

struct OTAReleaseInfo: Equatable {
    let tagName: String
    let version: String
    let title: String
    let notes: String
    let htmlURL: URL?
    let ipaDownloadURL: URL?
    let apkDownloadURL: URL?
    let publishedAt: String
}

@Observable
@MainActor
final class OTAUpdateManager {
    static let githubRepo = "garfnadeck/canondrop"
    static let sideStoreSourceURLString = "https://raw.githubusercontent.com/garfnadeck/canondrop/main/altstore-source.json"

    var isChecking = false
    var latestRelease: OTAReleaseInfo?
    var hasUpdate = false
    var statusMessage: String = "Toque para verificar atualizações no GitHub."
    var errorMessage: String?

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.0"
    }

    var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
    }

    var releasesPageURL: URL {
        URL(string: "https://github.com/\(Self.githubRepo)/releases")!
    }

    var sideStoreAddSourceURL: URL? {
        guard let encoded = Self.sideStoreSourceURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "sidestore://source?url=\(encoded)")
    }

    func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil
        statusMessage = "Consultando GitHub Releases..."
        defer { isChecking = false }

        guard let url = URL(string: "https://api.github.com/repos/\(Self.githubRepo)/releases/latest") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("CanonDrop-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                errorMessage = "Resposta inválida do GitHub."
                return
            }
            if http.statusCode == 404 {
                statusMessage = "Nenhum release publicado ainda no GitHub."
                hasUpdate = false
                return
            }
            guard (200...299).contains(http.statusCode) else {
                errorMessage = "GitHub retornou HTTP \(http.statusCode)."
                return
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                errorMessage = "Não foi possível ler os dados do release."
                return
            }

            let cleanVersion = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            let title = (json["name"] as? String)?.isEmpty == false ? (json["name"] as! String) : tag
            let notes = (json["body"] as? String) ?? ""
            let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:))
            let publishedAt = (json["published_at"] as? String) ?? ""

            var ipaURL: URL?
            var apkURL: URL?
            if let assets = json["assets"] as? [[String: Any]] {
                for asset in assets {
                    let name = (asset["name"] as? String)?.lowercased() ?? ""
                    let dl = (asset["browser_download_url"] as? String).flatMap(URL.init(string:))
                    if name.hasSuffix(".ipa") { ipaURL = dl }
                    if name.hasSuffix(".apk") { apkURL = dl }
                }
            }

            let info = OTAReleaseInfo(
                tagName: tag,
                version: cleanVersion,
                title: title,
                notes: notes,
                htmlURL: htmlURL,
                ipaDownloadURL: ipaURL,
                apkDownloadURL: apkURL,
                publishedAt: publishedAt
            )
            self.latestRelease = info
            self.hasUpdate = Self.isVersion(cleanVersion, newerThan: currentVersion)
            self.statusMessage = self.hasUpdate
                ? "Nova versão \(tag) disponível!"
                : "Você já está na versão mais recente (v\(currentVersion))."
        } catch {
            errorMessage = "Sem conexão com o GitHub: \(error.localizedDescription)"
            statusMessage = "Não foi possível verificar atualizações."
        }
    }

    static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let rParts = remote.split(separator: ".").compactMap { Int($0) }
        let lParts = local.split(separator: ".").compactMap { Int($0) }
        let maxCount = max(rParts.count, lParts.count)
        for i in 0..<maxCount {
            let r = i < rParts.count ? rParts[i] : 0
            let l = i < lParts.count ? lParts[i] : 0
            if r != l { return r > l }
        }
        return false
    }
}
