import SwiftUI

// MARK: - 应用文件区浏览器（从零重写）
//
// 三模式：打开存档 / 选择图片 / 保存副本。只浏览应用文件区四根
// （应用文件区/导入的存档/导入的图片/导出）；外部文件经系统
// 选择器导入一次后副本在此。标题栏三键（— 收起保留位置、▢ 半屏/
// 全屏、红关闭清位置；iPhone 只文字按钮无窗口元素）、面包屑、搜索、
// 列表列头排序、类型过滤、长按删除、底部文件名+打开/保存校验与
// 覆盖确认。覆盖/删除确认是 sheet 内部的单个 alert(item:)。

private struct BrowserEntry: Identifiable, Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    let typeLabel: String
    var id: String { url.path }
}

private enum BrowserPendingAlert: Identifiable {
    case overwrite(URL)
    case deleteFile(BrowserEntry)
    var id: String {
        switch self {
        case .overwrite(let url): return "overwrite-\(url.path)"
        case .deleteFile(let entry): return "delete-\(entry.url.path)"
        }
    }
}

struct FileBrowserView: View {
    enum Mode { case openSave, openImage, saveCopy }
    private enum SortKey { case name, date, type, size }

    let mode: Mode
    @Binding var lastDir: String?
    var saveSource: URL?
    var onOpen: ((URL) -> Void)?
    var onSaved: ((URL) -> Void)?
    var protectedPaths: Set<String> = []
    var onSaveToFilesApp: (() -> Void)?
    var onShare: (() -> Void)?
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentDir: URL
    @State private var entries: [BrowserEntry] = []
    @State private var loading = true
    @State private var scanFailed = false
    @State private var loadGeneration = 0
    @State private var selectedPath: String?
    @State private var searchText = ""
    @State private var sortKey: SortKey = .name
    @State private var sortAscending = true
    @State private var typeFilter = 0 // 0 按模式过滤 1 所有文件
    @State private var fileName: String
    @State private var errorText: String?
    @State private var detent: PresentationDetent = .large
    @State private var pendingAlert: BrowserPendingAlert?
    /// 保存/删除后台进行中：界面显示忙碌并禁用按钮，不冻主线程。
    @State private var browserBusy = false
    /// visibleEntries 缓存：过滤+排序只在数据/搜索/过滤/排序变时算，
    /// 不每帧重排大目录。
    @State private var cachedVisibleEntries: [BrowserEntry] = []
    @FocusState private var nameFocused: Bool

    @AppStorage(Palette.themeIdKey) private var themeId = "orange"
    @AppStorage(Palette.customHexKey)
    private var customHex = Palette.defaultCustomHex
    private var ink: Ink {
        Ink(scheme: colorScheme, themeId: themeId, customHex: customHex)
    }

