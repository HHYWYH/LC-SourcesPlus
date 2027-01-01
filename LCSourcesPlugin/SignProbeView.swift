// TEMPORARY signing probe (build 88, [test] only). Verifies whether a
// plugin can, at runtime inside LiveContainer:
//   1. find + call LCPatchAppBundleFixupARM64eSlice (directory argument)
//   2. call +[LCUtils signFilesWithURLs:completionHandler:]
//   3. get a signature checkCodeSignature accepts, dlopen succeeds
//      (meaningful only without JIT)
//   4. LC_UUID survives patch + sign (installed-version identity)
// Remove this file, ProbeSamples.swift, the menu entry, and the sample
// generation in scripts/validate.py once results are in.
import SwiftUI
import UIKit
import Darwin
import ObjectiveC

struct SignProbeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var report = "尚未运行。\n\n注意：请确认没有开启 JIT，否则 dlopen 成功说明不了签名有效。\n无证书（JIT 模式）情况本探针未覆盖。"
    @State private var running = false
    @State private var markerExists = false
    @State private var installedExists = false
    @State private var markerModified = ""

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var markerURL: URL { documents.appendingPathComponent("LCProbeSample-loaded.txt") }
    private var installedURL: URL {
        documents.appendingPathComponent("Tweaks/UIAddOns/LCProbeSample.dylib")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("临时探针，测完移除。样本是无害 dylib，构造器只写标记文件。")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(running ? "运行中…" : "运行探针（arm64 + fat）") {
                            Task { await runAll() }
                        }
                        .disabled(running)
                        Spacer()
                        Button("复制报告") { UIPasteboard.general.string = report }
                    }
                    Divider()
                    Text("重启加载验证：把签好的 arm64 样本放进 UIAddOns，彻底重启 LiveContainer 后回此页看标记。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("标记文件：\(markerExists ? "存在（样本已被加载）" : "不存在")\(markerModified)")
                    Text("UIAddOns 样本：\(installedExists ? "存在" : "不存在")")
                    HStack {
                        Button("删标记") { deleteMarker() }
                            .disabled(running)
                        Spacer()
                        Button("放入 UIAddOns") { Task { await placeForRestart() } }
                            .disabled(running)
                        Spacer()
                        Button("清理样本与标记", role: .destructive) { cleanup() }
                            .disabled(running)
                    }
                    Text("自救：若 LiveContainer 无法打开，用「文件」App 删除 Documents/Tweaks/UIAddOns/LCProbeSample.dylib 后重开。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Divider()
                    Text(report)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle("签名探针")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { refreshState() }
        }
    }

    private func refreshState() {
        let fm = FileManager.default
        markerExists = fm.fileExists(atPath: markerURL.path)
        installedExists = fm.fileExists(atPath: installedURL.path)
        if markerExists,
           let date = (try? fm.attributesOfItem(atPath: markerURL.path))?[.modificationDate] as? Date {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            markerModified = "（修改于 \(fmt.string(from: date))）"
        } else {
            markerModified = ""
        }
    }

    private func deleteMarker() {
        try? FileManager.default.removeItem(at: markerURL)
        report += "\n\n已删除标记文件（UIAddOns 样本未动）。彻底重启 LiveContainer 后回此页看标记是否重新出现。"
        refreshState()
    }

    private func cleanup() {
        let fm = FileManager.default
        try? fm.removeItem(at: installedURL)
        try? fm.removeItem(at: markerURL)
        if let items = try? fm.contentsOfDirectory(at: fm.temporaryDirectory,
                                                    includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix("probe-") {
                try? fm.removeItem(at: item)
            }
        }
        report += "\n\n已清理样本、标记与临时文件。重启 LiveContainer 后样本彻底消失。"
        refreshState()
    }

    // MARK: - Probe runs

    private func runAll() async {
        running = true
        defer { running = false; refreshState() }
        var lines: [String] = []
        lines.append("=== 签名探针报告 ===")
        lines.append("前提：未开 JIT（需人工确认）；无证书情况未覆盖。对照组有效前提：UIAddOns 无样本、本次启动未加载过样本（先清理并重启再运行）。")
        lines.append(probeUnsignedControl())
        lines.append(await probeSample(name: "arm64 thin", base64: ProbeSamples.arm64Base64))
        lines.append(await probeSample(name: "arm64+arm64e fat", base64: ProbeSamples.fatBase64))
        lines.append(await probeCorrupt())
        report = lines.joined(separator: "\n")
    }

    private func placeForRestart() async {
        running = true
        defer { running = false; refreshState() }
        guard let data = Data(base64Encoded: ProbeSamples.arm64Base64), !data.isEmpty else {
            report = "样本为空：CI 未生成样本（validate.py 生成步骤失败？）"
            return
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("LCProbeSample.dylib")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            report = "写临时样本失败：\(error)"
            return
        }
        patchDirectory(dir)
        let (ok, error) = await sign([file])
        guard ok else {
            report = "签名失败，未放入 UIAddOns：\(String(describing: error))"
            return
        }
        do {
            try fm.createDirectory(at: installedURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try? fm.removeItem(at: installedURL)
            try fm.moveItem(at: file, to: installedURL)
            try? fm.removeItem(at: markerURL)
            report = """
            已放入 Tweaks/UIAddOns/LCProbeSample.dylib（签名 ok），标记已清除。
            请彻底重启 LiveContainer，再回此页看标记文件是否存在。
            自救：LC 打不开时用「文件」App 删 Documents/Tweaks/UIAddOns/LCProbeSample.dylib。
            """
        } catch {
            report = "移入 UIAddOns 失败：\(error)"
        }
    }


    /// Control: dlopen the original embedded arm64 sample WITHOUT the
    /// patch/sign flow (only the CI adhoc signature). Expected to FAIL
    /// without JIT; if it loads, signing was not what made the signed
    /// sample load. Runs first, before any signed dlopen in this process.
    private func probeUnsignedControl() -> String {
        var out = ["", "--- 对照组：未签名原样本直接 dlopen ---"]
        guard let data = Data(base64Encoded: ProbeSamples.arm64Base64), !data.isEmpty else {
            out.append("样本为空：CI 未生成样本（validate.py 生成步骤失败？）")
            return out.joined(separator: "\n")
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("LCProbeSample.dylib")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            out.append("写临时样本失败：\(error)")
            return out.joined(separator: "\n")
        }
        out.append("checkCodeSignature（原样本）：\(checkSignature(file).map { "\($0)" } ?? "符号未找到")")
        try? fm.removeItem(at: markerURL)
        let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL)
        if handle != nil {
            out.append("dlopen：成功（对照组预期失败——若此处成功，签名未起作用，结论需推翻）")
            out.append("标记文件：\(fm.fileExists(atPath: markerURL.path) ? "已写（构造器运行）" : "未写")")
            dlclose(handle)
        } else {
            let message = dlerror().map { String(cString: $0) } ?? "unknown"
            out.append("dlopen：失败（预期）\(message)")
            out.append("标记文件：\(fm.fileExists(atPath: markerURL.path) ? "已写（异常）" : "未写（预期）")")
        }
        return out.joined(separator: "\n")
    }

    private func probeSample(name: String, base64: String) async -> String {
        var out = ["", "--- 样本：\(name) ---"]
        guard let data = Data(base64Encoded: base64), !data.isEmpty else {
            out.append("样本为空：CI 未生成样本（validate.py 生成步骤失败？）")
            return out.joined(separator: "\n")
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("LCProbeSample.dylib")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            out.append("写临时样本失败：\(error)")
            return out.joined(separator: "\n")
        }
        let uuidBefore = machoUUIDs(file)
        out.append("UUID 原始：\(uuidBefore)")

        let patchFound = patchDirectory(dir)
        out.append("LCPatchAppBundleFixupARM64eSlice 符号：\(patchFound ? "找到并已调用（传目录）" : "未找到")")
        let uuidPatched = machoUUIDs(file)
        out.append("UUID patch 后：\(uuidPatched)（与原始一致：\(uuidPatched == uuidBefore)）")

        let (ok, error) = await sign([file])
        out.append("signFilesWithURLs 回调：ok=\(ok) error=\(String(describing: error))")
        let uuidSigned = machoUUIDs(file)
        out.append("UUID 签名后：\(uuidSigned)（与原始一致：\(uuidSigned == uuidBefore)）")

        out.append("checkCodeSignature：\(checkSignature(file).map { "\($0)" } ?? "符号未找到")")

        try? fm.removeItem(at: markerURL)
        let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL)
        if handle != nil {
            out.append("dlopen：成功")
            out.append("标记文件：\(fm.fileExists(atPath: markerURL.path) ? "已写（构造器运行）" : "未写（可能同进程已加载过，构造器不重跑）")")
        } else {
            let message = dlerror().map { String(cString: $0) } ?? "unknown"
            out.append("dlopen：失败 \(message)")
        }
        return out.joined(separator: "\n")
    }

    /// Failure path: signing a corrupt file should call back with an
    /// error (not crash, not hang). File state afterwards is reported.
    private func probeCorrupt() async -> String {
        var out = ["", "--- 失败路径：损坏文件 ---"]
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("LCProbeSample.dylib")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0xAB, count: 4096).write(to: file)
        } catch {
            out.append("写损坏样本失败：\(error)")
            return out.joined(separator: "\n")
        }
        let sizeBefore = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int
        let (ok, error) = await sign([file])
        let sizeAfter = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int
        out.append("sign 回调：ok=\(ok) error=\(String(describing: error))")
        out.append("文件大小：\(String(describing: sizeBefore)) -> \(String(describing: sizeAfter))")
        return out.joined(separator: "\n")
    }

    // MARK: - Runtime calls into LiveContainer

    private func patchDirectory(_ dir: URL) -> Bool {
        typealias Patch = @convention(c) (NSURL) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "LCPatchAppBundleFixupARM64eSlice") else { return false }
        unsafeBitCast(symbol, to: Patch.self)(dir as NSURL)
        return true
    }

    private func checkSignature(_ file: URL) -> Bool? {
        typealias Check = @convention(c) (UnsafePointer<CChar>) -> Bool
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "checkCodeSignature") else { return nil }
        return file.path.withCString { unsafeBitCast(symbol, to: Check.self)($0) }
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

    private func sign(_ files: [URL]) async -> (Bool, NSError?) {
        let sel = NSSelectorFromString("signFilesWithURLs:completionHandler:")
        guard let cls = NSClassFromString("LCUtils"),
              let method = class_getClassMethod(cls, sel) else {
            return (false, NSError(domain: "SignProbe", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "LCUtils sign method missing"]))
        }
        typealias Done = @convention(block) (Bool, NSError?) -> Void
        typealias Sign = @convention(c)
            (AnyClass, Selector, NSArray, Done) -> Unmanaged<AnyObject>?
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            let done: Done = { ok, error in
                if once.claim() { continuation.resume(returning: (ok, error)) }
            }
            _ = unsafeBitCast(method_getImplementation(method), to: Sign.self)(
                cls, sel, files as NSArray, done)
            // Guard against a callback that never fires (e.g. no cert).
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                if once.claim() {
                    continuation.resume(returning: (false, NSError(
                        domain: "SignProbe", code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "sign callback timeout 60s"])))
                }
            }
        }
    }

    // MARK: - Mach-O UUIDs

    private func machoUUIDs(_ url: URL) -> [String] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        func u32(_ o: Int) -> UInt32 {
            guard o >= 0, o + 4 <= d.count else { return 0 }
            return d.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)
            }
        }
        var slices = [0]
        if u32(0) == 0xbebafeca {  // fat header is big-endian
            let n = min(Int(u32(4).byteSwapped), 8)
            slices = (0..<n).map { Int(u32(16 + $0 * 20).byteSwapped) }
        }
        return slices.compactMap { base in
            guard u32(base) == 0xfeedfacf else { return nil }
            var at = base + 32
            for _ in 0..<min(Int(u32(base + 16)), 1000) {
                if u32(at) == 0x1b, at + 24 <= d.count {  // LC_UUID
                    let hex = d[(at + 8)..<(at + 24)]
                        .map { String(format: "%02X", $0) }.joined()
                    let arch = u32(base + 8) & 0xffffff == 2 ? "arm64e" : "arm64"
                    return "\(arch):\(hex)"
                }
                let size = Int(u32(at + 4))
                if size < 8 { break }
                at += size
            }
            return nil
        }
    }
}
