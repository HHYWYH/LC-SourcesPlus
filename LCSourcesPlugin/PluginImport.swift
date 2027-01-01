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
struct PluginInstallRecord: Codable, Equatable {
    var version: String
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
        L10n.t("若 LiveContainer 无法打开，用「文件」App 删除 Documents/Tweaks/UIAddOns/ 下对应插件文件（及 Tweaks/global/ 下同名镜像），再重开。旧版备份在 Documents/PluginBackups/（.bak 后缀），改回原名放回 UIAddOns 即可手动恢复。",
               "If LiveContainer won't open, delete the plugin file under Documents/Tweaks/UIAddOns/ (and any same-name mirror under Tweaks/global/) in the Files app, then reopen. The previous version is backed up in Documents/PluginBackups/ (.bak); rename it back into UIAddOns to restore manually.")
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
        toBackUp.append(contentsOf: store.duplicateFiles(of: plugin))
        var seen = Set<String>()
        for old in toBackUp where seen.insert(old.path).inserted {
            guard FileManager.default.fileExists(atPath: old.path) else {
                continue
            }
            let backup = backups.appendingPathComponent(
                old.lastPathComponent + ".bak")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.moveItem(at: old, to: backup)
        }
        // Atomic move-in under the fixed installName.
        let tempDestination = addOns.appendingPathComponent(
            ".\(plugin.installName).tmp-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: staged, to: tempDestination)
        do {
            try FileManager.default.moveItem(at: tempDestination,
                                             to: destination)
        } catch {
            try? FileManager.default.removeItem(at: tempDestination)
            throw error
        }
        store.saveInstallRecord(
            PluginInstallRecord(
                version: plugin.approvedVersion,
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
        typealias Completion = @convention(block) (Bool, NSError?) -> Void
        // The ObjC method returns NSProgress* at +0 (autoreleased).
        // Declaring the return as AnyObject? makes Swift release it
        // as if +1, over-releasing the progress object the signer
        // still uses asynchronously -> crash inside signing
        // (builds 92/94). Unmanaged matches the probe (build 88)
        // exactly: no ownership taken, no extra release.
        typealias Fn = @convention(c) (AnyClass, Selector, NSArray,
                                       Completion) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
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
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                resume(.failure(PluginImportError(L10n.t(
                    "签名超时，未移入。", "Signing timed out; nothing was installed."))))
            }
            // takeUnretainedValue + Swift retain balances the +0
            // return; the signer block also holds the progress.
            // Keep our retain until completion, then drop it.
            var progress: AnyObject?
            progress = fn(cls, selector, [file] as NSArray) { ok, error in
                _ = progress
                progress = nil
                if ok {
                    resume(.success(()))
                } else {
                    resume(.failure(PluginImportError(L10n.t(
                        "签名失败，未移入。\(error?.localizedDescription ?? "")",
                        "Signing failed; nothing was installed. \(error?.localizedDescription ?? "")"))))
                }
            }?.takeUnretainedValue()
        }
    }
}
