import SwiftUI
import ReaderCore

/// 发现页的「推荐 / 热门 / 榜单」。
/// 同时支持 legado 的 exploreUrl 和 Venera 的 explore 页；没有发现规则的源不在这里出现。
struct ExploreSection: View {
    var kind: SearchViewModel.Kind = .novel

    @EnvironmentObject private var env: AppEnvironment

    @State private var targets: [SearchTarget] = []
    @State private var targetsKind: SearchViewModel.Kind?
    @State private var selectedTargetId: String?

    // legado
    @State private var categories: [ExploreCategory] = []
    @State private var selectedCategory: ExploreCategory?
    @State private var books: [OnlineBook] = []

    // Venera
    @State private var explorePages: [VeneraExplorePage] = []
    @State private var selectedPage: VeneraExplorePage?
    @State private var sections: [VeneraExploreSection] = []
    @State private var expandedSection: VeneraExploreSection?

    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var canLoadMore = false
    @State private var legadoPage = 1
    @State private var veneraPageNumber = 1
    @State private var loadMoreError: String?
    @State private var errorText: String?
    @State private var task: Task<Void, Never>?

    private var visibleTargets: [SearchTarget] {
        targets.filter { $0.isComic == (kind == .comic) }
    }

    private var selectedTarget: SearchTarget? {
        visibleTargets.first { $0.id == selectedTargetId }
    }

    private var selectedVenera: VeneraSource? {
        if case .venera(let source)? = selectedTarget { return source }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(kind == .comic ? "漫画发现" : "榜单 / 分类")
                    .appFont(size: 14.5, weight: .semibold)
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                if !visibleTargets.isEmpty { sourcePicker }
            }

