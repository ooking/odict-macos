import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LocalDictionarySettingsModel: ObservableObject {
    @Published private(set) var dictionaries: [LocalDictionaryConfiguration]
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private let store = LocalDictionaryStore()
    private let queue = BlockingWorkQueue(label: "com.touchany.odict.dictionary-discovery")
    private var task: Task<Void, Never>?

    init() { dictionaries = store.load() }
    @discardableResult
    private func save() -> Bool {
        do { try store.save(dictionaries); return true }
        catch { message = error.localizedDescription; return false }
    }
    func reload() {
        guard save() else { return }
        message = "已重新加载词典配置；下次查询使用最新样式与摘要规则。"
    }
    func enabled(_ id: UUID, _ value: Bool) {
        guard let i = dictionaries.firstIndex(where: { $0.id == id }) else { return }
        dictionaries[i].enabled = value; save()
    }
    func overrideStyle(_ id: UUID, _ value: Bool) {
        guard let i = dictionaries.firstIndex(where: { $0.id == id }) else { return }
        dictionaries[i].usesOverrideStyle = value
        save()
    }
    func move(_ id: UUID, by delta: Int) {
        guard let i = dictionaries.firstIndex(where: { $0.id == id }), dictionaries.indices.contains(i + delta) else { return }
        dictionaries.swapAt(i, i + delta); save()
    }
    func remove(_ id: UUID) { dictionaries.removeAll { $0.id == id }; save() }
    func rename(_ id: UUID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw LocalDictionaryError.invalid("显示名称需为 1–120 个字符，且不能包含换行或控制字符")
        }
        guard let index = dictionaries.firstIndex(where: { $0.id == id }) else {
            throw LocalDictionaryError.invalid("这本词典已被移除")
        }
        guard dictionaries[index].name != name else { return }
        var updated = dictionaries
        updated[index].name = name
        try store.save(updated)
        dictionaries = updated
    }
    func add() {
        let panel = NSOpenPanel()
        panel.title = "添加本地词典"
        panel.message = "选择 MDX 文件或词典文件夹。每本词典放在独立文件夹时，可自动关联其中所有 MDD 资源包。"
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        // A directory must itself pass the type filter, otherwise Open merely
        // navigates into it even when canChooseDirectories is enabled.
        panel.allowedContentTypes = [UTType(filenameExtension: "mdx") ?? .data, .folder]
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        busy = true; message = nil
        task = Task { [weak self, queue] in
            do {
                let additions = try await queue.perform { try urls.flatMap { try LocalDictionaryDiscovery.discover($0) } }
                guard let self, !Task.isCancelled else { return }
                defer { self.busy = false; self.task = nil }
                var seen = Set(self.dictionaries.map(\.mdxPath))
                let unique = additions.filter { seen.insert($0.mdxPath).inserted }
                guard self.dictionaries.count + unique.count <= LocalDictionaryStore.maximumCount else {
                    self.message = "最多添加 \(LocalDictionaryStore.maximumCount) 本词典。"; return
                }
                var overrideFailures = false
                for item in unique {
                    do { try LocalDictionaryOverrides.create(in: item.folder) }
                    catch { overrideFailures = true }
                }
                self.dictionaries.append(contentsOf: unique)
                self.save()
                self.message = unique.isEmpty ? "所选词典已经添加。" : "已添加 \(unique.count) 本词典。首次查词时读取内置索引，不生成额外索引文件。"
                if overrideFailures { self.message! += "部分目录无法写入覆盖样式，展示时将使用默认样式。" }
            } catch {
                guard !Task.isCancelled else { return }
                self?.message = error.localizedDescription; self?.busy = false; self?.task = nil
            }
        }
    }
    func associate(_ dictionary: LocalDictionaryConfiguration) {
        let panel = NSOpenPanel()
        panel.title = "关联 \(dictionary.name) 的资源包"
        panel.message = "选择属于这本词典的全部 MDD 文件；此次选择会替换原有关联。"
        panel.directoryURL = dictionary.folder
        panel.allowedContentTypes = [UTType(filenameExtension: "mdd") ?? .data]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, let i = dictionaries.firstIndex(where: { $0.id == dictionary.id }) else { return }
        dictionaries[i].resources = panel.urls.map { $0.standardizedFileURL.path }.sorted()
        save()
    }
    func openOverrides(_ dictionary: LocalDictionaryConfiguration) {
        do {
            try LocalDictionaryOverrides.create(in: dictionary.folder)
            NSWorkspace.shared.activateFileViewerSelecting([dictionary.folder.appendingPathComponent(LocalDictionaryOverrides.cssName)])
        } catch { message = error.localizedDescription }
    }
    func close() { task?.cancel(); task = nil; busy = false }
}

