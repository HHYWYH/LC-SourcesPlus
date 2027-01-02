import XCTest

/// Logic tests, run on the iOS simulator via the
/// LCSourcesPlusTests scheme (CI runs them before building).
/// The test bundle compiles the plugin sources directly, so
/// internal types are reachable without @testable import.
final class LogicTests: XCTestCase {

    func testVersionComparison() {
        XCTAssertEqual(VersionComparator.compare("1.0", "1.0.0"),
                       .orderedSame)
        XCTAssertEqual(VersionComparator.compare("v2.1.0", "2.0.9"),
                       .orderedDescending)
        XCTAssertEqual(VersionComparator.compare("1.0-beta", "1.0"),
                       .orderedAscending)
        XCTAssertEqual(VersionComparator.compareBuild("8", "7"),
                       .orderedDescending)
    }

    func testComparableStripsHashOnly() {
        XCTAssertEqual(
            VersionComparator.comparable("1.0-a1b2c3d"), "1.0")
        XCTAssertEqual(
            VersionComparator.comparable("1.0-beta10"), "1.0-beta10")
        XCTAssertEqual(
            VersionComparator.comparable("2.1.0"), "2.1.0")
        // Source lower than installed: no update.
        XCTAssertEqual(
            VersionComparator.compare(
                VersionComparator.comparable("2.0"),
                VersionComparator.comparable("1.9-a1b2c3d")),
            .orderedDescending)
        // Hash-only difference: no update.
        XCTAssertEqual(
            VersionComparator.compare(
                VersionComparator.comparable("1.0-a1b2c3d"),
                VersionComparator.comparable("1.0-9f8e7d6")),
            .orderedSame)
    }

    func testDiagnosticsSanitizesQuery() {
        XCTAssertEqual(
            DiagnosticsLog.sanitized(
                "fetch https://x.example/s.json?token=abc HTTP 200"),
            "fetch https://x.example/s.json HTTP 200")
    }

    func testGitHubRepoFromReleaseURL() {
        XCTAssertEqual(
            GitHubBinding.repo(fromReleaseURL: URL(
                string: "https://github.com/o/r/releases/download/v1/a.ipa")),
            "o/r")
        XCTAssertNil(GitHubBinding.repo(fromReleaseURL: URL(
            string: "https://github.com/o/r")))
        XCTAssertNil(GitHubBinding.repo(fromReleaseURL: URL(
            string: "https://example.com/o/r/releases/download/v1/a.ipa")))
    }

    func testCatalogParsing() {
        let json = #"{"schemaVersion":1,"plugins":[{"id":"a","name":"A","author":"x","repo":"x/a","placement":"uiaddons","installName":"A.dylib","approved":{"version":"1.0","build":3,"uuids":{"arm64":"abcd"}}},{"id":"bad"}]}"#
        let parsed = PluginCatalogStore.parse(Data(json.utf8))
        XCTAssertEqual(parsed?.count, 1)
        XCTAssertEqual(parsed?.first?.approvedBuild, 3)
        XCTAssertEqual(parsed?.first?.approvedUUIDs, ["ABCD"])
        XCTAssertNil(PluginCatalogStore.parse(
            Data(#"{"schemaVersion":2,"plugins":[]}"#.utf8)))
    }

    /// Signature-space injection on a synthetic thin arm64
    /// Mach-O (header + one LC_SEGMENT_64 __LINKEDIT, slack
    /// after the load commands).
    func testSignatureSpaceInjection() throws {
        var data = Data(count: 4096)
        func put32(_ v: UInt32, _ o: Int) {
            withUnsafeBytes(of: v.littleEndian) {
                data.replaceSubrange(o..<o + 4, with: $0)
            }
        }
        func put64(_ v: UInt64, _ o: Int) {
            withUnsafeBytes(of: v.littleEndian) {
                data.replaceSubrange(o..<o + 8, with: $0)
            }
        }
        put32(0xfeedfacf, 0); put32(0x0100000c, 4); put32(6, 12)
        put32(1, 16); put32(72, 20) // ncmds, sizeofcmds
        put32(0x19, 32); put32(72, 36) // LC_SEGMENT_64
        data.replaceSubrange(40..<50, with: Data("__LINKEDIT".utf8))
        put64(0, 72); put64(4096, 80) // fileoff, filesize
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "sig-test-\(UUID().uuidString).dylib")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertTrue(
            try PluginHostSymbols.prepareSignatureSpace(file: tmp))
        XCTAssertGreaterThan(try Data(contentsOf: tmp).count, 4096)
        XCTAssertFalse(
            try PluginHostSymbols.prepareSignatureSpace(file: tmp))
    }

    func testBackupRollback() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rollback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orig = dir.appendingPathComponent("A.dylib")
        let bak = dir.appendingPathComponent("A.dylib.bak")
        try Data("old".utf8).write(to: orig)
        try FileManager.default.moveItem(at: orig, to: bak)
        PluginFileRollback.restore([(from: orig, to: bak)])
        XCTAssertEqual(
            try String(contentsOf: orig, encoding: .utf8), "old")
    }

    @MainActor
    func testDisabledStateAndDataPathGuard() {
        XCTAssertEqual(PluginInstallState.disabled(label: "1.2")
            .label.contains("1.2"), true)
        XCTAssertFalse(
            PluginCatalogStore.isSafeDataPath("PluginDisabled"))
        XCTAssertFalse(
            PluginCatalogStore.isSafeDataPath("PluginBackups"))
        XCTAssertTrue(
            PluginCatalogStore.isSafeDataPath("SomePlugin"))
    }

    func testInstallOriginMatch() {
        let record = InstallOrigin(source: "https://a.example/s.json",
                                   repo: "me/app",
                                   installedVersion: "1.0",
                                   installedBuild: "5")
        XCTAssertEqual(OriginMatch.match(
            record, source: "https://a.example/s.json", repo: "me/app",
            version: "1.0", build: "5"), .same)
        XCTAssertEqual(OriginMatch.match(
            record, source: "https://b.example/s.json", repo: "me/app",
            version: "1.0", build: "5"), .other)
        XCTAssertEqual(OriginMatch.match(
            record, source: "https://a.example/s.json", repo: "other/app",
            version: "1.0", build: "5"), .other)
        // External replacement: scanned version moved on.
        XCTAssertEqual(OriginMatch.match(
            record, source: "https://a.example/s.json", repo: "me/app",
            version: "1.1", build: "5"), .unknown)
        XCTAssertEqual(OriginMatch.match(
            nil, source: "https://a.example/s.json", repo: nil,
            version: "1.0", build: nil), .unknown)
        XCTAssertTrue(OriginMatch.allowsSilent(.same, sourceCount: 3))
        XCTAssertFalse(OriginMatch.allowsSilent(.other, sourceCount: 1))
        XCTAssertTrue(OriginMatch.allowsSilent(.unknown, sourceCount: 1))
        XCTAssertFalse(OriginMatch.allowsSilent(.unknown, sourceCount: 2))
    }
}