            if visibleTargets.isEmpty {
                Text(kind == .comic
                     ? "已启用的漫画源里没有提供发现页的源。搜索仍然可用；导入带发现页的 Venera 源后会显示推荐和热门。"
                     : "已启用的书源里没有带发现规则的源。搜索仍然可用。")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.ink3)
                    .lineSpacing(2)
            } else {
                if !categories.isEmpty { categoryChips }
                if explorePages.count > 1 { pageChips }
                content
                loadMoreFooter
            }
        }
        .onAppear(perform: loadSources)
        .onChange(of: kind) { _ in
            reset()
            loadSources()
        }
        .sheet(item: $expandedSection) { section in
            VeneraSectionGridSheet(section: section)
        }
    }

    // MARK: 选择器

    private var sourcePicker: some View {
        Menu {
            ForEach(visibleTargets) { target in
                Button {
                    select(target: target)
                } label: {
                    if target.id == selectedTargetId {
                        Label(target.name, systemImage: "checkmark")
                    } else {
                        Text(target.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedTarget?.name ?? "选择源")
                    .appFont(size: 12.5, weight: .medium)
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .appFont(size: 9.5, weight: .semibold)
                    .foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(Palette.surfaceAlt)
            .clipShape(Capsule())
            .overlay {
                Capsule().strokeBorder(Palette.line, lineWidth: 1)
            }
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { category in
                    Button {
                        select(category: category)
                    } label: {
                        Chip(title: category.name, isOn: category.id == selectedCategory?.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var pageChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(explorePages) { page in
                    Button {
                        select(page: page)
                    } label: {
                        Chip(title: page.title, isOn: page.id == selectedPage?.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: 结果

    @ViewBuilder
    private var content: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在取推荐…")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.ink3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
        } else if let errorText {
            HStack(spacing: 8) {
                Text(errorText)
                    .font(Typo.micro)
                    .foregroundStyle(Palette.ink3)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("重试") { retry() }
                    .appFont(size: 11.5, weight: .medium)
                    .foregroundStyle(Palette.accent)
            }
            .padding(11)
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.line, lineWidth: 1)
            }
        } else if selectedVenera != nil {
            if sections.isEmpty {
                Text("这个发现页没有返回内容。")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.ink3)
                    .padding(.vertical, 8)
            } else {
                veneraContent
            }
        } else if books.isEmpty {
            Text("这个分类暂时没有取到书。")
                .font(Typo.micro)
                .foregroundStyle(Palette.ink3)
                .padding(.vertical, 8)
        } else {
            bookGrid(books)
        }
    }

    private var veneraContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(section.title)
                            .appFont(size: 19, weight: .semibold)
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: 0)
                        if section.books.count > 6 {
                            Button {
                                expandedSection = section
                            } label: {
                                HStack(spacing: 2) {
                                    Text("全部 \(section.books.count)")
                                    Image(systemName: "chevron.right")
                                        .appFont(size: 9, weight: .semibold)
                                }
                                .appFont(size: 11.5)
                                .foregroundStyle(Palette.ink3)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ], spacing: 12) {
                        ForEach(Array(section.books.prefix(6))) { book in
                            NavigationLink {
                                OnlineDetailView(online: book)
                            } label: {
                                ExploreBookCard(book: book)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func bookGrid(_ list: [OnlineBook]) -> some View {
        LazyVGrid(columns: [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ], spacing: 12) {
            ForEach(list) { book in
                NavigationLink {
                    OnlineDetailView(online: book)
                } label: {
                    ExploreBookCard(book: book)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
        if isLoadingMore {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("正在加载下一页…")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.ink3)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        } else if let loadMoreError {
            Text(loadMoreError)
                .font(Typo.micro)
                .foregroundStyle(Palette.ink3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        } else if canLoadMore {
            Button {
                loadMore()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                    Text("加载更多")
                }
                .font(Typo.micro)
                .foregroundStyle(Palette.accent)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Palette.accentSoft)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .accessibilityLabel("加载更多发现内容")
        }
    }

    // MARK: 数据

    private func reset() {
        task?.cancel()
        targets = []
        targetsKind = nil
        selectedTargetId = nil
        categories = []
        selectedCategory = nil
        books = []
        explorePages = []
        selectedPage = nil
        sections = []
        isLoading = false
        isLoadingMore = false
        canLoadMore = false
        legadoPage = 1
        veneraPageNumber = 1
        loadMoreError = nil
        errorText = nil
    }

    private func loadSources() {
        ExploreCache.shared.configure(directory: env.paths.cache)
        guard targets.isEmpty || targetsKind != kind else { return }
        let all = (try? SourceImportService(repo: env.sources).enabledTargets()) ?? []
        targets = ExploreTargetFilter.filter(all, comic: kind == .comic)
        targetsKind = kind

        guard let first = targets.first(where: { target in
            // 漫画默认先展示「拷贝漫画」这类首页源；没有就退回第一个。
            kind == .comic && target.name.contains("拷贝")
        }) ?? targets.first else { return }
        select(target: first)
    }

    private func select(target: SearchTarget) {
        guard target.isComic == (kind == .comic) else { return }
        task?.cancel()
        selectedTargetId = target.id
        categories = []
        selectedCategory = nil
        books = []
        explorePages = []
        selectedPage = nil
        sections = []
        errorText = nil
        isLoadingMore = false
        canLoadMore = false
        legadoPage = 1
        veneraPageNumber = 1
        loadMoreError = nil

        switch target {
        case .legado(let source):
            isLoading = false
            categories = env.sourceClient.categories(source: source)
            if let first = categories.first {
                select(category: first)
            } else {
                errorText = "这个源没有可用的发现分类。"
            }
        case .venera(let source):
            loadVeneraPages(source: source)
        }
    }

    private func select(category: ExploreCategory) {
        selectedCategory = category
        legadoPage = 1
        loadBooks()
    }

    private func select(page: VeneraExplorePage) {
        selectedPage = page
        veneraPageNumber = 1
        guard let source = selectedVenera else { return }
        loadVenera(source: source, page: page)
    }

    private func retry() {
        if let page = selectedPage, let source = selectedVenera {
            loadVenera(source: source, page: page)
        } else if let category = selectedCategory,
                  case .legado(let source)? = selectedTarget {
            selectedCategory = category
            loadBooks(source: source, category: category)
        } else if let target = selectedTarget {
            select(target: target)
        }
    }

    private func loadVeneraPages(source: VeneraSource) {
        if let cached = ExploreCache.shared.home(sourceID: source.id) {
            explorePages = cached.pages
            selectedPage = cached.pages.first
            sections = cached.sections
            veneraPageNumber = 1
            canLoadMore = cached.pages.first?.type == "multiPageComicList" && !cached.sections.isEmpty
            isLoading = false
            errorText = nil
            return
        }

        isLoading = true
        errorText = nil
        task = Task {
            do {
                // 发现页列表和首个发现页并行取：两个 JSContext 同时跑，
                // 首屏时间从「两段相加」变成「取较长的那一段」。
                async let pagesTask = env.veneraRuntime.explorePages(source: source, timeout: 20)
                async let sectionsTask = env.veneraRuntime.explore(
                    source: source,
                    page: VeneraExplorePage(title: "推荐", type: "multiPageComicList"),
                    timeout: 30
                )
                let pages = try await pagesTask
                var loaded = try await sectionsTask
                guard !pages.isEmpty else {
                    await MainActor.run {
                        isLoading = false
                        errorText = "这个源没有可用的发现页。"
                    }
                    return
                }
                let first = pages[0]
                // 并发时还不知道首页的 type，先用 multiPageComicList 试；
                // 如果首页其实是 mixed，补一次精确调用。
                if loaded.isEmpty, first.type != "multiPageComicList" {
                    loaded = try await env.veneraRuntime.explore(source: source, page: first, timeout: 30)
                }
                if Task.isCancelled { return }
                ExploreCache.shared.storeHome(sourceID: source.id,
                                              pages: pages,
                                              sections: loaded,
                                              firstPageTitle: first.title)
                await MainActor.run {
                    explorePages = pages
                    selectedPage = first
                    sections = loaded
                    veneraPageNumber = 1
                    canLoadMore = first.type == "multiPageComicList" && !loaded.isEmpty
                    isLoading = false
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    isLoading = false
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func loadVenera(source: VeneraSource, page: VeneraExplorePage) {
        if let cached = ExploreCache.shared.sections(sourceID: source.id, pageTitle: page.title) {
            sections = cached
            veneraPageNumber = 1
            canLoadMore = page.type == "multiPageComicList" && !cached.isEmpty
            isLoading = false
            errorText = nil
            return
        }

        task?.cancel()
        isLoading = true
        isLoadingMore = false
        loadMoreError = nil
        errorText = nil
        task = Task {
            do {
                let loaded = try await env.veneraRuntime.explore(source: source, page: page, timeout: 30)
                if Task.isCancelled { return }
                ExploreCache.shared.storeSections(loaded,
                                                  sourceID: source.id,
                                                  pageTitle: page.title)
                await MainActor.run {
                    sections = loaded
                    veneraPageNumber = 1
                    canLoadMore = page.type == "multiPageComicList" && !loaded.isEmpty
                    isLoading = false
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    sections = []
                    isLoading = false
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func loadBooks() {
        guard let category = selectedCategory,
              case .legado(let source)? = selectedTarget else { return }
        loadBooks(source: source, category: category)
    }

    private func loadBooks(source: LegadoSource, category: ExploreCategory) {
        task?.cancel()
        isLoading = true
        isLoadingMore = false
        loadMoreError = nil
        errorText = nil
        legadoPage = 1

        task = Task {
            do {
                let result = try await env.sourceClient.explore(source: source, category: category, page: 1)
                if Task.isCancelled { return }
                await MainActor.run {
                    books = result
                    canLoadMore = !result.isEmpty
                    isLoading = false
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    books = []
                    canLoadMore = false
                    isLoading = false
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func loadMore() {
        guard canLoadMore, !isLoading, !isLoadingMore else { return }
        loadMoreError = nil

        if let source = selectedVenera, let page = selectedPage {
            guard page.type == "multiPageComicList" else {
                canLoadMore = false
                return
            }
            let next = veneraPageNumber + 1
            guard next <= 10 else { canLoadMore = false; return }
            isLoadingMore = true
            task = Task {
                do {
                    let loaded = try await env.veneraRuntime.explore(
                        source: source, page: page, pageNumber: next, timeout: 30
                    )
                    if Task.isCancelled { return }
                    await MainActor.run {
                        let before = sections.reduce(0) { $0 + $1.books.count }
                        sections = mergeSections(sections, with: loaded)
                        let after = sections.reduce(0) { $0 + $1.books.count }
                        veneraPageNumber = next
                        canLoadMore = after > before && next < 10
                        isLoadingMore = false
                        if after == before { loadMoreError = "没有更多了。" }
                    }
                } catch {
                    if Task.isCancelled { return }
                    await MainActor.run {
                        isLoadingMore = false
                        loadMoreError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                }
            }
            return
        }

        guard case .legado(let source)? = selectedTarget,
              let category = selectedCategory else { return }
        let next = legadoPage + 1
        guard next <= 10 else { canLoadMore = false; return }
        isLoadingMore = true
        task = Task {
            do {
                let result = try await env.sourceClient.explore(source: source, category: category, page: next)
                if Task.isCancelled { return }
                await MainActor.run {
                    let old = Set(books.map(\.bookUrl))
                    let fresh = result.filter { !old.contains($0.bookUrl) }
                    books.append(contentsOf: fresh)
                    legadoPage = next
                    canLoadMore = !fresh.isEmpty && next < 10
                    isLoadingMore = false
                    if fresh.isEmpty { loadMoreError = "没有更多了。" }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    isLoadingMore = false
                    loadMoreError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func mergeSections(_ current: [VeneraExploreSection],
                               with incoming: [VeneraExploreSection]) -> [VeneraExploreSection] {
        var result = current
        for section in incoming {
            if let index = result.firstIndex(where: { $0.title == section.title }) {
                let existingURLs = Set(result[index].books.map(\.bookUrl))
                result[index].books.append(contentsOf: section.books.filter { !existingURLs.contains($0.bookUrl) })
                if result[index].viewMore == nil { result[index].viewMore = section.viewMore }
            } else {
                result.append(section)
            }
        }
        return result
    }
}

// MARK: - 缓存

/// 发现页首屏缓存：同一个源、同一个分类短暂返回时不再重新起 JS 运行时。
/// 只缓存展示数据，不缓存健康结论。
private final class ExploreCache {
    static let shared = ExploreCache()

    struct Home {
        let pages: [VeneraExplorePage]
        let sections: [VeneraExploreSection]
        let firstPageTitle: String
        let savedAt: Date
    }

    private let homeBoxes = NSCache<NSString, HomeBox>()
    private let sectionBoxes = NSCache<NSString, SectionBox>()
    private var directory: URL?
    private let cacheSeconds: TimeInterval = 1800

    func configure(directory: URL) {
        if self.directory == directory { return }
        self.directory = directory
        homeBoxes.removeAllObjects()
        sectionBoxes.removeAllObjects()
    }

    func home(sourceID: String) -> Home? {
        if let memory = homeBoxes.object(forKey: sourceID as NSString)?.home {
            if Date().timeIntervalSince(memory.savedAt) < cacheSeconds { return memory }
            homeBoxes.removeObject(forKey: sourceID as NSString)
        }
        guard let disk = loadDiskHome(sourceID: sourceID),
              Date().timeIntervalSince(disk.savedAt) < cacheSeconds else { return nil }
        let home = Home(pages: disk.pages, sections: disk.sections,
                        firstPageTitle: disk.firstPageTitle, savedAt: disk.savedAt)
        let box = HomeBox()
        box.home = home
        homeBoxes.setObject(box, forKey: sourceID as NSString)
        storeSectionMemory(disk.sections, sourceID: sourceID, pageTitle: disk.firstPageTitle)
        return home
    }

    func storeHome(sourceID: String,
                   pages: [VeneraExplorePage],
                   sections: [VeneraExploreSection],
                   firstPageTitle: String) {
        let home = Home(pages: pages, sections: sections,
                        firstPageTitle: firstPageTitle, savedAt: Date())
        let box = HomeBox()
        box.home = home
        homeBoxes.setObject(box, forKey: sourceID as NSString)
        let disk = DiskHome(pages: pages, sections: sections,
                            firstPageTitle: firstPageTitle, savedAt: Date())
        if let data = try? JSONEncoder().encode(disk),
           let file = homeFile(sourceID: sourceID) {
            try? data.write(to: file, options: .atomic)
        }
        storeSections(sections, sourceID: sourceID, pageTitle: firstPageTitle)
    }

    func sections(sourceID: String, pageTitle: String) -> [VeneraExploreSection]? {
        let key = key(sourceID: sourceID, pageTitle: pageTitle)
        if let box = sectionBoxes.object(forKey: key), !box.sections.isEmpty {
            if Date().timeIntervalSince(box.savedAt) < cacheSeconds { return box.sections }
            sectionBoxes.removeObject(forKey: key)
        }
        guard let file = sectionFile(sourceID: sourceID, pageTitle: pageTitle),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < cacheSeconds,
              let data = try? Data(contentsOf: file),
              let sections = try? JSONDecoder().decode([VeneraExploreSection].self, from: data)
        else { return nil }
        let box = SectionBox()
        box.sections = sections
        box.savedAt = Date()
        sectionBoxes.setObject(box, forKey: key)
        return sections
    }

    func storeSections(_ sections: [VeneraExploreSection],
                       sourceID: String,
                       pageTitle: String) {
        storeSectionMemory(sections, sourceID: sourceID, pageTitle: pageTitle)
        guard let data = try? JSONEncoder().encode(sections),
              let file = sectionFile(sourceID: sourceID, pageTitle: pageTitle) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private func storeSectionMemory(_ sections: [VeneraExploreSection],
                                    sourceID: String,
                                    pageTitle: String) {
        let box = SectionBox()
        box.sections = sections
        box.savedAt = Date()
        sectionBoxes.setObject(box, forKey: key(sourceID: sourceID, pageTitle: pageTitle))
    }

    private func key(sourceID: String, pageTitle: String) -> NSString {
        "\(sourceID)|\(pageTitle)" as NSString
    }

    private struct DiskHome: Codable {
        let pages: [VeneraExplorePage]
        let sections: [VeneraExploreSection]
        let firstPageTitle: String
        let savedAt: Date
    }

    private func loadDiskHome(sourceID: String) -> DiskHome? {
        guard let file = homeFile(sourceID: sourceID),
              let data = try? Data(contentsOf: file),
              let home = try? JSONDecoder().decode(DiskHome.self, from: data) else { return nil }
        return home
    }

    private func cacheDirectory() -> URL? {
        guard let directory else { return nil }
        let dir = directory.appendingPathComponent("Explore", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func homeFile(sourceID: String) -> URL? {
        cacheDirectory()?.appendingPathComponent("\(sourceID)-home.json")
    }

    private func sectionFile(sourceID: String, pageTitle: String) -> URL? {
        let safeTitle = pageTitle.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics
        ) ?? "page"
        return cacheDirectory()?.appendingPathComponent("\(sourceID)-\(safeTitle).json")
    }
}

private final class HomeBox {
    var home: ExploreCache.Home?
}

private final class SectionBox {
    var sections: [VeneraExploreSection] = []
    var savedAt = Date()
}

// MARK: - 卡片

private struct ExploreBookCard: View {
    let book: OnlineBook

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            OnlineCoverView(url: book.coverUrl, title: book.name)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(book.name)
                .appFont(size: 12, weight: .medium)
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(book.author.isEmpty ? " " : book.author)
                .appFont(size: 10)
                .foregroundStyle(Palette.ink3)
                .lineLimit(1)
        }
    }
}

private struct VeneraSectionGridSheet: View {
    let section: VeneraExploreSection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ], spacing: 14) {
                    ForEach(section.books) { book in
                        NavigationLink {
                            OnlineDetailView(online: book)
                        } label: {
                            ExploreBookCard(book: book)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .background(Palette.bg)
            .navigationTitle(section.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