struct LocalDictionarySettingsView: View {
    @ObservedObject var model: LocalDictionarySettingsModel
    @State private var systemEnabled = LookupSourceSettings().isEnabled(.system)
    @State private var renamingDictionary: LocalDictionaryConfiguration?
    var body: some View {
        SettingsPage {
            systemSettings
            mdxSettings
        } actions: {
            VStack(alignment: .leading, spacing: 8) {
                if let message = model.message {
                    Text(message).font(AppTypography.secondary).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(SettingsSaveHint.automatic)
                        .font(AppTypography.secondary).foregroundColor(.secondary)
                    Spacer()
                    Button("重新加载样式与摘要规则", action: model.reload).disabled(model.busy)
                    Button("添加 MDX 词典…", action: model.add).disabled(model.busy)
                    if model.busy { ProgressView().controlSize(.small) }
                }
            }
        }
        .font(AppTypography.body).onDisappear { model.close() }
        .onReceive(NotificationCenter.default.publisher(for: LocalDictionaryStore.changed)) { _ in
            systemEnabled = LookupSourceSettings().isEnabled(.system)
        }
        .sheet(item: $renamingDictionary) { dictionary in
            LocalDictionaryNameEditor(name: dictionary.name) { name in
                try model.rename(dictionary.id, to: name)
            }
        }
    }

    private var systemSettings: some View {
        settingsCard {
            Text("系统词典").font(AppTypography.section)
            Toggle("使用系统词典", isOn: $systemEnabled)
                .onChange(of: systemEnabled) { enabled in
                    guard LookupSourceSettings().isEnabled(.system) != enabled else { return }
                    LookupSourceSettings().setEnabled(.system, enabled)
                }
            Text("系统词典在本机查询，显示纯文本释义。使用哪些词典由 macOS「词典」App 管理：打开「词典 → 设置」（旧版为「偏好设置」），勾选需要的词典，并拖动调整顺序；新增词典请等待下载完成。英汉查询可启用《牛津英汉汉英词典》。")
                .font(AppTypography.secondary).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("打开 macOS 词典") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Dictionary.app"))
            }
        }
    }

    private var mdxSettings: some View {
        settingsCard {
            Text("MDX 词典").font(AppTypography.section)
            Text("支持 MDX 2.0 词典，可搭配 MDD 图片、音频资源包。")
                .font(AppTypography.secondary).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(SettingsSaveHint.automatic + "整体查询顺序与来源开关请前往「一般设置」。下面的 MDX 按从上到下的顺序查询，命中后停止；未命中继续使用一般设置中的下一个来源。")
                .font(AppTypography.secondary).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(model.dictionaries.enumerated()), id: \.element.id) { index, dictionary in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(get: { dictionary.enabled }, set: { model.enabled(dictionary.id, $0) })) {
                            Text(dictionary.name).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Button { model.move(dictionary.id, by: -1) } label: { Image(systemName: "arrow.up") }
                            .disabled(index == 0).help("提高优先级").accessibilityLabel("提高优先级")
                        Button { model.move(dictionary.id, by: 1) } label: { Image(systemName: "arrow.down") }
                            .disabled(index == model.dictionaries.count - 1).help("降低优先级").accessibilityLabel("降低优先级")
                        Menu {
                            Button("修改显示名称…") { renamingDictionary = dictionary }
                            Divider()
                            Button("关联资源包…") { model.associate(dictionary) }
                            Button("查看覆盖样式文件") { model.openOverrides(dictionary) }
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dictionary.mdxPath)]) }
                            Divider()
                            Button("移除词典") { model.remove(dictionary.id) }
                        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                            .accessibilityLabel("词典选项")
                    }
                    Toggle("使用覆盖样式", isOn: Binding(
                        get: { dictionary.usesOverrideStyle },
                        set: { model.overrideStyle(dictionary.id, $0) }))
                        .font(AppTypography.secondary)
                        .help("仅控制这本词典的 odict-overrides.css，不影响原始样式和脚本。")
                    Text("\(dictionary.folder.path) · \(dictionary.resources.count) 个资源包")
                        .font(AppTypography.caption).foregroundColor(.secondary).lineLimit(2).textSelection(.enabled)
                }.padding(10).background(Color.primary.opacity(0.035)).cornerRadius(8)
            }
            Text("每本词典建议使用独立文件夹。可独立开关每本词典的覆盖样式。展示样式可编辑目录中的 odict-overrides.css，也可自行添加 odict-overrides.js；重新查询后生效。移除配置不会删除词典文件。")
                .font(AppTypography.secondary).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20).background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct LocalDictionaryNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State var name: String
    @State private var errorMessage: String?
    let save: (String) throws -> Void

    private var validName: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 120
            && trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("修改显示名称").font(AppTypography.section)
            TextField("显示名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
            Text("输入 1–120 个字符，用于词典列表和翻译方式菜单。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
            if let errorMessage {
                Text(errorMessage).font(AppTypography.secondary).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try save(name); dismiss() }
                    catch { errorMessage = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!validName)
            }
        }
        .font(AppTypography.body)
        .padding(24)
        .frame(width: 400)
        .onAppear { nameFocused = true }
    }
}
