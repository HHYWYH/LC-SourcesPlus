import CryptoKit
import Darwin
import Foundation
import SwiftUI

/// One-tap plugin import / uninstall (phase 1: uiaddons only).
/// Order is fixed by the finalized design: conflict check (UI) ->
/// download approved asset -> verify SHA-256 -> Mach-O check ->
/// arm64e patch (directory argument) -> sign -> verify with
/// checkCodeSignature -> back up old file outside the load path ->
/// atomic move-in under the fixed installName -> install record.
/// The signing callback's ok=true is NOT trusted: the probe proved
/// the signer silently skips bad files, so checkCodeSignature
/// decides. On any failure nothing is moved into UIAddOns.
enum PluginFileRollback {
    static func restore(_ moved: [(from: URL, to: URL)]) {
        for m in moved.reversed() {
            try? FileManager.default.moveItem(at: m.to, to: m.from)
        }
    }
}

struct PluginInstallRecord: Codable, Equatable {
    var version: String
    var build: Int?
    var path: String
    var uuids: [String]
}

enum PluginPaths {
    static var documents: URL? {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask).first
    }
    static var addOns: URL? {
        documents?.appendingPathComponent("Tweaks/UIAddOns")
    }
    /// Outside every load path; .bak suffix prevents accidental
    /// re-loading if copied back by hand.
    static var backups: URL? {
        documents?.appendingPathComponent("PluginBackups")
    }
    static func installURL(for plugin: CatalogPlugin) -> URL? {
        addOns?.appendingPathComponent(plugin.installName)
    }
    /// Disabled plugins park here, outside every load path.
    static var disabledDir: URL? {
        documents?.appendingPathComponent("PluginDisabled")
    }
    static func disabledURL(for plugin: CatalogPlugin) -> URL? {
        disabledDir?.appendingPathComponent(
            plugin.installName + ".off")
    }
    static func backupURL(for plugin: CatalogPlugin) -> URL? {
        backups?.appendingPathComponent(plugin.installName + ".bak")
    }
    /// The backup actually on disk. Older builds backed a
    /// disabled plugin up as "<name>.off.bak"; accept that too.
    static func existingBackupURL(
        for plugin: CatalogPlugin) -> URL? {
        guard let backups else { return nil }
        for name in [plugin.installName + ".bak",
                     plugin.installName + ".off.bak"] {
            let url = backups.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }
    /// Mirror copies other plugins may have made (e.g. LC高级后台
    /// mirrors UIAddOns -> Tweaks/global for guest capture).
    static func mirrorURLs(for plugin: CatalogPlugin) -> [URL] {
        var urls: [URL] = []
        if let documents {
            urls.append(documents.appendingPathComponent(
                "Tweaks/global/\(plugin.installName)"))
        }
        if let group = LiveContainerDiscovery.realAppGroupPath() {
            urls.append(group.appendingPathComponent(
                "LiveContainer/Tweaks/global/\(plugin.installName)"))
        }
        return urls
    }
    static var rescueText: String {
        L10n.t("若 LiveContainer 无法打开，用「文件」App 删除 LiveContainer/Tweaks/UIAddOns/ 下对应插件文件（及 Tweaks/global/ 下同名镜像），再重开。旧版备份在 LiveContainer/PluginBackups/（.bak 后缀），改回原名放回 UIAddOns 即可手动恢复。",
               "If LiveContainer won't open, delete the plugin file under LiveContainer/Tweaks/UIAddOns/ (and any same-name mirror under Tweaks/global/) in the Files app, then reopen. The previous version is backed up in LiveContainer/PluginBackups/ (.bak); rename it back into UIAddOns to restore manually.")
    }
}

