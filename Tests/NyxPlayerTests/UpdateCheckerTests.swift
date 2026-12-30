import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class UpdateCheckerTests: XCTestCase {
    func testSemanticVersionParsingAndComparison() {
        XCTAssertEqual(SemanticVersion("1.2.1"), SemanticVersion("v1.2.1"))
        XCTAssertEqual(SemanticVersion("V1.2"), SemanticVersion("1.2.0"))
        XCTAssertTrue(SemanticVersion("1.2.2")! > SemanticVersion("1.2.1")!)
        XCTAssertTrue(SemanticVersion("1.10.0")! > SemanticVersion("1.2.9")!)
        XCTAssertTrue(SemanticVersion("2.0.0")! > SemanticVersion("1.9.9")!)
        XCTAssertFalse(SemanticVersion("1.2.1")! > SemanticVersion("1.2.1")!)
        XCTAssertNil(SemanticVersion(""))
        XCTAssertNil(SemanticVersion("1.2.3-beta.1"))
        XCTAssertNil(SemanticVersion("1.2.3.4"))
        XCTAssertNil(SemanticVersion("abc"))
    }

    func testEvaluateDetectsNewerReleaseAndValidatesGitHubURLs() {
        let json = """
        {
          "tag_name": "v1.2.2",
          "html_url": "https://github.com/jeromychu23/Nyx-Player/releases/tag/v1.2.2",
          "body": "### 修正\\n- 新增檢查更新",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Nyx-Player-1.2.2-arm64.sha256",
              "browser_download_url": "https://github.com/jeromychu23/Nyx-Player/releases/download/v1.2.2/Nyx-Player-1.2.2-arm64.sha256"
            },
            {
              "name": "Nyx-Player-1.2.2-arm64.dmg",
              "browser_download_url": "https://github.com/jeromychu23/Nyx-Player/releases/download/v1.2.2/Nyx-Player-1.2.2-arm64.dmg"
            }
          ]
        }
        """
        let result = UpdateChecker.evaluate(data: Data(json.utf8), currentVersion: "1.2.1")
        guard case .available(let release) = result else {
            XCTAssertTrue(false, "Expected available release, got \(result)")
            return
        }
        XCTAssertEqual(release.tag, "v1.2.2")
        XCTAssertEqual(release.pageURL.absoluteString, "https://github.com/jeromychu23/Nyx-Player/releases/tag/v1.2.2")
        XCTAssertEqual(release.dmgURL?.absoluteString, "https://github.com/jeromychu23/Nyx-Player/releases/download/v1.2.2/Nyx-Player-1.2.2-arm64.dmg")
        XCTAssertTrue(release.notes.contains("新增檢查更新"))

        let upToDate = UpdateChecker.evaluate(data: Data(json.utf8), currentVersion: "1.2.2")
        XCTAssertEqual(upToDate, .upToDate(current: SemanticVersion("1.2.2")!))

        let newerLocal = UpdateChecker.evaluate(data: Data(json.utf8), currentVersion: "1.3.0")
        XCTAssertEqual(newerLocal, .upToDate(current: SemanticVersion("1.3.0")!))
    }

    func testEvaluateRejectsUntrustedURLsAndIgnoresPrereleases() {
        let untrusted = """
        {
          "tag_name": "v2.0.0",
          "html_url": "https://evil.example.com/phish",
          "body": "notes",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Nyx-Player-2.0.0-arm64.dmg",
              "browser_download_url": "http://github.com/jeromychu23/Nyx-Player/releases/download/v2.0.0/Nyx-Player-2.0.0-arm64.dmg"
            }
          ]
        }
        """
        guard case .available(let release) = UpdateChecker.evaluate(data: Data(untrusted.utf8), currentVersion: "1.2.1") else {
            XCTAssertTrue(false, "Expected release with safe fallback page URL")
            return
        }
        XCTAssertEqual(release.pageURL, UpdateChecker.releasesPageURL)
        XCTAssertNil(release.dmgURL)

        let prerelease = """
        {
          "tag_name": "v2.0.0",
          "draft": false,
          "prerelease": true
        }
        """
        XCTAssertEqual(UpdateChecker.evaluate(data: Data(prerelease.utf8), currentVersion: "1.2.1"),
                       .upToDate(current: SemanticVersion("1.2.1")!))
    }
}
