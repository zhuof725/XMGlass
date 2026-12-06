import Foundation
import Combine

// MARK: - 值类型（跨线程传递用）

struct HitInfo: Identifiable, Hashable, Sendable {
    let id: String
    let keyPath: String
    let valueText: String?
    let valueKind: String
    let level: Int
    let offset: UInt64
    let context: String?
    let editable: Bool
    let filePath: String
    let fileName: String

    var isBool: Bool { valueKind == "bool" }
    var isOn: Bool { valueText == "true" }

    var levelName: String {
        switch level {
        case 3: return "高"
        case 2: return "中"
        case 1: return "低"
        default: return "—"
        }
    }
}

struct FileInfo: Identifiable, Hashable, Sendable {
    let id: String
    let path: String
    let name: String
    let size: UInt64
    let modified: Date?
    let level: Int
    let isPreferences: Bool
    let note: String?
    let totalKeys: Int
    let hits: [HitInfo]
}

struct BackupInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let originalPath: String
    let note: String?
    let size: UInt64
    let date: Date?
}

// MARK: - AppModel

@MainActor
final class AppModel: ObservableObject {
    @Published var log: String = ""
    @Published var scanLog: String = ""
    @Published var container: String?
    @Published var bundleID: String?
    @Published var diagnostics: String = ""
    @Published var files: [FileInfo] = []
    @Published var backups: [BackupInfo] = []
    @Published var reportURL: URL?
    @Published var isBusy = false
    @Published var busyText = ""
    @Published var lastScan: Date?
    @Published var keySearchResults: [HitInfo] = []
    @Published var keySearchBusy = false

    /// 持有容器的 sandbox extension；-1 表示没拿到。
    private var token: Int64 = -1
    private var grantedPath: String?
    private let originalKeyPrefix = "xmglass.original."

    init() {
        refreshBackups()
        log = """
        XMGlass · 喜马拉雅 UI 实验开关台

        用途：在未越狱的 iPhone 上，检查喜马拉雅把哪些 UI / 实验配置写进了自己的
        数据容器，并（在确认风险后）改写单个 plist / json 键或原始字节。

        前提：iOS 27.3 beta 1 及以下、侧载安装（保留 App Group）、喜马拉雅已登录。
        先点「检测沙盒能力」，再「定位容器」，然后去「扫描」。
        """
    }

    // MARK: 诊断

    func checkSandbox() async {
        isBusy = true
        busyText = "定位容器并申请扩展…"
        let (path, bundle, diag) = await locateDetached()
        isBusy = false
        diagnostics = diag
        appendLog("── 定位结果 ──\n\(diag)")

        guard let path else {
            appendLog("⚠️ 没找到容器。确认喜马拉雅已安装并至少登录过一次。")
            return
        }
        container = path
        bundleID = bundle
        releaseToken()

        var method: NSString?
        let handle = XMGrantAccess(path, &method)
        if handle >= 0 {
            token = handle
            grantedPath = path
            let count = XMCountEntries(path)
            appendLog("✅ 沙盒扩展成功（\(method?.description ?? "?")），handle = \(handle)")
            appendLog("容器根目录条目数：\(count)")
            if let head = XMReadHeadHex(path + "/.com.apple.mobile_container_manager.metadata.plist") {
                appendLog("metadata 头 32 字节：\(head)")
            }
        } else {
            appendLog("❌ 申请扩展失败：\(method?.description ?? "未知原因")")
            appendLog("常见原因：iOS 已修补漏洞、App 没有 App Group 权限、或容器路径不存在。")
        }
    }

    func locateOnly() async {
        isBusy = true
        busyText = "定位容器…"
        let (path, bundle, diag) = await locateDetached()
        isBusy = false
        diagnostics = diag
        container = path
        bundleID = bundle
        appendLog(diag)
    }

    private func locateDetached() async -> (String?, String?, String) {
        await Task.detached(priority: .userInitiated) { () -> (String?, String?, String) in
            var diag: NSString?
            var bundle: NSString?
            let path = XMFindContainer(XMBundleIDs(), &diag, &bundle)
            return (path, bundle?.description, diag?.description ?? "(无输出)")
        }.value
    }

    // MARK: 扫描