@MainActor
final class PluginImportController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case working(String)
        case done
        case failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    private var downloadTask: URLSessionDownloadTask?
    private var progressObservation: NSKeyValueObservation?

    var isBusy: Bool {
        switch phase {
        case .downloading, .working: return true
        default: return false
        }
    }

    func cancel() {
        downloadTask?.cancel()
        task?.cancel()
    }

    func start(plugin: CatalogPlugin, store: PluginCatalogStore) {
        guard !isBusy else { return }
        phase = .downloading(0)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run(plugin: plugin, store: store)
                self.phase = .done
            } catch is CancellationError {
                self.phase = .idle
            } catch let error as PluginImportError {
                PluginImportLog.step("failed: \(error.message)")
                self.phase = .failed(error.message)
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
            self.downloadTask = nil
            self.progressObservation = nil
            store.refreshInstallStates()
        }
    }

    private func run(plugin: CatalogPlugin,
                     store: PluginCatalogStore) async throws {
        guard plugin.placement == "uiaddons", plugin.status == "active" else {
            throw PluginImportError(L10n.t(
                "该插件暂不支持一键导入。", "One-tap import is not supported for this plugin yet."))
        }
        guard let assetURL = plugin.approvedAssetURL,
              let expectedHash = plugin.approvedSHA256,
              let addOns = PluginPaths.addOns,
              let backups = PluginPaths.backups,
              let destination = PluginPaths.installURL(for: plugin) else {
            throw PluginImportError(L10n.t(
                "目录数据不完整，无法导入。", "Catalog data is incomplete; cannot import."))
        }
        // Independent temp directory: the arm64e patch function
        // enumerates a directory, a single file does nothing.
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let staged = work.appendingPathComponent(plugin.installName)

        PluginImportLog.reset(plugin: plugin)
        PluginImportLog.step("download start")
        try await download(assetURL, to: staged)
        PluginImportLog.step("download done")
        try Task.checkCancellation()

        phase = .working(L10n.t("校验文件…", "Verifying…"))
        let data = try Data(contentsOf: staged)
        let hash = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        guard hash == expectedHash.lowercased() else {
            throw PluginImportError(L10n.t(
                "下载文件与目录记录的哈希不一致，已中止，未移入。可能是上游资产已变更，待目录更新记录。",
                "Downloaded file does not match the catalog-recorded hash; aborted, nothing was installed. The upstream asset may have changed and the catalog record needs updating."))
        }
        PluginImportLog.step("hash ok")
        guard MachOUUIDs.isDylib(at: staged) else {
            throw PluginImportError(L10n.t(
                "下载文件不是有效的 dylib，已中止，未移入。",
                "Downloaded file is not a valid dylib; aborted, nothing was installed."))
        }

        phase = .working(L10n.t("修补并签名…", "Patching and signing…"))
        PluginImportLog.step("macho ok, patch start")
        try PluginHostSymbols.patchARM64e(directory: work)
        if try PluginHostSymbols.prepareSignatureSpace(file: staged) {
            PluginImportLog.step("no signature space, injected")
        }
        PluginImportLog.step("patch done, sign start")
        try await PluginHostSymbols.sign(file: staged)
        PluginImportLog.step("sign callback, verify start")
        guard PluginHostSymbols.checkSignature(file: staged) else {
            throw PluginImportError(L10n.t(
                "签名校验未通过，未移入。若尚未在 LiveContainer 配置证书，请先配置证书后重试。",
                "Signature verification failed; nothing was installed. If no certificate is configured in LiveContainer yet, configure one and retry."))
        }

        PluginImportLog.step("signature ok, move-in start")
        phase = .working(L10n.t("移入插件目录…", "Installing…"))
        try FileManager.default.createDirectory(
            at: addOns, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: backups, withIntermediateDirectories: true)
        // Back up the previous file (by install record path when
        // present) and any same-UUID duplicates under other names,
        // so two copies never load together.
        var toBackUp: [URL] = []
        if let record = store.installRecord(for: plugin.id) {
            toBackUp.append(URL(fileURLWithPath: record.path))
        }
        toBackUp.append(destination)
        if let parked = PluginPaths.disabledURL(for: plugin) {
            toBackUp.append(parked)
        }
        toBackUp.append(contentsOf: store.duplicateFiles(of: plugin))
        var seen = Set<String>()
        // Roll back on any failure after backing up: a failed
        // update must never leave the plugin missing from the
        // load directory.
        var moved: [(from: URL, to: URL)] = []
        let tempDestination = addOns.appendingPathComponent(
            ".\(plugin.installName).tmp-\(UUID().uuidString)")
        do {
            for old in toBackUp where seen.insert(old.path).inserted {
                guard FileManager.default.fileExists(atPath: old.path) else {
                    continue
                }
                // A parked "<name>.off" backs up as "<name>.bak"
                // so the restore lookup finds it; keep ".off.bak"
                // only when the active file is also being backed
                // up, so the two backups never overwrite.
                var backupName = old.lastPathComponent
                if backupName.hasSuffix(".off"),
                   !moved.contains(where: {
                       $0.from.lastPathComponent
                           == plugin.installName
                   }) {
                    backupName.removeLast(4)
                }
                let backup = backups.appendingPathComponent(
                    backupName + ".bak")
                try? FileManager.default.removeItem(at: backup)
                try FileManager.default.moveItem(at: old, to: backup)
                moved.append((old, backup))
            }
            // Atomic move-in under the fixed installName.
            try FileManager.default.copyItem(at: staged,
                                             to: tempDestination)
            try FileManager.default.moveItem(at: tempDestination,
                                             to: destination)
        } catch {
            try? FileManager.default.removeItem(at: tempDestination)
            PluginFileRollback.restore(moved)
            throw error
        }
        store.saveInstallRecord(
            PluginInstallRecord(
                version: plugin.approvedVersion,
                build: plugin.approvedBuild,
                path: destination.path,
                uuids: Array(MachOUUIDs.read(at: destination)).sorted()),
            for: plugin.id)
        PluginImportLog.step("done")
    }

    private func download(_ url: URL, to file: URL) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            let lock = NSLock()
            func resume(_ result: Result<Void, Error>) {
                lock.lock(); defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            var task: URLSessionDownloadTask!
            task = URLSession.shared.downloadTask(with: url) {
                temp, response, error in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if let error {
                    if (error as? URLError)?.code == .cancelled {
                        resume(.failure(CancellationError()))
                    } else {
                        resume(.failure(PluginImportError(L10n.t(
                            "下载失败：\(error.localizedDescription)",
                            "Download failed: \(error.localizedDescription)"))))
                    }
                    return
                }
                guard let temp, (200..<300).contains(code) else {
                    resume(.failure(PluginImportError(L10n.t(
                        "下载失败（HTTP \(code)）。目录记录的下载链接可能已失效，待目录更新记录。",
                        "Download failed (HTTP \(code)). The catalog-recorded link may be gone and the catalog record needs updating."))))
                    return
                }
                do {
                    try FileManager.default.moveItem(at: temp, to: file)
                    resume(.success(()))
                } catch {
                    resume(.failure(error))
                }
            }
            downloadTask = task
            progressObservation = task.progress.observe(
                \.fractionCompleted) { [weak self] progress, _ in
                let value = min(1, max(0, progress.fractionCompleted))
                Task { @MainActor in
                    guard let self, case .downloading = self.phase else {
                        return
                    }
                    self.phase = .downloading(value)
                }
            }
            task.resume()
        }
    }
}

