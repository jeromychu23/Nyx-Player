import Foundation

struct SemanticVersion: Equatable, Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0 == "." || (48...57).contains($0.value) }) else {
            return nil
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty }),
              let major = Int(parts[0]),
              let minor = Int(parts[1]) else {
            return nil
        }
        let patch: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]) else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct UpdateRelease: Equatable {
    let version: SemanticVersion
    let tag: String
    let pageURL: URL
    let dmgURL: URL?
    let notes: String
}

enum UpdateCheckResult: Equatable {
    case available(UpdateRelease)
    case upToDate(current: SemanticVersion)
    case failed(String)
}

enum UpdateChecker {
    static let repositoryPath = "/jeromychu23/Nyx-Player"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos\(repositoryPath)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com\(repositoryPath)/releases")!

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: String?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case draft
            case prerelease
            case assets
        }
    }

    static func currentBundleVersion(_ bundle: Bundle = .main) -> String {
        (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    static func validatedReleaseURL(_ raw: String?, requiredPrefix: String) -> URL? {
        guard let raw,
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              url.path.hasPrefix(requiredPrefix) else {
            return nil
        }
        return url
    }

    static func evaluate(data: Data, currentVersion: String) -> UpdateCheckResult {
        guard let current = SemanticVersion(currentVersion) else {
            return .failed("無法識別目前 App 版本（\(currentVersion)）。")
        }
        let release: GitHubRelease
        do {
            release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            return .failed("無法解析 GitHub 版本資訊。")
        }
        if release.draft == true || release.prerelease == true {
            return .upToDate(current: current)
        }
        guard let remote = SemanticVersion(release.tagName) else {
            return .failed("遠端版本格式無效（\(release.tagName)）。")
        }
        guard remote > current else {
            return .upToDate(current: current)
        }
        let pageURL = validatedReleaseURL(release.htmlURL, requiredPrefix: "\(repositoryPath)/releases/")
            ?? releasesPageURL
        let dmgURL = (release.assets ?? [])
            .first(where: { $0.name.lowercased().hasSuffix("-arm64.dmg") })
            .flatMap { validatedReleaseURL($0.browserDownloadURL, requiredPrefix: "\(repositoryPath)/releases/download/") }
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .available(UpdateRelease(version: remote, tag: "v\(remote)",
                                        pageURL: pageURL, dmgURL: dmgURL, notes: notes))
    }

    static func check(currentVersion: String = currentBundleVersion(),
                      endpoint: URL = latestReleaseAPI,
                      session: URLSession = .shared,
                      completion: @escaping (UpdateCheckResult) -> Void) {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NyxPlayer/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, error in
            let result: UpdateCheckResult
            if let error {
                result = .failed("無法連線至 GitHub：\(error.localizedDescription)")
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                if http.statusCode == 403 || http.statusCode == 429 {
                    result = .failed("GitHub API 查詢次數暫時達上限，請稍後再試或直接前往 Releases 頁面。")
                } else {
                    result = .failed("GitHub 回應異常（HTTP \(http.statusCode)）。")
                }
            } else if let data {
                result = evaluate(data: data, currentVersion: currentVersion)
            } else {
                result = .failed("未收到版本資料。")
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }
}