    func scan() async {
        guard let container else {
            appendLog("还没定位容器，先点「检测沙盒能力」。")
            return
        }
        if token < 0 || grantedPath != container {
            var method: NSString?
            let handle = XMGrantAccess(container, &method)
            guard handle >= 0 else {
                appendLog("扫描前申请扩展失败：\(method?.description ?? "?")")
                return
            }
            token = handle
            grantedPath = container
        }

        isBusy = true
        busyText = "扫描容器（可能要几十秒）…"
        let bundle = bundleID
        let infos = await Task.detached(priority: .userInitiated) { () -> ([FileInfo], String) in
            let result = XMScanner.scanContainer(container,
                                                 bundleID: bundle,
                                                 maxFiles: 1500,
                                                 budget: 400_000,
                                                 timeout: 55)
            let mapped: [FileInfo] = result.files.map { file in
                let hits: [HitInfo] = file.hits.map { hit in
                    HitInfo(id: "\(hit.filePath)#\(hit.keyPath)#\(hit.offset)",
                            keyPath: hit.keyPath,
                            valueText: hit.valueText,
                            valueKind: hit.valueKind,
                            level: hit.level.rawValue,
                            offset: hit.offset,
                            context: hit.context,
                            editable: hit.editable,
                            filePath: hit.filePath,
                            fileName: hit.fileName)
                }
                return FileInfo(id: file.path,
                                path: file.path,
                                name: file.name,
                                size: file.size,
                                modified: file.modified,
                                level: file.level.rawValue,
                                isPreferences: file.isPreferences,
                                note: file.note,
                                totalKeys: Int(file.totalKeys),
                                hits: hits)
            }
            return (mapped, result.log)
        }.value

        isBusy = false
        files = infos.0
        scanLog = infos.1
        lastScan = Date()
        appendLog(infos.1)
    }

    // MARK: 按 key 查找

    func searchKey(_ key: String) async {
        guard let container, !key.isEmpty else { return }
        ensureToken()
        keySearchBusy = true
        let infos = await Task.detached(priority: .userInitiated) { () -> [HitInfo] in
            let hits = XMScanner.findKey(key, inDirectory: container)
            return hits.map { AppModel.makeHit($0) }
        }.value
        keySearchBusy = false
        keySearchResults = infos
        appendLog("按 key「\(key)」查找：\(infos.count) 条命中")
    }

    nonisolated static func makeHit(_ hit: XMHit) -> HitInfo {
        HitInfo(id: "\(hit.filePath)#\(hit.keyPath)#\(hit.offset)",
                keyPath: hit.keyPath,
                valueText: hit.valueText,
                valueKind: hit.valueKind,
                level: hit.level.rawValue,
                offset: hit.offset,
                context: hit.context,
                editable: hit.editable,
                filePath: hit.filePath,
                fileName: hit.fileName)
    }

    // MARK: 改写

    @discardableResult
    func write(hit: HitInfo, value: Any) -> Bool {
        ensureToken()
        var diag: NSString?
        let ok = XMPatch.setValue(value as AnyObject,
                                  forKeyPath: hit.keyPath,
                                  inFile: hit.filePath,
                                  diagnostic: &diag)
        appendLog(diag?.description ?? (ok ? "写入完成" : "写入失败"))
        if ok { refreshAfterWrite(hit: hit, value: value) }
        return ok
    }

    func toggle(hit: HitInfo, on: Bool) {
        let key = originalKeyPrefix + hit.filePath + "#" + hit.keyPath
        let original = UserDefaults.standard.string(forKey: key)
        if original == nil { UserDefaults.standard.set(hit.valueText, forKey: key) }

        if on {
            write(hit: hit, value: NSNumber(value: true))
        } else if let original, let restored = number(from: original) {
            write(hit: hit, value: restored)
        } else {
            write(hit: hit, value: NSNumber(value: false))
        }
    }

    func setNumeric(hit: HitInfo, text: String) {
        guard let value = number(from: text) else {
            appendLog("「\(text)」不是可写入的布尔/数字，按字符串写入。")
            write(hit: hit, value: text)
            return
        }
        write(hit: hit, value: value)
    }

    private func number(from text: String) -> NSNumber? {
        let lowered = text.lowercased()
        if lowered == "true" || lowered == "1" { return NSNumber(value: true) }
        if lowered == "false" || lowered == "0" { return NSNumber(value: false) }
        if let int = Int(text) { return NSNumber(value: int) }
        if let double = Double(text) { return NSNumber(value: double) }
        return nil
    }