/// Persistent step log for import diagnostics. Each step is
/// appended and flushed before the next begins, so if the host
/// crashes mid-import the last line names the crashing step.
/// Contains no sensitive data (plugin id/version/step names only).
enum PluginImportLog {
    static var url: URL? {
        PluginPaths.documents?
            .appendingPathComponent("PluginImport.log")
    }
    static func reset(plugin: CatalogPlugin) {
        guard let url else { return }
        let header = "import \(plugin.id) v\(plugin.approvedVersion) "
            + "\(ISO8601DateFormatter().string(from: Date()))\n"
        try? header.write(to: url, atomically: true, encoding: .utf8)
    }
    static func step(_ name: String) {
        guard let url,
              let handle = try? FileHandle(forWritingTo: url) else {
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(name)\n".utf8))
        try? handle.synchronize()
    }
    static func read() -> String? {
        guard let url else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct PluginImportError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Runtime lookup of LiveContainer host symbols (probe-verified in
/// builds 87/88). Missing symbols are a hard error, never a
/// silent move-in of an unsigned file.
enum PluginHostSymbols {
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        // RTLD_DEFAULT
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(handle, name)
    }

    static func patchARM64e(directory: URL) throws {
        guard let ptr = symbol("LCPatchAppBundleFixupARM64eSlice") else {
            throw PluginImportError(L10n.t(
                "找不到 LiveContainer 的 arm64e 修补函数，未移入。请确认使用最新版 LiveContainer。",
                "LiveContainer's arm64e patch function was not found; nothing was installed. Make sure LiveContainer is up to date."))
        }
        typealias Fn = @convention(c) (NSURL) -> Void
        unsafeBitCast(ptr, to: Fn.self)(directory as NSURL)
    }

    static func checkSignature(file: URL) -> Bool {
        guard let ptr = symbol("checkCodeSignature") else { return false }
        typealias Fn = @convention(c) (UnsafePointer<CChar>) -> Bool
        return file.path.withCString { unsafeBitCast(ptr, to: Fn.self)($0) }
    }

    static func sign(file: URL) async throws {
        let selector = NSSelectorFromString(
            "signFilesWithURLs:completionHandler:")
        guard let cls = NSClassFromString("LCUtils"),
              let method = class_getClassMethod(cls, selector) else {
            throw PluginImportError(L10n.t(
                "找不到 LiveContainer 的签名方法，未移入。请确认使用最新版 LiveContainer。",
                "LiveContainer's signing method was not found; nothing was installed. Make sure LiveContainer is up to date."))
        }
        // Call exactly as the device-verified probe (build 88):
        // named @convention(block) closure, NSProgress return
        // discarded without taking ownership.
        typealias Done = @convention(block) (Bool, NSError?) -> Void
        typealias Fn = @convention(c) (AnyClass, Selector, NSArray,
                                       Done) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let once = ResumeOnce()
        let (ok, error): (Bool, NSError?) =
            await withCheckedContinuation { continuation in
                let done: Done = { ok, error in
                    if once.claim() {
                        continuation.resume(returning: (ok, error))
                    }
                }
                _ = fn(cls, selector, [file] as NSArray, done)
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + 60) {
                    if once.claim() {
                        continuation.resume(returning: (false, NSError(
                            domain: "PluginImport", code: -2,
                            userInfo: [NSLocalizedDescriptionKey:
                                        "sign callback timeout 60s"])))
                    }
                }
            }
        guard ok else {
            // Full error (with temp path) goes to the log only;
            // the alert shows a short reason + error code.
            PluginImportLog.step(
                "sign error: \(error?.localizedDescription ?? "unknown")")
            let code = error.map { "（\($0.code)）" } ?? ""
            let codeEN = error.map { " (\($0.code))" } ?? ""
            throw PluginImportError(L10n.t(
                "签名失败，未移入\(code)。",
                "Signing failed; nothing was installed\(codeEN)."))
        }
    }

    private final class ResumeOnce {
        private var done = false
        private let lock = NSLock()
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    /// Some upstream dylibs ship without LC_CODE_SIGNATURE
    /// (no signature space reserved, e.g. LC-iOSNative v1.5).
    /// Evidence so far (inference, not yet device-verified
    /// end to end): builds 92/94/95 crashed inside sign on
    /// such a file while probe samples with
    /// -Wl,-adhoc_codesign signed fine, and build 97 stopped
    /// crashing once signature space was injected (but then
    /// failed with errSecCSSignatureInvalid -67045, see
    /// below). For thin arm64, inject the load command into
    /// the slack after the existing load commands and reserve
    /// signature space at EOF, extending __LINKEDIT, so the
    /// signer has room. Fat binaries without signature space
    /// are rejected outright (never sent to the signer, never
    /// thin-injected). Returns true when it modified the file.
    /// No fixed datasize floor is applied to an existing
    /// LC_CODE_SIGNATURE: signature size scales with page
    /// count, so a floor would reject valid small files;
    /// instead the injected structure is self-checked for
    /// consistency before anything is written or signed.
    static func prepareSignatureSpace(file: URL) throws -> Bool {
        guard var data = try? Data(contentsOf: file), data.count > 32 else {
            throw PluginImportError(L10n.t(
                "无法读取下载文件，未移入。",
                "Could not read the downloaded file; nothing was installed."))
        }
        func u32(_ offset: Int) -> UInt32 {
            guard offset >= 0, offset + 4 <= data.count else { return 0 }
            return data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }
        }
        func u64(_ offset: Int) -> UInt64 {
            guard offset >= 0, offset + 8 <= data.count else { return 0 }
            return data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }
        }
        func put32(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value) {
                data.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        func put64(_ value: UInt64, at offset: Int) {
            withUnsafeBytes(of: value) {
                data.replaceSubrange(offset..<(offset + 8), with: $0)
            }
        }
        func fail(_ zh: String, _ en: String) -> PluginImportError {
            PluginImportLog.step("signature space check failed")
            return PluginImportError(L10n.t(zh, en))
        }
        // Does the thin slice at `base` (length `sliceSize`)
        // carry an LC_CODE_SIGNATURE? Load-command traversal
        // is bounded by sizeofcmds and the slice end; a
        // malformed command stops the scan (treated as no
        // signature space found, never guessed past).
        func sliceHasCodeSignature(base: Int, sliceSize: Int) -> Bool {
            guard base >= 0, sliceSize > 32,
                  base + sliceSize <= data.count,
                  u32(base) == 0xfeedfacf else { return false }
            let ncmds = Int(u32(base + 16))
            let end = base + 32 + Int(u32(base + 20))  // + sizeofcmds
            guard end <= base + sliceSize else { return false }
            var at = base + 32
            for _ in 0..<min(ncmds, 1000) {
                let size = Int(u32(at + 4))
                guard size >= 8, at + size <= end else { break }
                if u32(at) == 0x1d, size >= 16 { return true }
                at += size
            }
            return false
        }

        let magic = u32(0)
        // Fat headers are big-endian; read little-endian the
        // magics appear byte-swapped: FAT_MAGIC 0xcafebabe ->
        // 0xbebafeca, FAT_MAGIC_64 0xcafebabf -> 0xbfbafeca.
        // (fat64 previously matched neither thin nor fat and
        // fell through to the signer; it is handled here.)
        if magic == 0xbebafeca || magic == 0xbfbafeca {
            let is64 = magic == 0xbfbafeca
            let count = min(Int(u32(4).byteSwapped), 8)
            let entrySize = is64 ? 32 : 20
            guard count > 0 else {
                throw fail("下载文件结构异常，未移入。",
                           "Downloaded file is malformed; nothing was installed.")
            }
            for i in 0..<count {
                let entry = 8 + i * entrySize
                let base = is64 ? Int(u64(entry + 8).byteSwapped)
                                : Int(u32(entry + 8).byteSwapped)
                let sliceSize = is64 ? Int(u64(entry + 16).byteSwapped)
                                     : Int(u32(entry + 12).byteSwapped)
                guard sliceHasCodeSignature(base: base,
                                            sliceSize: sliceSize) else {
                    throw fail(
                        "该插件为多架构包且缺少签名空间，暂不支持安装，未移入。请等待作者更新。",
                        "This plugin is a multi-architecture binary without reserved signature space; installation is not supported yet and nothing was installed. Please wait for the author to update it.")
                }
            }
            return false
        }

        guard magic == 0xfeedfacf else {
            throw fail("下载文件不是有效的 dylib，未移入。",
                       "Downloaded file is not a valid dylib; nothing was installed.")
        }
        let ncmds = Int(u32(16))
        let sizeofcmds = Int(u32(20))
        let cmdsEnd = 32 + sizeofcmds
        guard cmdsEnd <= data.count else {
            throw fail("下载文件结构异常，未移入。",
                       "Downloaded file is malformed; nothing was installed.")
        }
        var offset = 32
        var linkedit: Int?
        var textVmsize: UInt64 = 0
        var firstSectionOffset = Int.max
        for _ in 0..<ncmds {
            let size = Int(u32(offset + 4))
            guard size >= 8, offset + size <= cmdsEnd else {
                throw fail("下载文件结构异常，未移入。",
                           "Downloaded file is malformed; nothing was installed.")
            }
            let cmd = u32(offset)
            if cmd == 0x1d { return false }  // LC_CODE_SIGNATURE exists
            if cmd == 0x19 {  // LC_SEGMENT_64
                guard size >= 72 else {
                    throw fail("下载文件结构异常，未移入。",
                               "Downloaded file is malformed; nothing was installed.")
                }
                let name = String(
                    bytes: data[(offset + 8)..<(offset + 24)]
                        .prefix { $0 != 0 }, encoding: .utf8)
                if name == "__LINKEDIT" { linkedit = offset }
                if name == "__TEXT" { textVmsize = u64(offset + 32) }
                let nsects = Int(u32(offset + 64))
                for j in 0..<nsects {
                    let section = offset + 72 + j * 80
                    guard section + 80 <= offset + size else {
                        throw fail("下载文件结构异常，未移入。",
                                   "Downloaded file is malformed; nothing was installed.")
                    }
                    let sectionOffset = Int(u32(section + 48))
                    if sectionOffset > 0 {
                        firstSectionOffset = min(firstSectionOffset,
                                                 sectionOffset)
                    }
                }
            }
            offset += size
        }
        guard let linkedit,
              cmdsEnd + 16 <= firstSectionOffset,
              data[cmdsEnd..<(cmdsEnd + 16)].allSatisfy({ $0 == 0 })
        else {
            throw fail(
                "该插件缺少签名空间且无法自动补齐，暂不支持安装，未移入。请等待作者更新。",
                "This plugin has no reserved signature space and it could not be added automatically; installation is not supported yet and nothing was installed. Please wait for the author to update it.")
        }
        let reserve = 64 * 1024
        let dataoff = (data.count + 15) & ~15
        // LC_CODE_SIGNATURE load command in the slack.
        put32(0x1d, at: cmdsEnd)
        put32(16, at: cmdsEnd + 4)
        put32(UInt32(dataoff), at: cmdsEnd + 8)
        put32(UInt32(reserve), at: cmdsEnd + 12)
        put32(UInt32(ncmds + 1), at: 16)
        put32(UInt32(sizeofcmds + 16), at: 20)
        // Extend __LINKEDIT to cover the reserved space.
        let fileoff = u64(linkedit + 40)
        guard fileoff <= UInt64(dataoff) else {
            throw fail("下载文件结构异常，未移入。",
                       "Downloaded file is malformed; nothing was installed.")
        }
        let newFilesize = UInt64(dataoff + reserve) - fileoff
        put64(newFilesize, at: linkedit + 48)
        put64((newFilesize + 0x3fff) & ~UInt64(0x3fff),
              at: linkedit + 32)
        data.append(Data(count: dataoff + reserve - data.count))

        // A zero-filled reserved area is NOT enough: build 97
        // device-failed with errSecCSSignatureInvalid (-67045,
        // "invalid or unsupported format for signature")
        // because the signer parses the existing signature
        // blob. Normal -Wl,-adhoc_codesign assets carry a
        // valid adhoc superblob there (verified on LC-SanHeYi
        // v3.6: CSMAGIC_EMBEDDED_SIGNATURE + CodeDirectory
        // v0x20400, SHA-256 page hashes, flags CS_ADHOC).
        // Write the same placeholder so the signer can parse
        // and replace it with the certificate signature.
        let ident = Array(file.deletingPathExtension()
            .lastPathComponent.utf8) + [0]
        let pageSize = 4096
        let nCode = (dataoff + pageSize - 1) / pageSize
        let nSpecial = 2
        let identOffset = 88  // CodeDirectory v0x20400 header
        let hashOffset = identOffset + ident.count + nSpecial * 32
        let cdLength = hashOffset + nCode * 32
        let sbLength = 12 + 8 + cdLength
        guard sbLength <= reserve else {
            throw fail(
                "该插件缺少签名空间且无法自动补齐，暂不支持安装，未移入。请等待作者更新。",
                "This plugin has no reserved signature space and it could not be added automatically; installation is not supported yet and nothing was installed. Please wait for the author to update it.")
        }
        func putBE32(_ value: UInt32, at offset: Int) {
            put32(value.byteSwapped, at: offset)
        }
        // Superblob header + one index entry (type 0 = CodeDirectory).
        putBE32(0xfade0cc0, at: dataoff)
        putBE32(UInt32(sbLength), at: dataoff + 4)
        putBE32(1, at: dataoff + 8)
        putBE32(0, at: dataoff + 12)
        putBE32(20, at: dataoff + 16)
        let cd = dataoff + 20
        putBE32(0xfade0c02, at: cd)
        putBE32(UInt32(cdLength), at: cd + 4)
        putBE32(0x20400, at: cd + 8)       // version
        putBE32(0x2, at: cd + 12)          // flags: CS_ADHOC
        putBE32(UInt32(hashOffset), at: cd + 16)
        putBE32(UInt32(identOffset), at: cd + 20)
        putBE32(UInt32(nSpecial), at: cd + 24)
        putBE32(UInt32(nCode), at: cd + 28)
        putBE32(UInt32(dataoff), at: cd + 32)  // codeLimit
        data[cd + 36] = 32                 // hashSize (SHA-256)
        data[cd + 37] = 2                  // hashType: SHA-256
        data[cd + 38] = 0                  // platform
        data[cd + 39] = 12                 // pageSize log2
        putBE32(UInt32(truncatingIfNeeded: textVmsize), at: cd + 76)
        data.replaceSubrange(
            (cd + identOffset)..<(cd + identOffset + ident.count),
            with: ident)
        // Special slots stay zero (absent); code slot hashes
        // cover every page up to codeLimit.
        for i in 0..<nCode {
            let start = i * pageSize
            let end = min(start + pageSize, dataoff)
            let digest = SHA256.hash(data: data[start..<end])
            data.replaceSubrange(
                (cd + hashOffset + i * 32)..<(cd + hashOffset + (i + 1) * 32),
                with: Array(digest))
        }
        PluginImportLog.step("placeholder adhoc signature written")

        // Structural self-check of what we just injected:
        // signature segment ends exactly at EOF and __LINKEDIT
        // (filesize and vmsize) covers it. Anything else is
        // not sent to the signer.
        let sigOff = Int(u32(cmdsEnd + 8))
        let sigLen = Int(u32(cmdsEnd + 12))
        let linkFileoff = u64(linkedit + 40)
        let linkFilesize = u64(linkedit + 48)
        let linkVmsize = u64(linkedit + 32)
        guard sigLen > 0, sigOff + sigLen == data.count,
              linkFileoff <= UInt64(sigOff),
              linkFileoff + linkFilesize >= UInt64(sigOff + sigLen),
              linkVmsize >= linkFilesize,
              // Placeholder superblob present and within datasize.
              u32(sigOff).byteSwapped == 0xfade0cc0,
              Int(u32(sigOff + 4).byteSwapped) <= sigLen,
              u32(sigOff + 20).byteSwapped == 0xfade0c02
        else {
            throw fail(
                "签名空间补齐后结构自检未通过，一键导入中止，未移入。",
                "Injected signature space failed its structural self-check; one-tap import aborted and nothing was installed.")
        }
        do {
            try data.write(to: file)
            return true
        } catch {
            throw fail("写入签名空间失败，未移入。",
                       "Failed to write signature space; nothing was installed.")
        }
    }
}
