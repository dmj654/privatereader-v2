import SwiftUI
import ReaderCore

/// 依赖容器。所有页面从这里拿仓储，不自己造。
@MainActor
final class AppEnvironment: ObservableObject {
    let paths: SandboxPaths
    let database: AppDatabase

    let books: BookRepository
    let groups: GroupRepository
    let progress: ProgressRepository
    let bookmarks: BookmarkRepository
    let sources: SourceRepository
    let sessions: SessionRepository
    let cache: CacheRepository
    /// Venera JavaScript 漫画源运行时。搜索/详情/图片都走独立上下文。
    let veneraRuntime: VeneraRuntime
    let sourceClient: SourceClient
    let onlineReading: OnlineReadingService
    let library: LibraryService
    let chapterProvider: ChapterProvider
    let importLog: ImportLog

    @Published var startupMessage: String?

    init() {
        let paths = SandboxPaths.live
        var database: AppDatabase
        var message: String?

        do {
            try paths.prepare()
        } catch {
            message = "沙盒目录准备失败：\(error.localizedDescription)"
        }

        // 备份恢复必须在数据库打开之前完成，否则旧连接会继续写被替换的库。
        do {
            if let restored = try BackupImporter(paths: paths).applyPendingRestore() {
                message = "已恢复 \(restored.createdAtText) 的备份（\(restored.bookCount) 本）"
            }
        } catch {
            message = "上次备份恢复失败，已尽量保留原数据：\(error.localizedDescription)"
        }

        do {
            database = try AppDatabase.open(at: paths.database)
        } catch {
            let firstError = error
            // 不要直接把坏库换成内存库：先把原库（含 WAL/SHM）移到 Backups/DBError-*，
            // 再尝试在同一路径建新库。这样即使这次打不开，数据也还在，能人工捞。
            let quarantined = Self.quarantineDatabase(paths)
            do {
                database = try AppDatabase.open(at: paths.database)
                let recovery = "本地数据库打不开，原库已移到 Backups/\(quarantined ?? "DBError-*")，本次已新建空库：\(firstError.localizedDescription)"
                message = [message, recovery].compactMap { $0 }.joined(separator: "\n")
            } catch {
                database = (try? AppDatabase.inMemory()) ?? AppDatabase.fallback()
                let openError = "本地数据库打开失败，本次运行使用临时库：\(error.localizedDescription)"
                let whereText = quarantined.map { "原库已移到 Backups/\($0)。" } ?? "原库未能移动，仍在原路径。"
                message = [message, openError, whereText].compactMap { $0 }.joined(separator: "\n")
            }
        }

        self.paths = paths
        self.database = database
        self.books = BookRepository(db: database.writer)
        self.groups = GroupRepository(db: database.writer)
        self.progress = ProgressRepository(db: database.writer)
        self.bookmarks = BookmarkRepository(db: database.writer)
        self.sources = SourceRepository(db: database.writer)
        self.sessions = SessionRepository(db: database.writer)
        self.cache = CacheRepository(db: database.writer)
        let sourceClient = SourceClient()
        self.sourceClient = sourceClient
        let runtime = VeneraRuntime()
        self.veneraRuntime = runtime
        self.library = LibraryService(books: BookRepository(db: database.writer), paths: paths)
        let onlineReading = OnlineReadingService(
            library: OnlineLibrary(paths: paths),
            sources: SourceRepository(db: database.writer),
            client: sourceClient,
            venera: runtime
        )
        self.onlineReading = onlineReading
        self.chapterProvider = ChapterProvider(paths: paths, online: onlineReading)
        self.importLog = ImportLog(directory: paths.root)
        self.startupMessage = message

        #if DEBUG
        // 只给 UI 自动化用的固定漫画源；Release 包里不会执行。
        if ProcessInfo.processInfo.arguments.contains("-UITestSeedComicSource") {
            let noIDMatch = ProcessInfo.processInfo.arguments.contains("-UITestNoIDMatch")
            let idRule = noIDMatch ? "" : "idMatch = \"^(\\\\d+|jm\\\\d+)$\""
            let script = """
            class UITestComic extends ComicSource {
                name = "测试编号源"
                key = "uitest"
                version = "1.0"
                \(idRule)
                search = { load: async () => ({ comics: [], maxPage: 1 }) }
                comic = {
                    loadInfo: async (id) => ({
                        title: id,
                        cover: "",
                        description: "",
                        tags: {},
                        chapters: new Map([["e1", "第一话"]])
                    }),
                    loadEp: async () => ({ images: [] })
                }
            }
            """
            let source = VeneraSource(id: "venera:uitest",
                                      key: "uitest",
                                      name: "测试编号源",
                                      version: "1.0",
                                      js: script)
            let record = BookSource(id: source.id,
                                    name: source.name,
                                    type: 2,
                                    enabled: true,
                                    rawJson: source.envelopeJSON(),
                                    engine: "venera")
            try? self.sources.upsert(record)
        }
        #endif

        // 每次启动写一行，方便区分「这次是新装的」还是「上次的日志」
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        self.importLog.append("--- 启动 v\(version)，沙盒 \(paths.root.path) ---")
    }

    /// 数据库打不开时，把主库和 sidecar 一起挪到 Backups/DBError-*。
    /// 返回目录名，便于把位置写进启动提示。
    private static func quarantineDatabase(_ paths: SandboxPaths) -> String? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "DBError-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6))"
        let directory = paths.backups.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var movedFiles: [(URL, URL)] = []
        do {
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: paths.database.path + suffix)
                guard fm.fileExists(atPath: source.path) else { continue }
                let destination = directory.appendingPathComponent("library.db\(suffix)")
                try fm.moveItem(at: source, to: destination)
                movedFiles.append((source, destination))
            }
        } catch {
            // 任何一步失败就全部搬回去，宁可保留原状也不要留下半套库。
            for pair in movedFiles.reversed() {
                try? fm.moveItem(at: pair.1, to: pair.0)
            }
            try? fm.removeItem(at: directory)
            return nil
        }
        guard !movedFiles.isEmpty else {
            try? fm.removeItem(at: directory)
            return nil
        }
        return name
    }

    /// 老版本加入书架时没有落封面。书架出现时按需补一次，不阻塞列表。
    /// 源站没有封面规则或封面下载失败时，用书名/作者生成一张本地封面。
    func backfillCover(for book: Book) async -> Book? {
        guard book.origin == .remote, book.coverPath == nil else { return nil }

        var relative: String?
        if let manifest = try? onlineReading.manifest(for: book),
           !manifest.coverUrl.isEmpty,
           let record = try? sources.fetch(id: manifest.sourceId),
           let target = SourceImportService(repo: sources).target(from: record) {
            let headers: [String: String]
            let baseURL: String?
            switch target {
            case .legado(let source):
                headers = sourceClient.imageHeaders(source: source, url: manifest.coverUrl)
                baseURL = source.url
            case .venera(let source):
                headers = veneraRuntime.imageHeaders(for: source, url: manifest.coverUrl)
                baseURL = nil
            }
            relative = await OnlineCoverStore.download(
                urlString: manifest.coverUrl,
                baseURL: baseURL,
                headers: headers,
                bookID: book.id,
                paths: paths
            )
        }

        if relative == nil { return nil }

        var updated = book
        updated.coverPath = relative
        do {
            try books.upsert(updated)
        } catch {
            return nil
        }
        return updated
    }
}
