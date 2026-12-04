import Foundation

// Compile this test together with Sources/UpdateAppcast.swift using swiftc.
@main
struct UpdateAppcastTests {
    static func main() throws {
        let host = UpdateHost(system: .init(majorVersion: 14, minorVersion: 6, patchVersion: 0),
                              appleSilicon: false)
        let feed = Data("""
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:minimumAutoupdateVersion>4</sparkle:minimumAutoupdateVersion>
              <enclosure url="https://example.test/latest.zip"
                sparkle:version="11" sparkle:shortVersionString="1.2.0" />
            </item>
            <item>
              <enclosure url="https://example.test/old.zip"
                sparkle:version="3" sparkle:shortVersionString="1.0.2" />
            </item>
            <item>
              <enclosure url="https://example.test/bridge.zip"
                sparkle:version="4" sparkle:shortVersionString="1.0.3" />
            </item>
            <item>
              <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
              <enclosure url="https://example.test/future.zip"
                sparkle:version="15" sparkle:shortVersionString="2.0" />
            </item>
            <item>
              <sparkle:minimumAutoupdateVersion>20</sparkle:minimumAutoupdateVersion>
              <sparkle:minimumUpdateVersion>20</sparkle:minimumUpdateVersion>
              <enclosure url="https://example.test/requires-build-20.zip"
                sparkle:version="21" sparkle:shortVersionString="3.0" />
            </item>
          </channel>
        </rss>
        """.utf8)
        let fallback = Data("""
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:version>11</sparkle:version>
              <sparkle:shortVersionString>1.2.0</sparkle:shortVersionString>
              <sparkle:minimumAutoupdateVersion>4</sparkle:minimumAutoupdateVersion>
              <enclosure url="https://example.test/latest.zip" />
            </item>
            <item>
              <sparkle:version>2</sparkle:version>
              <enclosure url="https://example.test/old.zip" />
            </item>
          </channel>
        </rss>
        """.utf8)
        let bridge = UpdateFinding.available(.init(version: "1.0.3", build: "4"))
        let latest = UpdateFinding.available(.init(version: "1.2.0", build: "11"))
        let cases: [(Data, String, UpdateFinding)] = [
            (feed, "2", bridge),
            (feed, "3", bridge),
            (feed, "4", latest),
            (feed, "10", latest),
            (feed, "11", .current),
            (feed, "12", .current),
            (fallback, "2", latest),
            (fallback, "3", latest),
        ]
        var failures = 0
        for (data, installedBuild, expected) in cases {
            let actual = try UpdateAppcast.finding(in: data, bundleID: "test.update-fixture",
                                                   requiresIdentifier: false, installedBuild: installedBuild, host: host)
            if actual != expected {
                failures += 1
                print("FAIL installed build \(installedBuild): expected \(expected), got \(actual)")
            }
        }
        print("\(cases.count - failures)/\(cases.count) update selection cases passed")
        if failures > 0 { exit(EXIT_FAILURE) }
    }
}
