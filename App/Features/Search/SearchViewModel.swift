import SwiftUI
import ReaderCore

/// 搜索页状态。
///
/// 结果按「书名 + 作者」合并：同一本书在不同源里的条目收进一本书里，
/// 界面上只出现一本书，点进去直接看详情，需要时再换源。
@MainActor
final class SearchViewModel: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable {
        case novel
        case comic

        var id: String { rawValue }
        var title: String { self == .novel ? "小说" : "漫画" }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case sources
        case name

        var id: String { rawValue }
        var title: String { self == .sources ? "按源数" : "按书名" }
    }

    struct Filters: Equatable {
        /// 书名或作者必须与关键词完全一致
        var exactMatch = false
        /// 至少被这么多个源收录
        var minSources = 1
        var sort: SortMode = .sources
    }

    struct MergedBook: Identifiable {
        let id: String
        var name: String
        var author: String
        var coverUrl: String
        var kindText: String
        var lastChapter: String
        var entries: [OnlineBook]
        var sourceNames: [String]
        var isComic: Bool
    }

    @Published var query = ""
    @Published private(set) var kind: Kind = .novel
    @Published private(set) var books: [MergedBook] = []
    @Published private(set) var history: [String] = []
    @Published private(set) var isSearching = false
    @Published private(set) var totalSources = 0
    @Published private(set) var finishedSources = 0
    @Published private(set) var failedCount = 0
    @Published private(set) var hasSearched = false
    @Published private(set) var loadedPages = 0
    @Published private(set) var canLoadMore = false
    @Published private(set) var loadMoreMessage: String?
    @Published private(set) var sourceNames: [String: String] = [:]
    /// 输入数字后，声明了 idMatch 且匹配这个编号的漫画源。
    /// 搜索页在输入框下方直接展开这个列表，点一个源才开始编号直达。
    @Published private(set) var idSourceOptions: [SearchTarget] = []
    @Published private(set) var idPromptQuery: String?
    @Published private(set) var idSuggestionLoading = false
    /// 纯数字/`jm+数字` 但没有任何启用的漫画源能匹配时，不再静默回退，
    /// 用一个明确提示让用户决定是否仍按普通关键词搜全部源。
    @Published private(set) var idNoMatch = false
    @Published private(set) var idNoMatchReason = ""
    @Published var errorMessage: String?
    @Published var filters = Filters()

    private var task: Task<Void, Never>?
    private var idSuggestionTask: Task<Void, Never>?
    private var comicTargetsCache: [SearchTarget]?
    private var comicTargetsCacheDate: Date = .distantPast
    private var coordinator: SearchCoordinator?
    private var searchedKey = ""
    private var searchedDirectID = false
    private var searchedDirectIDs: Set<String> = []
    private var failedSources: [SearchTarget] = []
    private var failureMessages: [String] = []
    /// 当前关键词实际搜过的源，翻页时只重复这些源，不再重新解析全部书源。
    private var searchSources: [SearchTarget] = []
    /// Venera 源返回的总页数；Legado 没有这个字段，仍按 10 页上限兜底。
    private var sourceMaxPages: [String: Int] = [:]
    /// 书名合并索引。以前每来一条结果都在 books 里线性查找，几千条时是 O(n²)。
    private var bookIndex: [String: Int] = [:]
    /// 数字编号弹窗出现时保存当时启用的全部漫画源，供“所有源都试一下”使用。
    private var idAllSources: [SearchTarget] = []
    /// 这些源声明了 idMatch 且当前编号匹配；“所有源都试一下”时它们必须直达。
    private var idDirectSourceIDs: Set<String> = []
    private static let historyKey = "search.history"

    /// 每个分类各自留一份结果。来回切「小说/漫画」不该重新搜、也不该白屏。
    private struct CachedResults {
        var query: String
        var books: [MergedBook]
        var total: Int
        var finished: Int
        var failed: [SearchTarget]
        var failedCount: Int
        var sourceNames: [String: String]
        var sources: [SearchTarget]
        var sourceMaxPages: [String: Int]
        var loadedPages: Int
        var canLoadMore: Bool
    }
    private var cache: [Kind: CachedResults] = [:]

    init() {
        history = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []
    }

    var hasResults: Bool { !books.isEmpty }

    var activeFilterCount: Int {
        var count = 0
        if filters.exactMatch { count += 1 }
        if filters.minSources > 1 { count += 1 }
        if filters.sort != .sources { count += 1 }
        return count
    }

    /// 应用筛选后的展示列表。
    var visibleBooks: [MergedBook] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list = books

        if filters.exactMatch, !key.isEmpty {
            list = list.filter {
                $0.name.lowercased() == key
                    || $0.author.lowercased() == key
                    || $0.entries.contains { matchesID($0.bookUrl, key: key) }
            }
        }
        if filters.minSources > 1 {
            list = list.filter { $0.entries.count >= filters.minSources }
        }

        switch filters.sort {
        case .sources:
            list.sort { lhs, rhs in
                if lhs.entries.count != rhs.entries.count {
                    return lhs.entries.count > rhs.entries.count
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .name:
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return list
    }

    private func matchesID(_ bookUrl: String, key: String) -> Bool {
        let url = bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !url.isEmpty, !key.isEmpty else { return false }
        let strippedURL = url.hasPrefix("jm") ? String(url.dropFirst(2)) : url
        let strippedKey = key.hasPrefix("jm") ? String(key.dropFirst(2)) : key
        return url == key || strippedURL == strippedKey
    }

    // MARK: 搜索

    func search(env: AppEnvironment, force: Bool = false) {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        // 漫画编号的下拉源列表已经展开时，点“搜索”不替用户选源，
        // 也不清空列表；必须由用户点某一个源再开始直达。
        if kind == .comic, Self.looksLikeComicID(key),
           idPromptQuery == key, !idSourceOptions.isEmpty {
            return
        }
        // 普通搜索仍遵守“同一个关键词不重复打网络”；数字编号则每次点搜索
        // 都重新弹源选择，方便用户换一个声明了 idMatch 的源再查。
        if !Self.looksLikeComicID(key) {
            guard force || key != searchedKey || books.isEmpty else { return }
        }

        task?.cancel()
        isSearching = true
        errorMessage = nil
        idSourceOptions = []
        idPromptQuery = nil
        idNoMatch = false
        idNoMatchReason = ""
        idAllSources = []
        idDirectSourceIDs = []
        failureMessages = []
        // 新关键词先清空旧结果，数字编号弹窗取消后也不会留下上一本书。
        books = []
        bookIndex = [:]
        hasSearched = false
        failedCount = 0
        finishedSources = 0
        totalSources = 0
        loadedPages = 0
        canLoadMore = false
        loadMoreMessage = nil
        failedSources = []
        sourceNames = [:]

        let wantedComic = kind == .comic

        task = Task { [weak self] in
            guard let self else { return }
            let sources: [SearchTarget]
            do {
                // 两千多个源的 JSON 解析必须离开主线程：放在主线程会让
                // 「切分类 / 点搜索」先卡一两秒，看起来就是点了没反应。
                let repo = env.sources
                sources = try await Task.detached(priority: .userInitiated) {
                    try SourceImportService(repo: repo).enabledTargets()
                }.value.filter { $0.isComic == wantedComic }
            } catch {
                self.isSearching = false
                self.errorMessage = "读取书源失败：\(error.localizedDescription)"
                return
            }

            guard !sources.isEmpty else {
                self.isSearching = false
                self.errorMessage = wantedComic
                    ? "还没有启用的漫画源。去「发现 → 书源」导入漫画源。"
                    : "还没有启用的小说源。去「发现 → 书源」导入书源。"
                return
            }

            if Task.isCancelled {
                self.isSearching = false
                return
            }

            // 输入纯数字 / jm+数字时，先问“搜哪个源”。只有源脚本里声明了
            // idMatch 且当前输入能匹配这个正则的源，才会出现在弹窗里。
            if wantedComic && Self.looksLikeComicID(key) {
                var resolved: [(target: SearchTarget, pattern: String)] = []
                for target in sources {
                    guard let source = target.veneraSource else { continue }
                    if let pattern = VeneraIDMatch.pattern(from: source) {
                        resolved.append((target, pattern))
                    } else if source.js.contains("idMatch"),
                              let pattern = await env.veneraRuntime.idMatchPattern(source: source) {
                        // 静态提取读不到的动态写法，用运行时构造后的值兜底。
                        resolved.append((target, pattern))
                    }
                }

                let idSourceCount = resolved.count
                let candidates = resolved.compactMap { entry -> SearchTarget? in
                    guard VeneraIDMatch.id(from: key, pattern: entry.pattern) != nil else {
                        return nil
                    }
                    return entry.target
                }.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }

                self.idAllSources = sources
                self.idDirectSourceIDs = Set(candidates.map(\.id))
                if !candidates.isEmpty {
                    self.isSearching = false
                    self.idPromptQuery = key
                    self.idSourceOptions = candidates
                    return
                }

                self.isSearching = false
                self.idPromptQuery = key
                self.idNoMatch = true
                self.idNoMatchReason = idSourceCount == 0
                    ? "没有从启用的漫画源里读到 idMatch。可能是这些源不支持编号，或源脚本的写法目前识别不了。"
                    : "有 \(idSourceCount) 个启用漫画源声明了 idMatch，但规则都不匹配「\(key)」。"
                return
            }

            await self.beginSearch(env: env, sources: sources, key: key)
        }
    }

    /// 输入框每次变化时调用。只有漫画分类、且输入长得像编号时才解析；
    /// 防抖 220ms，避免每敲一位都重新读一遍两千个源。
    func refreshIDSourceSuggestions(env: AppEnvironment) {
        idSuggestionTask?.cancel()
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard kind == .comic, Self.looksLikeComicID(key) else {
            if idPromptQuery != nil || !idSourceOptions.isEmpty || idSuggestionLoading {
                clearIDPrompt()
            }
            return
        }
        if idPromptQuery == key, !idSourceOptions.isEmpty { return }
        // 编号从 123 改成 456 时，旧列表必须先收起，不能让用户点到
        // 上一个编号对应的源。
        if idPromptQuery != key { idSourceOptions = [] }

        idSuggestionLoading = true
        idSuggestionTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }

            let sources = await self.comicSources(for: env)
            guard !Task.isCancelled, self.kind == .comic,
                  self.query.trimmingCharacters(in: .whitespacesAndNewlines) == key else {
                self.idSuggestionLoading = false
                return
            }

            var candidates: [SearchTarget] = []
            for target in sources {
                guard let source = target.veneraSource else { continue }
                var pattern = VeneraIDMatch.pattern(from: source)
                if pattern == nil, source.js.contains("idMatch") {
                    // 少数源把 idMatch 写在运行时才拼出的变量里。
                    pattern = await env.veneraRuntime.idMatchPattern(source: source)
                }
                guard let pattern else { continue }
                if VeneraIDMatch.id(from: key, pattern: pattern) != nil {
                    candidates.append(target)
                }
            }

            guard !Task.isCancelled, self.kind == .comic,
                  self.query.trimmingCharacters(in: .whitespacesAndNewlines) == key else {
                self.idSuggestionLoading = false
                return
            }

            candidates.sort {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            self.idAllSources = sources
            self.idDirectSourceIDs = Set(candidates.map(\.id))
            self.idPromptQuery = key
            self.idSourceOptions = candidates
            self.idSuggestionLoading = false
        }
    }

    private func comicSources(for env: AppEnvironment) async -> [SearchTarget] {
        let age = Date().timeIntervalSince(comicTargetsCacheDate)
        if let cached = comicTargetsCache, age < 30 { return cached }

        do {
            let repo = env.sources
            let all = try await Task.detached(priority: .userInitiated) {
                try SourceImportService(repo: repo).enabledTargets()
            }.value
            let comics = all.filter { $0.isComic }
            comicTargetsCache = comics
            comicTargetsCacheDate = Date()
            return comics
        } catch {
            return comicTargetsCache ?? []
        }
    }

    /// 用户从数字编号源选择列表里点了一个源：只搜这个源，且只允许编号直达。
    func searchUsingID(source: SearchTarget, env: AppEnvironment) {
        guard let key = idPromptQuery else { return }
        clearIDPrompt()
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.beginSearch(env: env, sources: [source], key: key, directID: true)
        }
    }

    /// 用户不想选单个源，或没有源能匹配编号时：让当时启用的全部漫画源
    /// 都跑一遍。声明了 idMatch 且编号匹配的源走编号直达，其余源走普通搜索。
    func searchAllUsingID(env: AppEnvironment) {
        guard let key = idPromptQuery, !idAllSources.isEmpty else { return }
        let sources = idAllSources
        let directIDs = idDirectSourceIDs
        clearIDPrompt()
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.beginSearch(env: env, sources: sources, key: key,
                                   directID: false, directIDs: directIDs)
        }
    }

    func cancelIDSourcePicker() {
        clearIDPrompt()
    }

    func cancelIDNoMatchPrompt() {
        clearIDPrompt()
    }

    private func clearIDPrompt() {
        idSuggestionTask?.cancel()
        idSourceOptions = []
        idPromptQuery = nil
        idSuggestionLoading = false
        idNoMatch = false
        idNoMatchReason = ""
        idAllSources = []
        idDirectSourceIDs = []
    }

    nonisolated static func looksLikeComicID(_ key: String) -> Bool {
        key.range(of: #"^(?:jm)?[0-9]+$"#,
                  options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 搜索总页数：Venera 用源声明的 maxPage，Legado 没有字段就按 10 页兜底。
    /// 混合搜索时只要还有 Legado 源，就不能被某个 Venera 源的 1 页上限拖死。
    private var pageCeiling: Int {
        let hasOpenEndedLegado = searchSources.contains {
            if case .legado = $0 { return true }
            return false
        }
        let known = sourceMaxPages.values.max()
        if hasOpenEndedLegado {
            return max(10, min(known ?? 10, 50))
        }
        return max(1, min(known ?? 1, 50))
    }

    /// 每个源有自己的页数上限，翻页时先过滤掉已经到底的源。
    private func sources(forPage page: Int) -> [SearchTarget] {
        searchSources.filter { source in
            guard let maxPage = sourceMaxPages[source.id] else { return true }
            return page <= maxPage
        }
    }

    private func beginSearch(env: AppEnvironment,
                             sources: [SearchTarget],
                             key: String,
                             directID: Bool = false,
                             directIDs: Set<String> = []) async {
        guard !Task.isCancelled else { return }

        searchedKey = key
        searchedDirectID = directID
        searchedDirectIDs = directIDs
        searchSources = sources
        sourceMaxPages = [:]
        remember(key)
        isSearching = true
        hasSearched = true
        errorMessage = nil
        books = []
        bookIndex = [:]
        failedCount = 0
        finishedSources = 0
        failedSources = []
        failureMessages = []
        sourceNames = [:]
        totalSources = sources.count
        loadedPages = 1
        canLoadMore = false
        loadMoreMessage = nil

        let coordinator = SearchCoordinator(client: env.sourceClient,
                                           venera: env.veneraRuntime)
        self.coordinator = coordinator

        for await result in await coordinator.search(sources: sources,
                                                     key: key,
                                                     page: 1,
                                                     directID: directID,
                                                     directIDSources: directIDs) {
            if Task.isCancelled {
                isSearching = false
                return
            }
            apply(result)
        }

        isSearching = false
        // 编号直达只有一本书，没有翻页意义；普通搜索才显示“加载更多”。
        canLoadMore = !directID && !books.isEmpty
            && !self.sources(forPage: 2).isEmpty && pageCeiling >= 2
        if books.isEmpty, failedCount > 0 {
            if totalSources == 1, let first = failureMessages.first {
                errorMessage = first
            } else {
                let details = failureMessages.prefix(3).joined(separator: "；")
                let more = failureMessages.count > 3 ? "……" : ""
                errorMessage = "\(failedCount) 个源都失败了：\(details)\(more)"
            }
        } else if failedCount == 0 && books.isEmpty && finishedSources > 0 {
            errorMessage = "已执行 \(finishedSources) 个源，但规则都解析出 0 条。请到「发现 → 书源」对这几个源点「测一下」，看具体返回。"
        }
        saveCache()
    }

    /// 加载下一页。只重复当前关键词实际搜过的源，不清空已有结果；
    /// 如果所有源都返回重复书，说明已经到底，按钮自动收起。
    func loadMore(env: AppEnvironment) {
        guard canLoadMore, !isSearching, !searchedKey.isEmpty,
              !searchSources.isEmpty, loadedPages > 0,
              !searchedDirectID else { return }

        let page = loadedPages + 1
        guard page <= pageCeiling else {
            canLoadMore = false
            return
        }
        let sources = sources(forPage: page)
        guard !sources.isEmpty else {
            canLoadMore = false
            loadMoreMessage = "所有源都已经到最后一页了。"
            return
        }

        task?.cancel()
        let key = searchedKey
        let directIDs = searchedDirectIDs
        isSearching = true
        errorMessage = nil
        loadMoreMessage = nil
        finishedSources = 0
        totalSources = sources.count

        let coordinator = coordinator ?? SearchCoordinator(client: env.sourceClient,
                                                          venera: env.veneraRuntime)
        self.coordinator = coordinator

        task = Task { [weak self] in
            guard let self else { return }
            var newBooks = 0
            var failures = 0
            for await result in await coordinator.search(sources: sources,
                                                         key: key,
                                                         page: page,
                                                         directID: false,
                                                         directIDSources: directIDs) {
                if Task.isCancelled {
                    self.isSearching = false
                    return
                }
                let before = self.books.count
                self.apply(result, recordFailure: false)
                newBooks += self.books.count - before
                if result.errorText != nil { failures += 1 }
            }
            self.isSearching = false
            if newBooks > 0 {
                self.loadedPages = page
                self.canLoadMore = page < self.pageCeiling
                    && !self.sources(forPage: page + 1).isEmpty
                self.loadMoreMessage = failures > 0
                    ? "第 \(page) 页有 \(failures) 个源请求失败，其余结果已显示。"
                    : nil
                self.saveCache()
            } else if failures > 0 {
                // 这一页没有任何新书，保留 loadedPages 不动；再点一次会重试同一页。
                self.canLoadMore = page <= self.pageCeiling
                self.loadMoreMessage = "第 \(page) 页没有新结果，\(failures) 个源请求失败；再点一次重试这一页。"
            } else {
                self.canLoadMore = false
                self.loadMoreMessage = "第 \(page) 页没有新的结果，已经到底了。"
            }
        }
    }

    func setKind(_ newKind: Kind, env: AppEnvironment) {
        guard newKind != kind else { return }

        // 只缓存已经搜完的结果。半途切走时缓存下来，
        // 切回来会看到一堆「看起来完整、其实只搜了几个源」的结果。
        if !isSearching {
            saveCache()
        }
        task?.cancel()
        task = nil
        isSearching = false
        clearIDPrompt()
        failureMessages = []
        kind = newKind
        errorMessage = nil

        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = cache[newKind], cached.query == key, !cached.books.isEmpty {
            restore(cached)
            return
        }

        books = []
        bookIndex = [:]
        failedCount = 0
        finishedSources = 0
        totalSources = 0
        loadedPages = 0
        canLoadMore = false
        loadMoreMessage = nil
        failedSources = []
        searchSources = []
        sourceMaxPages = [:]

        if !key.isEmpty {
            if newKind == .comic, Self.looksLikeComicID(key) {
                refreshIDSourceSuggestions(env: env)
            } else {
                search(env: env, force: true)
            }
        }
    }

    func retryFailed(env: AppEnvironment) {
        guard !failedSources.isEmpty, !searchedKey.isEmpty else { return }
        task?.cancel()
        let retry = failedSources
        failedSources = []
        failedCount = 0
        failureMessages = []
        errorMessage = nil
        isSearching = true
        // 重试是“只对失败的几个源再搜一次”，进度也应该只显示这几个源，
        // 否则会出现“已搜 13/10 个源”。
        totalSources = retry.count
        finishedSources = 0
        loadedPages = 1
        canLoadMore = false
        loadMoreMessage = nil

        let coordinator = coordinator ?? SearchCoordinator(client: env.sourceClient,
                                                          venera: env.veneraRuntime)
        self.coordinator = coordinator

        task = Task { [weak self] in
            guard let self else { return }
            for await result in await coordinator.search(sources: retry,
                                                         key: self.searchedKey,
                                                         page: 1,
                                                         directID: self.searchedDirectID,
                                                         directIDSources: self.searchedDirectIDs) {
                if Task.isCancelled {
                    self.isSearching = false
                    return
                }
                self.apply(result)
            }
            guard !Task.isCancelled else { return }
            self.isSearching = false
            if self.books.isEmpty, self.failedCount > 0 {
                if retry.count == 1, let first = self.failureMessages.first {
                    self.errorMessage = first
                } else {
                    let details = self.failureMessages.prefix(3).joined(separator: "；")
                    let more = self.failureMessages.count > 3 ? "……" : ""
                    self.errorMessage = "\(self.failedCount) 个源重试后仍失败：\(details)\(more)"
                }
            }
            self.canLoadMore = !self.books.isEmpty && !self.searchedDirectID
                && !self.sources(forPage: 2).isEmpty && self.pageCeiling >= 2
            self.saveCache()
        }
    }

    func selectHistory(_ text: String, env: AppEnvironment) {
        query = text
        searchedKey = ""
        search(env: env, force: true)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    func resetFilters() {
        filters = Filters()
    }

    // MARK: 合并

    private func apply(_ result: SourceSearchResult, recordFailure: Bool = true) {
        finishedSources += 1
        sourceNames[result.source.id] = result.source.name
        if let maxPage = result.maxPage, result.errorText == nil {
            sourceMaxPages[result.source.id] = max(maxPage, 1)
        }

        if let error = result.errorText, !error.isEmpty {
            if recordFailure {
                failedCount += 1
                failedSources.append(result.source)
                failureMessages.append("「\(result.source.name)」：\(error)")
            }
            return
        }

        for online in result.books {
            merge(online, sourceName: result.source.name)
        }
    }

    private func merge(_ online: OnlineBook, sourceName: String) {
        let key = Self.identity(of: online)
        if let index = bookIndex[key], books.indices.contains(index) {
            if !books[index].entries.contains(where: { $0.sourceId == online.sourceId }) {
                books[index].entries.append(online)
                books[index].sourceNames.append(sourceName)
            }
            if books[index].coverUrl.isEmpty { books[index].coverUrl = online.coverUrl }
            if !online.lastChapter.isEmpty { books[index].lastChapter = online.lastChapter }
        } else {
            bookIndex[key] = books.count
            books.append(MergedBook(
                id: key,
                name: online.name,
                author: online.author,
                coverUrl: online.coverUrl,
                kindText: online.kind,
                lastChapter: online.lastChapter,
                entries: [online],
                sourceNames: [sourceName],
                isComic: kind == .comic
            ))
        }
    }

    static func identity(of book: OnlineBook) -> String {
        let name = book.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return author.isEmpty ? name : name + "|" + author
    }

    private func remember(_ key: String) {
        var list = history.filter { $0 != key }
        list.insert(key, at: 0)
        history = Array(list.prefix(12))
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    // MARK: 缓存

    private func saveCache() {
        guard !searchedKey.isEmpty else { return }
        cache[kind] = CachedResults(
            query: searchedKey,
            books: books,
            total: totalSources,
            finished: finishedSources,
            failed: failedSources,
            failedCount: failedCount,
            sourceNames: sourceNames,
            sources: searchSources,
            sourceMaxPages: sourceMaxPages,
            loadedPages: loadedPages,
            canLoadMore: canLoadMore
        )
    }

    private func restore(_ cached: CachedResults) {
        books = cached.books
        bookIndex = Dictionary(uniqueKeysWithValues: cached.books.enumerated().map { ($0.element.id, $0.offset) })
        totalSources = cached.total
        finishedSources = cached.finished
        failedSources = cached.failed
        failedCount = cached.failedCount
        sourceNames = cached.sourceNames
        searchedKey = cached.query
        searchSources = cached.sources
        sourceMaxPages = cached.sourceMaxPages
        loadedPages = cached.loadedPages
        canLoadMore = cached.canLoadMore
    }
}