    private func refreshAfterWrite(hit: HitInfo, value: Any) {
        let text: String
        if let flag = value as? Bool {
            text = flag ? "true" : "false"
        } else if let number = value as? NSNumber {
            text = number.stringValue
        } else {
            text = "\(value)"
        }
        files = files.map { file in
            guard file.path == hit.filePath else { return file }
            let hits = file.hits.map { item -> HitInfo in
                guard item.keyPath == hit.keyPath else { return item }
                return HitInfo(id: item.id, keyPath: item.keyPath, valueText: text,
                               valueKind: item.valueKind, level: item.level, offset: item.offset,
                               context: item.context, editable: item.editable,
                               filePath: item.filePath, fileName: item.fileName)
            }
            return FileInfo(id: file.id, path: file.path, name: file.name, size: file.size,
                            modified: file.modified, level: file.level,
                            isPreferences: file.isPreferences, note: file.note,
                            totalKeys: file.totalKeys, hits: hits)
        }
    }

    // MARK: 备份

    func refreshBackups() {
        let mapped: [BackupInfo] = XMPatch.listBackups().map { entry in
            BackupInfo(id: entry.name, name: entry.name,
                       originalPath: entry.originalPath, note: entry.note,
                       size: entry.size, date: entry.date)
        }
        backups = mapped
    }

    func restore(_ backup: BackupInfo) {
        let entries = XMPatch.listBackups()
        guard let entry = entries.first(where: { $0.name == backup.name }) else { return }
        var diag: NSString?
        let ok = XMPatch.restoreEntry(entry, diagnostic: &diag)
        appendLog(diag?.description ?? (ok ? "还原完成" : "还原失败"))
    }

    func deleteBackup(_ backup: BackupInfo) {
        let entries = XMPatch.listBackups()
        guard let entry = entries.first(where: { $0.name == backup.name }) else { return }
        _ = XMPatch.deleteEntry(entry)
        refreshBackups()
    }

    // MARK: 报告

    func exportReport() {
        var text = "# XMGlass 扫描报告\n\n"
        text += "时间：\(Date())\n容器：\(container ?? "—")\n目标：\(bundleID ?? "—")\n\n"
        text += scanLog + "\n"
        var shownFiles = 0
        for file in files {
            if shownFiles >= 80 { text += "\n…（文件过多，已截断）\n"; break }
            shownFiles += 1
            text += "\n## [\(file.level)] \(file.name)  (\(file.path))\n"
            var shownHits = 0
            for hit in file.hits {
                if shownHits >= 30 { text += "  …（另有 \(file.hits.count - 30) 条）\n"; break }
                shownHits += 1
                if hit.offset > 0 {
                    text += "  @0x\(String(hit.offset, radix: 16))  \(hit.keyPath)\n      \(hit.context ?? "")\n"
                } else {
                    text += "  \(hit.keyPath) = \(hit.valueText ?? "?")  (\(hit.valueKind))\n"
                }
            }
        }
        let name = "xmglass-report-\(Int(Date().timeIntervalSince1970)).txt"
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            reportURL = url
            appendLog("报告已保存：\(url.path)")
        } catch {
            appendLog("报告写入失败：\(error.localizedDescription)")
        }
    }

    // MARK: 杂项

    func hexDump(path: String, offset: UInt64, length: UInt = 512) -> String {
        guard let data = NSData(contentsOfFile: path) else { return "读取失败：\(path)" }
        return XMScanner.hexDumpData(data as Data, offset: offset, length: length)
    }

    func allKeys(in file: FileInfo) -> [HitInfo] {
        let hits = XMScanner.listKeys(inFile: file.path, collectAll: true)
        return hits.map { hit in
            HitInfo(id: "\(file.path)#\(hit.keyPath)#\(hit.offset)",
                    keyPath: hit.keyPath, valueText: hit.valueText,
                    valueKind: hit.valueKind, level: hit.level.rawValue,
                    offset: hit.offset, context: hit.context,
                    editable: hit.editable, filePath: file.path, fileName: file.name)
        }
    }

    func appendLog(_ text: String) {
        guard !text.isEmpty else { return }
        if log.isEmpty { log = text } else { log += "\n\n" + text }
    }

    func clearLog() {
        log = ""
        scanLog = ""
        diagnostics = ""
    }

    private func ensureToken() {
        guard let container else { return }
        if token >= 0, grantedPath == container { return }
        var method: NSString?
        let handle = XMGrantAccess(container, &method)
        if handle >= 0 {
            token = handle
            grantedPath = container
        } else {
            appendLog("申请扩展失败：\(method?.description ?? "?")")
        }
    }

    private func releaseToken() {
        if token >= 0 {
            XMReleaseAccess(token)
            token = -1
            grantedPath = nil
        }
    }
}
