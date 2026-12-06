import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView {
            DiagnosticView(model: model)
                .tabItem { Label("诊断", systemImage: "stethoscope") }
            ScanView(model: model)
                .tabItem { Label("扫描", systemImage: "magnifyingglass") }
            SwitchView(model: model)
                .tabItem { Label("开关", systemImage: "switch.2") }
            BackupView(model: model)
                .tabItem { Label("备份", systemImage: "externaldrive") }
        }
    }
}

// MARK: - 共用组件

private struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct LevelBadge: View {
    let level: Int

    private var color: Color {
        switch level {
        case 3: return .pink
        case 2: return .orange
        case 1: return .gray
        default: return .secondary
        }
    }

    private var name: String {
        switch level {
        case 3: return "高"
        case 2: return "中"
        case 1: return "低"
        default: return "—"
        }
    }

    var body: some View {
        Text(name)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
}

private struct LogPanel: View {
    let text: String
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("日志", systemImage: "text.alignleft")
                    .font(.headline)
                Spacer()
                if !text.isEmpty {
                    ShareLink(item: text) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button("清空", action: onClear)
                        .font(.footnote)
                }
            }
            ScrollView {
                Text(text.isEmpty ? "还没有输出。" : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 140, maxHeight: 320)
            .padding(8)
            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct BusyBar: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text).font(.footnote)
        }
    }
}

// MARK: - 诊断