    init(mode: Mode,
         lastDir: Binding<String?>,
         saveSource: URL? = nil,
         onOpen: ((URL) -> Void)? = nil,
         onSaved: ((URL) -> Void)? = nil,
         protectedPaths: Set<String> = [],
         onSaveToFilesApp: (() -> Void)? = nil,
         onShare: (() -> Void)? = nil,
         onClose: @escaping () -> Void) {
        self.mode = mode
        _lastDir = lastDir
        self.saveSource = saveSource
        self.onOpen = onOpen
        self.onSaved = onSaved
        self.protectedPaths = protectedPaths
        self.onSaveToFilesApp = onSaveToFilesApp
        self.onShare = onShare
        self.onClose = onClose
        AppFiles.ensureDirectories()
        // 「— 收起」保留的位置优先；失效（目录被删/越界）回模式默认目录。
        let fallback: URL
        switch mode {
        case .openSave: fallback = AppFiles.importedSaves
        case .openImage: fallback = AppFiles.importedImages
        case .saveCopy: fallback = AppFiles.exports
        }
        var initial = fallback
        if let saved = lastDir.wrappedValue {
            let url = URL(fileURLWithPath: saved)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: saved,
                                              isDirectory: &isDir),
               isDir.boolValue, Self.isWithinRoots(url) {
                initial = url
            }
        }
        _currentDir = State(initialValue: initial)
        _fileName = State(initialValue: saveSource?.lastPathComponent ?? "")
    }

    private var title: String {
        switch mode {
        case .openSave: return "打开存档"
        case .openImage: return "选择图片"
        case .saveCopy: return "保存副本"
        }
    }

    private var defaultTypeLabel: String {
        switch mode {
        case .openSave, .saveCopy: return "存档文件"
        case .openImage: return "图片文件"
        }
    }

    private var typeFilterLabel: String {
        typeFilter == 1 ? "所有文件" : defaultTypeLabel
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            // 680pt 以下侧栏收成 chips：分屏 / 竖屏 sheet 里列表不被挤
            let narrow = geo.size.width < 680
            VStack(spacing: 0) {
                titleBar(narrow: narrow)
                addressRow(narrow: narrow)
                Divider().overlay(ink.separator)
                HStack(spacing: 0) {
                    if !narrow {
                        sidebar(width: min(216, max(180, geo.size.width * 0.27)))
                        Divider().overlay(ink.separator)
                    }
                    VStack(spacing: 0) {
                        if narrow { rootChips }
                        columnHeader(narrow: narrow)
                        fileList(narrow: narrow)
                    }
                }
                .frame(maxHeight: .infinity)
                Divider().overlay(ink.separator)
                footer(narrow: narrow)
            }
            .background(ink.panel)
            .overlay {
                if browserBusy {
                    ZStack {
                        Color.black.opacity(0.25)
                        ProgressView("处理中…")
                            .padding(20)
                            .background(ink.panel,
                                        in: RoundedRectangle(
                                            cornerRadius: 16,
                                            style: .continuous))
                    }
                }
            }
        }
        // 窄屏（compact）只给整屏：medium 高度内容溢出；
        // 宽屏保留半屏/整屏两档。
        .presentationDetents(horizontalSizeClass == .compact
                             ? [.large] : [.medium, .large],
                             selection: $detent)
        // 半屏也 automatic：背景不放行，免得误触。
        .presentationBackgroundInteraction(.automatic)
        .interactiveDismissDisabled(browserBusy)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
        .background(ink.sidebar.ignoresSafeArea())
        .onChange(of: horizontalSizeClass) { _, newValue in
            if newValue == .compact { detent = .large }
        }
        .animation(.easeInOut(duration: 0.2), value: loading)
        .alert(item: $pendingAlert) { alert in
            switch alert {
            case .overwrite(let dest):
                Alert(title: Text("覆盖已有文件？"),
                      message: Text("「\(dest.lastPathComponent)」已经存在，保存会覆盖它。"),
                      primaryButton: .cancel(Text("取消")),
                      secondaryButton: .destructive(Text("覆盖")) {
                          performSave(to: dest)
                      })
            case .deleteFile(let entry):
                Alert(title: Text(entry.isDirectory ? "删除这个文件夹？" : "删除这个文件？"),
                      message: Text(deleteMessage(entry)),
                      primaryButton: .cancel(Text("取消")),
                      secondaryButton: .destructive(Text("删除")) {
                          performDelete(entry)
                      })
            }
        }
        .onAppear {
            lastDir = currentDir.path
            load()
        }
        .onChange(of: searchText) { _, _ in
            refreshVisibleCache()
            clearInvisibleSelection()
        }
        .onChange(of: typeFilter) { _, _ in
            refreshVisibleCache()
            clearInvisibleSelection()
        }
        .onChange(of: sortKey) { _, _ in refreshVisibleCache() }
        .onChange(of: sortAscending) { _, _ in refreshVisibleCache() }
        .onChange(of: currentDir) { _, newDir in
            // 换目录清搜索/选中/错误；保存模式保留文件名
            lastDir = newDir.path
            selectedPath = nil
            searchText = ""
            errorText = nil
            if mode != .saveCopy { fileName = "" }
            load()
        }
    }

    private func clearInvisibleSelection() {
        if let selectedPath,
           !cachedVisibleEntries.contains(
               where: { $0.url.path == selectedPath }) {
            self.selectedPath = nil
        }
    }

    private func refreshVisibleCache() {
        cachedVisibleEntries = computeVisibleEntries()
    }

    // MARK: 标题栏（标题左对齐 + 文字按钮，无窗口三键）

    private func titleBar(narrow: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: UiSize.title, design: .serif)
                    .weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                load()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(browserBusy || loading)
            .accessibilityLabel("刷新当前文件夹")
            Button("收起") { onClose() }
                .font(.system(size: UiSize.body))
                .frame(minWidth: 48, minHeight: UiSize.button)
                .accessibilityLabel("收起（保留当前位置，下次打开回到这里）")
            // compact 只有整屏档，半屏钮藏掉不给假选项。
            if horizontalSizeClass != .compact {
                Button(detent == .large ? "半屏" : "全屏") {
                    withAnimation(reduceMotion ? nil
                                  : .spring(response: 0.38,
                                            dampingFraction: 0.88)) {
                        detent = detent == .large ? .medium : .large
                    }
                }
                .font(.system(size: UiSize.body))
                .frame(minWidth: 48, minHeight: UiSize.button)
            }
            Button("关闭") {
                lastDir = nil
                onClose()
            }
            .font(.system(size: UiSize.body).weight(.semibold))
            .frame(minWidth: 48, minHeight: UiSize.button)
            .accessibilityLabel("关闭（下次打开回到默认文件夹）")
        }
        .padding(.horizontal, UiSize.page)
        .frame(minHeight: UiSize.button)
        .barSurface(border: ink.separator, edge: .bottom)
    }

    // MARK: 地址栏面包屑 + 搜索

    private func addressRow(narrow: Bool) -> some View {
        Group {
            if narrow {
                VStack(spacing: 8) {
                    breadcrumbBar
                    searchField
                }
            } else {
                HStack(spacing: 12) {
                    breadcrumbBar
                    searchField.frame(width: 250)
                }
            }
        }
        .padding(.horizontal, UiSize.page)
        .padding(.vertical, 10)
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 4) {
            Button {
                if let parent = parentWithinRoots(of: currentDir) {
                    currentDir = parent
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(parentWithinRoots(of: currentDir) == nil
                                     ? ink.secondary : ink.text)
                    .frame(width: UiSize.button, height: UiSize.button)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(parentWithinRoots(of: currentDir) == nil)
            .accessibilityLabel("上一级文件夹")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumb.enumerated()),
                                id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: UiSize.small, weight: .semibold))
                                    .foregroundStyle(ink.secondary)
                            }
                            Button {
                                currentDir = crumb.url
                            } label: {
                                Text(crumb.name)
                                    .font(.system(size: UiSize.small).weight(
                                        index == breadcrumb.count - 1
                                            ? .semibold : .regular))
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .frame(minHeight: UiSize.button)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                }
                // 目录变深时滚到末项，当前文件夹名始终可见
                .onAppear {
                    proxy.scrollTo(breadcrumb.count - 1, anchor: .trailing)
                }
                .onChange(of: currentDir) { _, _ in
                    proxy.scrollTo(breadcrumb.count - 1, anchor: .trailing)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: UiSize.button)
        .background(ink.field,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(ink.separator, lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
            TextField("搜索当前文件夹", text: $searchText)
                .onChange(of: searchText) { _, value in
                    if value.count > 256 {
                        searchText = String(value.prefix(256))
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: UiSize.body))
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ink.secondary)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: UiSize.button)
        .background(ink.field, in: Capsule())
        .overlay(Capsule().stroke(ink.separator, lineWidth: 1))
    }

    /// 面包屑：命中的最深根目录名 + 相对子路径，逐级可点。
    private var breadcrumb: [(name: String, url: URL)] {
        guard let root = matchingRoot(of: currentDir) else {
            return [(currentDir.lastPathComponent, currentDir)]
        }
        var crumbs: [(String, URL)] = [(root.name, root.url)]
        let relative = String(currentDir.path.dropFirst(root.url.path.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !relative.isEmpty {
            var url = root.url
            for component in relative.split(separator: "/") {
                url = url.appendingPathComponent(String(component),
                                                 isDirectory: true)
                crumbs.append((String(component), url))
            }
        }
        return crumbs
    }

    // MARK: 快速访问侧栏 / 窄屏根目录 chips

    private func rootIcon(_ name: String) -> String {
        switch name {
        case "应用文件区": return "internaldrive"
        case "导入的存档": return "archivebox"
        case "导入的图片": return "photo.on.rectangle"
        case "导出": return "square.and.arrow.up"
        default: return "clock"
        }
    }

    private func sidebar(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("快速访问")
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                ForEach(AppFiles.roots, id: \.name) { root in
                    let active = matchingRoot(of: currentDir)?.name == root.name
                    Button {
                        currentDir = root.url
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: rootIcon(root.name))
                                .font(.system(size: UiSize.small))
                                .foregroundStyle(active ? ink.accent
                                                 : ink.secondary)
                                .frame(width: 18)
                            Text(root.name)
                                .font(.system(size: UiSize.small).weight(active
                                                       ? .semibold : .regular))
                                .foregroundStyle(ink.text)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: UiSize.button)
                        .background(active ? ink.selectedBg : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 12,
                                                         style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
                Text("只能浏览应用自己的文件区。外部存档/图片先经系统选择器导入一次，副本会存到这里。")
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
        .background(ink.sidebar)
    }

    private var rootChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AppFiles.roots, id: \.name) { root in
                    let active = matchingRoot(of: currentDir)?.name == root.name
                    Button {
                        Haptics.selection()
                        currentDir = root.url
                    } label: {
                        Text(root.name)
                            .font(.system(size: UiSize.small).weight(active
                                                   ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white
                                             : ink.text)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: UiSize.button)
                            .background(active ? ink.primary : ink.field,
                                        in: Capsule())
                            .overlay(Capsule().stroke(ink.separator,
                                                      lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, UiSize.page)
            .padding(.vertical, 8)
        }
        .background(ink.sidebar)
    }

    // MARK: 详细信息列表（列头排序）

    private func computeVisibleEntries() -> [BrowserEntry] {
        let filtered = entries.filter { entry in
            if entry.isDirectory {
                // 文件夹始终显示（要能进去），搜索时按名字过滤。
                return searchText.isEmpty
                    || entry.name.localizedCaseInsensitiveContains(searchText)
            }
            if typeFilter == 0 && !matchesMode(entry) { return false }
            return searchText.isEmpty
                || entry.name.localizedCaseInsensitiveContains(searchText)
        }
        return filtered.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            // 严格弱序：相等时由三路比较决定，不能用 !less
            // （相等时 !less 为 true 会破坏排序契约）；同键再按名/路径定序。
            let primary: ComparisonResult
            switch sortKey {
            case .name:
                primary = a.name.localizedStandardCompare(b.name)
            case .date:
                primary = a.modified == b.modified ? .orderedSame
                    : (a.modified < b.modified
                       ? .orderedAscending : .orderedDescending)
            case .type:
                primary = a.typeLabel.localizedStandardCompare(b.typeLabel)
            case .size:
                primary = a.size == b.size ? .orderedSame
                    : (a.size < b.size
                       ? .orderedAscending : .orderedDescending)
            }
            var result = primary
            if result == .orderedSame {
                result = a.name.localizedStandardCompare(b.name)
            }
            if result == .orderedSame {
                result = a.url.path.localizedStandardCompare(b.url.path)
            }
            return sortAscending ? result == .orderedAscending
                                 : result == .orderedDescending
        }
    }

    private func matchesMode(_ entry: BrowserEntry) -> Bool {
        let ext = entry.url.pathExtension.lowercased()
        switch mode {
        case .openSave, .saveCopy:
            return ext == "zip" || ext == "mcworld"
        case .openImage:
            return ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp",
                    "bmp", "tiff", "img"].contains(ext)
        }
    }

    private func columnHeader(narrow: Bool) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 20, height: 1)
            sortHeader("名称", key: .name)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !narrow {
                sortHeader("修改日期", key: .date)
                    .frame(width: 96, alignment: .leading)
                sortHeader("类型", key: .type)
                    .frame(width: 112, alignment: .leading)
            }
            sortHeader("大小", key: .size, alignment: .trailing)
                .frame(width: 72, alignment: .trailing)
            Color.clear.frame(width: 12, height: 1)
        }
        .padding(.horizontal, UiSize.page)
        .frame(minHeight: UiSize.button)
        .background(ink.sidebar)
        .overlay(alignment: .bottom) { Divider().overlay(ink.separator) }
    }

    private func sortHeader(_ title: String, key: SortKey,
                            alignment: Alignment = .leading) -> some View {
        Button {
            if sortKey == key {
                sortAscending.toggle()
            } else {
                sortKey = key
                sortAscending = true
            }
        } label: {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                    .font(.system(size: UiSize.small).weight(.semibold))
                    .foregroundStyle(ink.secondary)
                if sortKey == key {
                    Image(systemName: sortAscending
                          ? "chevron.up" : "chevron.down")
                        .font(.system(size: UiSize.small).weight(.bold))
                        .foregroundStyle(ink.accent)
                }
                if alignment != .trailing { Spacer(minLength: 0) }
            }
            // 命中区满列宽、高 44，不只文字那一小块
            .frame(maxWidth: .infinity, minHeight: UiSize.button, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("按\(title)排序")
    }

    @ViewBuilder
    private func fileList(narrow: Bool) -> some View {
        if loading {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在读取文件夹…").foregroundStyle(ink.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if scanFailed {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36))
                    .foregroundStyle(ink.danger)
                Text("这个文件夹读不出来").foregroundStyle(ink.secondary)
                Button("回默认文件夹") {
                    currentDir = mode == .openImage
                        ? AppFiles.importedImages
                        : (mode == .saveCopy ? AppFiles.exports
                           : AppFiles.importedSaves)
                }
                .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                            foreground: .primary,
                                            border: ink.separator))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if cachedVisibleEntries.isEmpty {
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 36))
                        .foregroundStyle(ink.accent)
                    Text(!searchText.isEmpty ? "搜索没有结果"
                         : (entries.isEmpty ? "这个文件夹是空的"
                            : "没有符合当前类型的文件，试试切到「所有文件」"))
                        .foregroundStyle(ink.secondary)
                        .multilineTextAlignment(.center)
                    if searchText.isEmpty && mode == .openSave {
                        Text("外部存档先用「文件 → 从文件 App 打开存档」导入一次，副本会出现在这里。")
                            .font(.system(size: UiSize.small))
                            .foregroundStyle(ink.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if searchText.isEmpty && mode == .openImage {
                        Text("外部图片先从相册或文件选择一次，副本会出现在这里。")
                            .font(.system(size: UiSize.small))
                            .foregroundStyle(ink.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(cachedVisibleEntries) { entry in
                        fileRow(entry, narrow: narrow)
                    }
                }
                // 行内边距 8 + 外边距 16 = 文字与列头 24 对齐。
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func fileRow(_ entry: BrowserEntry, narrow: Bool) -> some View {
        let selected = selectedPath == entry.url.path
        return Button {
            if entry.isDirectory {
                currentDir = entry.url
            } else {
                Haptics.selection()
                selectedPath = entry.url.path
                fileName = entry.name
                errorText = nil
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: entryIcon(entry))
                    .font(.system(size: UiSize.body))
                    .foregroundStyle(entry.isDirectory ? ink.accent
                                     : ink.secondary)
                    .frame(width: 20)
                Text(entry.name)
                    .font(.system(size: UiSize.small).weight(selected ? .semibold : .regular))
                    .foregroundStyle(ink.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !narrow {
                    Text(Self.dateText(entry.modified))
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                        .frame(width: 96, alignment: .leading)
                    Text(entry.typeLabel)
                        .font(.system(size: UiSize.small))
                        .foregroundStyle(ink.secondary)
                        .lineLimit(1)
                        .frame(width: 112, alignment: .leading)
                }
                Text(entry.isDirectory ? "—" : fmtBytes(entry.size))
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.secondary)
                    .frame(width: 72, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: UiSize.small, weight: .semibold))
                    .foregroundStyle(ink.secondary)
                    .opacity(entry.isDirectory ? 1 : 0)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: UiSize.button)
            .background(selected ? ink.selectedBg : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12,
                                             style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            // 双击确认只限打开模式；保存模式双击不进覆盖确认。
            guard mode != .saveCopy, !entry.isDirectory else { return }
            selectedPath = entry.url.path
            fileName = entry.name
            confirmPrimary()
        })
        .contextMenu {
            if entry.isDirectory {
                Button("打开文件夹") { currentDir = entry.url }
            } else if mode != .saveCopy {
                Button("打开") {
                    selectedPath = entry.url.path
                    fileName = entry.name
                    confirmPrimary()
                }
            }
            if canDelete(entry) {
                Button("删除", role: .destructive) {
                    pendingAlert = .deleteFile(entry)
                }
            }
        }
        .accessibilityAction(named: "文件操作") {
            if entry.isDirectory {
                currentDir = entry.url
            } else if mode != .saveCopy {
                selectedPath = entry.url.path
                fileName = entry.name
                confirmPrimary()
            }
        }
    }

    private func entryIcon(_ entry: BrowserEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        let ext = entry.url.pathExtension.lowercased()
        if ext == "zip" || ext == "mcworld" { return "archivebox" }
        if ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp",
            "tiff", "img"].contains(ext) {
            return "photo"
        }
        return "doc"
    }

    /// 只能删应用文件区（Documents）里的普通文件/文件夹：
    /// 根目录本身、当前导出源文件都不给删。
    private func canDelete(_ entry: BrowserEntry) -> Bool {
        let docs = AppFiles.documents.path
        guard entry.url.path.hasPrefix(docs + "/") else { return false }
        if AppFiles.roots.contains(where: { $0.url.path == entry.url.path }) {
            return false
        }
        if let saveSource, saveSource.path == entry.url.path { return false }
        // 当前原存档/注入目标/当前导出禁删；删文件夹时还要查
        // 受保护路径前缀：里面含受保护文件的文件夹整棵禁删。
        let prefix = entry.url.path + "/"
        if protectedPaths.contains(entry.url.path) { return false }
        if protectedPaths.contains(where: { $0.hasPrefix(prefix) }) {
            return false
        }
        if let saveSource, saveSource.path.hasPrefix(prefix) {
            return false
        }
        return true
    }

    private func deleteMessage(_ entry: BrowserEntry) -> String {
        if entry.isDirectory {
            let count = (try? FileManager.default
                .contentsOfDirectory(atPath: entry.url.path))?.count ?? 0
            return "「\(entry.name)」和里面全部 \(count) 项会一起删除，不能恢复。"
        }
        if entry.name.hasSuffix(".bak") {
            return "「\(entry.name)」是注入前的备份，删了就不能用它恢复原存档。确定删除？"
        }
        return "「\(entry.name)」会从应用文件区删除，不能恢复。"
    }

    // MARK: 底部：文件名 + 类型过滤 + 打开/保存/取消

    private func footer(narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: UiSize.small).weight(.medium))
                    .foregroundStyle(ink.danger)
            }
            // 窄屏：文件名一行、类型一行、操作按钮一行，互不挤压
            if narrow {
                fileNameRow
                HStack(spacing: 12) {
                    typeFilterMenu
                    Spacer(minLength: 0)
                }
                if mode == .saveCopy {
                    HStack(spacing: 8) {
                        saveExtraButtons
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    primaryButtons(narrow: true)
                }
            } else {
                HStack(spacing: 12) {
                    fileNameRow
                    typeFilterMenu
                }
                HStack(spacing: 12) {
                    if mode == .saveCopy {
                        saveExtraButtons
                    }
                    Spacer()
                    primaryButtons(narrow: false)
                }
            }
        }
        .padding(.horizontal, UiSize.page)
        .padding(.vertical, 12)
        .barSurface(border: ink.separator, edge: .top)
        .safeAreaPadding(.bottom, 8)
    }

    private var fileNameRow: some View {
        HStack(spacing: 12) {
            Text("文件名:")
                .font(.system(size: UiSize.small))
                .foregroundStyle(ink.secondary)
                .fixedSize()
            TextField(mode == .saveCopy ? "新存档名.zip" : "选择或输入文件名",
                      text: $fileName)
                .onChange(of: fileName) { _, value in
                    if value.count > 256 {
                        fileName = String(value.prefix(256))
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: UiSize.body))
                .autocorrectionDisabled()
                .focused($nameFocused)
                .submitLabel(mode == .saveCopy ? .done : .go)
                .onSubmit { confirmPrimary() }
                .padding(.horizontal, 12)
                .frame(minHeight: UiSize.button)
                .background(ink.field,
                            in: RoundedRectangle(cornerRadius: 12,
                                                 style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12,
                                          style: .continuous)
                    .stroke(nameFocused ? ink.accent : ink.separator,
                            lineWidth: nameFocused ? 1.5 : 1))
        }
    }

    private var typeFilterMenu: some View {
        Menu {
            Button {
                typeFilter = 0
            } label: {
                if typeFilter == 0 {
                    Label(defaultTypeLabel, systemImage: "checkmark")
                } else {
                    Text(defaultTypeLabel)
                }
            }
            Button {
                typeFilter = 1
            } label: {
                if typeFilter == 1 {
                    Label("所有文件", systemImage: "checkmark")
                } else {
                    Text("所有文件")
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(typeFilterLabel)
                    .font(.system(size: UiSize.small))
                    .foregroundStyle(ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: UiSize.small, weight: .semibold))
                    .foregroundStyle(ink.secondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: UiSize.button)
            .background(ink.field, in: Capsule())
            .overlay(Capsule().stroke(ink.separator, lineWidth: 1))
            .contentShape(Capsule())
        }
    }

    @ViewBuilder
    private var saveExtraButtons: some View {
        Button { onSaveToFilesApp?() } label: {
            Label("保存到文件 App", systemImage: "folder")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.separator))
        .disabled(browserBusy || !saveSourceExists)
        Button { onShare?() } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                    foreground: .primary,
                                    border: ink.separator))
        .disabled(browserBusy || !saveSourceExists)
    }

    private var saveSourceExists: Bool {
        saveSource.map { FileManager.default.fileExists(atPath: $0.path) }
            ?? false
    }

    @ViewBuilder
    private func primaryButtons(narrow: Bool) -> some View {
        Button("取消") { onClose() }
            .buttonStyle(ProButtonStyle(background: ink.toolbarBg,
                                        foreground: .primary,
                                        border: ink.separator,
                                        horizontalPadding: narrow ? 20 : 24))
            .disabled(browserBusy)
        Button(mode == .saveCopy ? "保存" : "打开") { confirmPrimary() }
            .buttonStyle(ProButtonStyle(background: ink.primary,
                                        foreground: .white,
                                        border: .clear,
                                        horizontalPadding: narrow ? 22 : 28))
            .disabled(!primaryEnabled)
    }

    private var primaryEnabled: Bool {
        switch mode {
        case .saveCopy:
            return !browserBusy && saveSourceExists
                && !fileName.trimmingCharacters(in: .whitespaces).isEmpty
        case .openSave, .openImage:
            return selectedPath != nil
                || !fileName.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    // MARK: 打开 / 保存校验与执行

    private func confirmPrimary() {
        errorText = nil
        switch mode {
        case .openSave, .openImage:
            confirmOpen()
        case .saveCopy:
            confirmSave()
        }
    }

    private func confirmOpen() {
        let typed = fileName.trimmingCharacters(in: .whitespaces)
        let target: URL?
        if !typed.isEmpty {
            let candidate = currentDir.appendingPathComponent(typed)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path,
                                              isDirectory: &isDir),
               !isDir.boolValue {
                target = candidate
            } else if let selectedPath,
                      URL(fileURLWithPath: selectedPath)
                          .lastPathComponent == typed {
                target = URL(fileURLWithPath: selectedPath)
            } else {
                errorText = "当前文件夹里找不到「\(typed)」，从列表里选一个文件。"
                return
            }
        } else if let selectedPath {
            target = URL(fileURLWithPath: selectedPath)
        } else {
            errorText = "先从列表里选一个文件。"
            return
        }
        guard let target else { return }
        guard Self.isWithinRoots(target.standardizedFileURL) else {
            errorText = "只能打开应用文件区里的文件。"
            return
        }
        let probe = BrowserEntry(url: target, name: target.lastPathComponent,
                                 isDirectory: false, size: 0,
                                 modified: .distantPast, typeLabel: "")
        if !matchesMode(probe) {
            errorText = mode == .openSave
                ? "请选择存档文件（.zip / .mcworld）。"
                : "请选择图片文件。"
            return
        }
        onOpen?(target)
    }

    private func confirmSave() {
        guard let saveSource else {
            errorText = "导出文件不在了，重新导入一次再保存。"
            return
        }
        let typed = fileName.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty {
            errorText = "文件名不能为空。"
            return
        }
        if typed.hasPrefix(".") {
            errorText = "文件名不能以 . 开头（隐藏文件），换个名字。"
            return
        }
        if typed.contains(where: { "/\\:*?\"<>|".contains($0) })
            || typed.unicodeScalars.contains(where: {
                $0.value < 0x20 || $0.value == 0x7F
                    || (0x80...0x9F).contains($0.value)
            }) {
            errorText = "文件名不能带 / \\ : * ? \" < > | 和控制字符。"
            return
        }
        // 后缀口径：无扩展名补当前格式扩展名；zip↔mcworld 互改
        // 会让后缀骗人（内容格式不变），阻止并说明；其它后缀改回。
        let currentExt = saveSource.pathExtension.lowercased()
        let typedExt = (typed as NSString).pathExtension.lowercased()
        let name: String
        if typedExt.isEmpty {
            name = typed.hasSuffix(".")
                ? typed + currentExt : typed + "." + currentExt
        } else if typedExt == currentExt {
            name = typed
        } else if ["zip", "mcworld"].contains(typedExt) {
            errorText = "内容是 .\(currentExt) 格式，改成 .\(typedExt) 后缀不会改变内容格式，反而会打不开。已改回 .\(currentExt)。"
            fileName = (typed as NSString).deletingPathExtension
                + "." + currentExt
            return
        } else {
            errorText = "存档只能存成 .\(currentExt)，已把后缀改回 .\(currentExt)，再点一次保存。"
            fileName = (typed as NSString).deletingPathExtension
                + "." + currentExt
            return
        }
        if name.utf8.count > 240 {
            errorText = "文件名太长了，缩短一点再保存。"
            return
        }
        if !FileManager.default.fileExists(atPath: saveSource.path) {
            errorText = "导出文件不在了，重新导入一次再保存。"
            return
        }
        let dest = currentDir.appendingPathComponent(name)
        if dest.path == saveSource.path {
            errorText = "这就是导出文件本身，换个名字或文件夹保存。"
            return
        }
        var destIsDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dest.path,
                                          isDirectory: &destIsDir),
           destIsDir.boolValue {
            errorText = "已经有同名文件夹了，换个名字。"
            return
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            pendingAlert = .overwrite(dest)
        } else {
            performSave(to: dest)
        }
    }

    private func performSave(to dest: URL) {
        guard let saveSource, !browserBusy else { return }
        browserBusy = true
        errorText = nil
        Task {
            // 复制大文件走后台，不冻主线程；忙碌遮罩+禁用按钮防重复点
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                let fm = FileManager.default
                do {
                    if fm.fileExists(atPath: dest.path) {
                        // 覆盖也走临时文件替换，失败不把原文件弄没。
                        let temp = dest.deletingLastPathComponent()
                            .appendingPathComponent(
                                ".保存中-\(UUID().uuidString).tmp")
                        try fm.copyItem(at: saveSource, to: temp)
                        do {
                            _ = try fm.replaceItemAt(dest, withItemAt: temp)
                        } catch {
                            try? fm.removeItem(at: temp)
                            throw error
                        }
                    } else {
                        try fm.copyItem(at: saveSource, to: dest)
                    }
                    return true
                } catch {
                    return false
                }
            }.value
            browserBusy = false
            if ok {
                Haptics.success()
                onClose()
                onSaved?(dest)
            } else {
                errorText = "保存失败：这个位置可能没有写入权限，换个文件夹试试。"
            }
        }
    }

    private func performDelete(_ entry: BrowserEntry) {
        guard !browserBusy, canDelete(entry) else { return }
        browserBusy = true
        Task {
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                (try? FileManager.default.removeItem(at: entry.url)) != nil
            }.value
            browserBusy = false
            if ok {
                // 删的是选中项（或含选中项的文件夹）：选中与
                // 文件名一起清，不留指向已删文件的名字。
                if let selectedPath,
                   selectedPath == entry.url.path
                       || selectedPath.hasPrefix(entry.url.path + "/") {
                    self.selectedPath = nil
                    fileName = ""
                }
                load()
            } else {
                errorText = "删除失败：「\(entry.name)」没删掉。"
            }
        }
    }

    // MARK: 目录读取与路径边界

    private func load() {
        loadGeneration += 1
        let generation = loadGeneration
        let dir = currentDir
        loading = true
        Task {
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scan(dir)
            }.value
            guard generation == loadGeneration else { return }
            scanFailed = scanned == nil
            entries = scanned ?? []
            refreshVisibleCache()
            loading = false
            if let selectedPath,
               !(scanned?.contains(where: { $0.url.path == selectedPath }) ?? false) {
                self.selectedPath = nil
            }
        }
    }

    private nonisolated static func scan(_ dir: URL) -> [BrowserEntry]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey,
                                      .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return nil }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            return BrowserEntry(
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? .distantPast,
                typeLabel: typeLabel(url: url, isDirectory: isDir))
        }
    }

    private nonisolated static func typeLabel(url: URL,
                                              isDirectory: Bool) -> String {
        if isDirectory { return "文件夹" }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip": return "ZIP 压缩文件"
        case "mcworld": return "MCWORLD 文件"
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp",
             "tiff":
            return "\(ext.uppercased()) 图片"
        case "": return "文件"
        default: return "\(ext.uppercased()) 文件"
        }
    }

    private static func dateText(_ date: Date) -> String {
        if date == .distantPast { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func isWithinRoots(_ url: URL) -> Bool {
        AppFiles.roots.contains { root in
            url.path == root.url.path
                || url.path.hasPrefix(root.url.path + "/")
        }
    }

    /// 命中的最深根目录（导入的存档在 Documents 内，要认它而不是应用文件区）。
    private func matchingRoot(of url: URL) -> (name: String, url: URL)? {
        AppFiles.roots
            .filter { url.path == $0.url.path
                || url.path.hasPrefix($0.url.path + "/") }
            .max { $0.url.path.count < $1.url.path.count }
    }

    private func parentWithinRoots(of url: URL) -> URL? {
        guard let root = matchingRoot(of: url), url.path != root.url.path
        else { return nil }
        return url.deletingLastPathComponent()
    }
}
