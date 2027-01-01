import Foundation
var failures = 0
func check(_ cond: Bool, _ name: String) {
    print(cond ? "PASS \(name)" : "FAIL \(name)")
    if !cond { failures += 1 }
}
// Version comparison
check(VersionComparator.compare("1.0", "1.0.0") == .orderedSame, "version equal trailing")
check(VersionComparator.compare("v2.1.0", "2.0.9") == .orderedDescending, "version v prefix")
check(VersionComparator.compare("1.0-beta", "1.0") == .orderedAscending, "prerelease lower")
check(VersionComparator.compareBuild("8", "7") == .orderedDescending, "build compare")
// Catalog parsing
let json = #"{"schemaVersion":1,"plugins":[{"id":"a","name":"A","author":"x","repo":"x/a","placement":"uiaddons","installName":"A.dylib","approved":{"version":"1.0","build":3,"uuids":{"arm64":"abcd"}}},{"id":"bad"}]}"#
let parsed = PluginCatalogStore.parse(Data(json.utf8))
check(parsed?.count == 1 && parsed?.first?.approvedBuild == 3
      && parsed?.first?.approvedUUIDs == ["ABCD"], "catalog parse tolerant")
check(PluginCatalogStore.parse(Data(#"{"schemaVersion":2,"plugins":[]}"#.utf8)) == nil,
      "catalog schema reject")
// Signature space injection on a synthetic thin arm64 Mach-O
// (header + one LC_SEGMENT_64 __LINKEDIT, slack after commands)
var data = Data(count: 4096)
func put32(_ v: UInt32, _ o: Int) { withUnsafeBytes(of: v.littleEndian) { data.replaceSubrange(o..<o+4, with: $0) } }
func put64(_ v: UInt64, _ o: Int) { withUnsafeBytes(of: v.littleEndian) { data.replaceSubrange(o..<o+8, with: $0) } }
put32(0xfeedfacf, 0); put32(0x0100000c, 4); put32(6, 12) // MH_DYLIB
put32(1, 16); put32(72, 20) // ncmds, sizeofcmds
put32(0x19, 32); put32(72, 36) // LC_SEGMENT_64
data.replaceSubrange(40..<50, with: Data("__LINKEDIT".utf8))
put64(0, 72); put64(4096, 80) // fileoff, filesize (cmd+40/+48)
let tmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("sig-test-\(UUID().uuidString).dylib")
try! data.write(to: tmp)
let injected = try! PluginHostSymbols.prepareSignatureSpace(file: tmp)
let after = try! Data(contentsOf: tmp)
check(injected && after.count > 4096, "signature space injected")
check(try! PluginHostSymbols.prepareSignatureSpace(file: tmp) == false,
      "signature space idempotent")
// Backup rollback
let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("rollback-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let orig = dir.appendingPathComponent("A.dylib")
let bak = dir.appendingPathComponent("A.dylib.bak")
try! Data("old".utf8).write(to: orig)
try! FileManager.default.moveItem(at: orig, to: bak)
PluginFileRollback.restore([(from: orig, to: bak)])
check((try? String(contentsOf: orig, encoding: .utf8)) == "old", "rollback restores")
print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