struct DiagnosticView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    SectionCard(title: "当前目标", systemImage: "target") {
                        if let bundle = model.bundleID {
                            Text(bundle).font(.system(.footnote, design: .monospaced))
                        } else {
                            Text("还没定位。点下面的按钮。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let container = model.container {
                            Text(container)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        if model.isBusy { BusyBar(text: model.busyText) }
                    }

                    SectionCard(title: "操作", systemImage: "wrench.and.screwdriver") {
                        Button {
                            Task { await model.checkSandbox() }
                        } label: {
                            Label("检测沙盒能力（定位 + 申请扩展）", systemImage: "checkmark.shield")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isBusy)

                        Button {
                            Task { await model.locateOnly() }
                        } label: {
                            Label("只定位容器（不申请扩展）", systemImage: "location.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isBusy)
                    }

                    SectionCard(title: "前提", systemImage: "exclamationmark.triangle") {
                        Text("""
                        · iOS 27.3 beta 1 及以下（beta 2 已修补 worse_query 依赖的漏洞）
                        · 侧载安装并保留 App Group 能力（AltStore / SideStore 会自动处理）
                        · 喜马拉雅已安装并至少登录过一次
                        · 运行中的喜马拉雅会覆盖磁盘上的配置，改之前先上滑完全退出
                        """)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }

                    LogPanel(text: model.log, onClear: model.clearLog)
                }
                .padding()
            }
            .navigationTitle("XMGlass")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - 扫描

struct ScanView: View {
    @ObservedObject var model: AppModel
    @State private var filter = 0
    @State private var keyword = ""
    @State private var showKeySearch = false

    private func shortPath(_ path: String) -> String {
        guard let root = model.container, !root.isEmpty else { return path }
        return path.replacingOccurrences(of: root, with: "…")
    }

    private var filteredFiles: [FileInfo] {
        model.files.filter { file in
            if filter == 1 && file.level < 2 { return false }
            if filter == 2 && file.level < 3 { return false }
            if keyword.isEmpty { return true }
            let lower = keyword.lowercased()
            if file.name.lowercased().contains(lower) { return true }
            return file.hits.contains { $0.keyPath.lowercased().contains(lower) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(model.busyText).font(.footnote)
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }

                HStack {
                    Picker("筛选", selection: $filter) {
                        Text("全部").tag(0)
                        Text("中以上").tag(1)
                        Text("只看高").tag(2)
                    }
                    .pickerStyle(.segmented)

                    Button {
                        showKeySearch = true
                    } label: {
                        Image(systemName: "text.magnifyingglass")
                    }
                    .disabled(model.container == nil)

                    Button {
                        Task { await model.scan() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.isBusy || model.container == nil)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                TextField("搜索 key 或文件名", text: $keyword)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)
                    .padding(.bottom, 8)

                if filteredFiles.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(model.files.isEmpty ? "还没扫描。" : "没有匹配项。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if model.files.isEmpty {
                            Text("先「检测沙盒能力」，再点右上角刷新开始扫描。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(filteredFiles) { file in
                            NavigationLink {
                                FileDetailView(model: model, file: file)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        LevelBadge(level: file.level)
                                        Text(file.name).font(.subheadline.bold())
                                        if file.isPreferences {
                                            Image(systemName: "gearshape")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(file.hits.count) 项")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(shortPath(file.path))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Section {
                            if let url = model.reportURL {
                                ShareLink(item: url) {
                                    Label("导出扫描报告", systemImage: "square.and.arrow.up")
                                }
                            } else {
                                Button {
                                    model.exportReport()
                                } label: {
                                    Label("生成扫描报告", systemImage: "doc.text")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("扫描结果")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showKeySearch) {
                KeySearchSheet(model: model)
            }
        }
    }
}

struct KeySearchSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack {
                    TextField("已知 key，例如 clicfg_…", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("查找") {
                        Task { await model.searchKey(query) }
                    }
                    .disabled(query.isEmpty || model.keySearchBusy)
                }
                .padding(.horizontal)

                if model.keySearchBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("遍历容器…").font(.footnote)
                        Spacer()
                    }
                    .padding(.horizontal)
                }

                List {
                    ForEach(model.keySearchResults) { hit in
                        NavigationLink {
                            HitDetailView(model: model, hit: hit)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    LevelBadge(level: hit.level)
                                    Text(hit.keyPath)
                                        .font(.system(.caption, design: .monospaced))
                                        .lineLimit(2)
                                }
                                Text("\(hit.fileName)  @0x\(String(hit.offset, radix: 16))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.keySearchResults.isEmpty && !model.keySearchBusy {
                        Text("输入一个 key，回车或点「查找」。只读，不会改任何东西。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("按 key 查找")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("关闭") { dismiss() }
            }
        }
    }
}

struct FileDetailView: View {
    @ObservedObject var model: AppModel
    let file: FileInfo
    @State private var showAll = false
    @State private var allKeys: [HitInfo] = []

    private var hits: [HitInfo] { showAll ? allKeys : file.hits }

    var body: some View {
        List {
            Section {
                Text(file.path)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Text("大小 \(file.size / 1024) KB")
                    Spacer()
                    Text("叶子键 \(file.totalKeys)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let note = file.note {
                    Text(note).font(.caption2).foregroundStyle(.orange)
                }
            }

            Section {
                Toggle("显示文件里的全部键", isOn: $showAll)
                    .onChange(of: showAll) { _, on in
                        if on { allKeys = model.allKeys(in: file) }
                    }
                if showAll && allKeys.isEmpty {
                    Text("这个文件不是 plist / json，无法列出键。看下面二进制命中。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("命中 \(hits.count) 项") {
                ForEach(hits) { hit in
                    NavigationLink {
                        HitDetailView(model: model, hit: hit)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                LevelBadge(level: hit.level)
                                Text(hit.keyPath)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(2)
                            }
                            if hit.offset > 0 {
                                Text("@0x\(String(hit.offset, radix: 16))")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("= \(hit.valueText ?? "?")  (\(hit.valueKind))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HitDetailView: View {
    @ObservedObject var model: AppModel
    let hit: HitInfo
    @State private var text = ""
    @State private var hex = ""
    @State private var rawOffset = ""
    @State private var dump = ""

    var body: some View {
        Form {
            Section("键") {
                Text(hit.keyPath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                LabeledContent("类型", value: hit.valueKind)
                if let value = hit.valueText {
                    LabeledContent("当前值", value: value)
                }
                LabeledContent("文件", value: hit.fileName)
            }

            if hit.offset > 0 {
                Section("原始字节") {
                    Text("@0x\(String(hit.offset, radix: 16))")
                        .font(.system(.caption2, design: .monospaced))
                    if !hit.context.isEmptyOrNil {
                        Text(hit.context ?? "")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Button("查看 hexdump") {
                        dump = model.hexDump(path: hit.filePath, offset: hit.offset, length: 256)
                    }
                    if !dump.isEmpty {
                        Text(dump)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }

            if hit.editable {
                Section("写入新值") {
                    TextField(hit.valueText ?? "", text: $text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("写入（自动备份）") {
                        model.setNumeric(hit: hit, text: text)
                    }
                    .disabled(text.isEmpty)
                }
            }

            Section("高级：按偏移写原始字节") {
                TextField("偏移（十六进制，如 1a2b）", text: $rawOffset)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("字节（如 31 或 01 00）", text: $hex)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("写入原始字节") {
                    writeRaw()
                }
                .foregroundStyle(.red)
            }
        }
        .navigationTitle("键详情")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if text.isEmpty { text = hit.valueText ?? "" }
        }
    }

    private func writeRaw() {
        let cleaned = hex.replacingOccurrences(of: " ", with: "")
        guard let offset = UInt64(rawOffset, radix: 16),
              let data = hexData(from: cleaned) else {
            model.appendLog("偏移或字节格式不对")
            return
        }
        var diag: NSString?
        let ok = XMPatch.patchBytes(data, atOffset: offset, inFile: hit.filePath, diagnostic: &diag)
        model.appendLog(diag?.description ?? (ok ? "写入完成" : "写入失败"))
    }

    private func hexData(from string: String) -> Data? {
        guard string.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = string.startIndex
        while index < string.endIndex {
            let next = string.index(index, offsetBy: 2)
            guard let byte = UInt8(string[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes.isEmpty ? nil : Data(bytes)
    }
}

private extension Optional where Wrapped == String {
    var isEmptyOrNil: Bool {
        guard let value = self else { return true }
        return value.isEmpty
    }
}

// MARK: - 开关

struct SwitchView: View {
    @ObservedObject var model: AppModel
    @State private var keyword = ""

    private struct KeyGroup: Identifiable {
        let id: String
        let name: String
        let hits: [HitInfo]
    }

    private var groups: [KeyGroup] {
        let candidates = model.files.flatMap { $0.hits }.filter { hit in
            hit.editable && hit.level >= 2
        }
        let filtered = candidates.filter {
            keyword.isEmpty || $0.keyPath.lowercased().contains(keyword.lowercased())
        }
        let grouped = Dictionary(grouping: filtered, by: { $0.filePath })
        return grouped.keys.sorted().compactMap { path in
            guard let hits = grouped[path] else { return nil }
            return KeyGroup(id: path, name: hits[0].fileName, hits: hits)
        }
    }

    private func shortPath(_ path: String) -> String {
        guard let root = model.container, !root.isEmpty else { return path }
        return path.replacingOccurrences(of: root, with: "…")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("""
                    只有扫描到的 plist / json 布尔或数值键会出现在这里。每次写入都会先备份、写后回读校验。
                    改完必须完全退出喜马拉雅再冷启动；运行中的 App 会把内存里的配置写回磁盘。
                    Library/Preferences 下的文件还受 cfprefsd 托管，改完最好重启设备再看效果。
                    """)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.hits) { hit in
                            if hit.isBool {
                                Toggle(isOn: Binding(
                                    get: { hit.isOn },
                                    set: { model.toggle(hit: hit, on: $0) }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.keyPath)
                                            .font(.system(.caption, design: .monospaced))
                                        Text(shortPath(hit.filePath))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            } else {
                                NavigationLink {
                                    HitDetailView(model: model, hit: hit)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.keyPath)
                                            .font(.system(.caption, design: .monospaced))
                                        Text("= \(hit.valueText ?? "?")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if groups.isEmpty {
                    Section {
                        Text("没有候选开关。先在「扫描」里跑一遍，或者用「按 key 查找」确认具体键名。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $keyword, prompt: "搜索 key")
            .navigationTitle("开关")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - 备份

struct BackupView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("备份保存在本 App 的 Documents/Backups，可在「文件」App 里导出。每次改写入前自动生成，最多保留 20 份。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                ForEach(model.backups) { backup in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(backup.originalPath)
                            .font(.system(.caption2, design: .monospaced))
                            .lineLimit(2)
                        HStack {
                            Text(backup.note ?? "")
                            Spacer()
                            Text("\(backup.size / 1024) KB")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        HStack {
                            Button("还原") { model.restore(backup) }
                                .buttonStyle(.bordered)
                            Button("删除", role: .destructive) {
                                model.deleteBackup(backup)
                            }
                            .buttonStyle(.bordered)
                            Spacer()
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 2)
                }

                if model.backups.isEmpty {
                    Text("还没有备份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button {
                    model.refreshBackups()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .onAppear { model.refreshBackups() }
        }
    }
}
