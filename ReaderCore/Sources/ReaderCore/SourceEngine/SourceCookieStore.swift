import Foundation

/// 按书源隔离的 Cookie 罐。
///
/// URLSession 默认的 `HTTPCookieStorage` 是所有请求共享的，多个源互相污染，
/// 而且很多漫画图床和 API 源只认 `Cookie` 请求头，不认 URLSession 的自动存储。
/// 这里显式保存「源 id → 域名 → name=value」，由 SourceClient / Venera / 图片下载器
/// 自己拼 `Cookie` 头，登录后也能跨请求复用。
public final class SourceCookieStore: @unchecked Sendable {
    public static let shared = SourceCookieStore()

    private struct Jar {
        /// domain（小写、不带前导点）→ name → value
        var domains: [String: [String: String]] = [:]
        /// 没有 domain 的旧式 Cookie 兜底
        var hostOnly: [String: [String: String]] = [:]
    }

    private let lock = NSLock()
    private var jars: [String: Jar] = [:]

    public init() {}

    // MARK: 读取

    /// 某个 URL 可用的 Cookie 头。按域名后缀匹配，`img.example.com` 能拿到
    /// `.example.com` 的 Cookie。
    public func cookieHeader(sourceId: String, url: URL) -> String {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return "" }
        lock.lock()
        defer { lock.unlock() }
        guard let jar = jars[sourceId] else { return "" }

        var values: [String: String] = [:]
        for (domain, cookies) in jar.domains where matches(host: host, domain: domain) {
            for (name, value) in cookies { values[name] = value }
        }
        for (key, cookies) in jar.hostOnly where matches(host: host, domain: key) {
            for (name, value) in cookies { values[name] = value }
        }
        return serialize(values)
    }

    /// 不区分域名，把该源所有 Cookie 拼起来。图片 CDN 常常和主站不同域，
    /// 但只认登录 Cookie；图片下载器用它做兜底。
    public func allCookieHeader(sourceId: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let jar = jars[sourceId] else { return "" }
        var values: [String: String] = [:]
        for cookies in jar.domains.values {
            for (name, value) in cookies { values[name] = value }
        }
        for cookies in jar.hostOnly.values {
            for (name, value) in cookies { values[name] = value }
        }
        return serialize(values)
    }

    public func hasCookies(sourceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let jar = jars[sourceId] else { return false }
        return !jar.domains.isEmpty || !jar.hostOnly.isEmpty
    }

    // MARK: 写入

    public func store(sourceId: String, url: URL, response: HTTPURLResponse) {
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            guard let key = pair.key as? String else { return }
            result[key] = String(describing: pair.value)
        }
        store(sourceId: sourceId, url: url, headerFields: fields)
    }

    public func store(sourceId: String, url: URL, headerFields: [String: String]) {
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        guard !cookies.isEmpty else { return }
        for cookie in cookies {
            set(sourceId: sourceId,
                domain: cookie.domain,
                name: cookie.name,
                value: cookie.value)
        }
    }

    /// 手动写入一条 `Set-Cookie` 或 `name=value; Path=/`。
    public func setCookie(sourceId: String, url: URL, raw: String) {
        let cookies: [HTTPCookie]
        if raw.lowercased().contains("set-cookie:") {
            let value = raw.replacingOccurrences(of: "set-cookie:", with: "", options: .caseInsensitive)
            cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": value], for: url)
        } else {
            cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url)
        }
        guard !cookies.isEmpty else {
            // 解析不了就按 `a=b; c=d` 手工拆，至少保住所需要的那一个。
            let first = raw.components(separatedBy: ";").first ?? raw
            let parts = first.components(separatedBy: "=")
            guard parts.count >= 2 else { return }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            set(sourceId: sourceId, domain: url.host ?? "", name: name, value: value)
            return
        }
        for cookie in cookies {
            set(sourceId: sourceId,
                domain: cookie.domain,
                name: cookie.name,
                value: cookie.value)
        }
    }

    public func removeCookie(sourceId: String, url: URL, name: String) {
        guard let host = url.host?.lowercased() else { return }
        lock.lock()
        defer { lock.unlock() }
        guard var jar = jars[sourceId] else { return }
        for key in jar.domains.keys where matches(host: host, domain: key) {
            jar.domains[key]?[name] = nil
        }
        for key in jar.hostOnly.keys where matches(host: host, domain: key) {
            jar.hostOnly[key]?[name] = nil
        }
        jars[sourceId] = jar
    }

    /// Legado 的 `cookie.removeCookie(url)` 没有 name 参数，语义是删掉该 URL 可用的全部 Cookie。
    public func removeCookies(sourceId: String, url: URL) {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard var jar = jars[sourceId] else { return }
        for key in jar.domains.keys where matches(host: host, domain: key) {
            jar.domains[key] = nil
        }
        for key in jar.hostOnly.keys where matches(host: host, domain: key) {
            jar.hostOnly[key] = nil
        }
        jars[sourceId] = jar
    }

    public func clear(sourceId: String) {
        lock.lock()
        jars[sourceId] = nil
        lock.unlock()
    }

    // MARK: 内部

    private func set(sourceId: String, domain: String, name: String, value: String) {
        guard !name.isEmpty else { return }
        let cleaned = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        lock.lock()
        var jar = jars[sourceId] ?? Jar()
        if cleaned.isEmpty {
            var cookies = jar.hostOnly[""] ?? [:]
            cookies[name] = value
            jar.hostOnly[""] = cookies
        } else {
            var cookies = jar.domains[cleaned] ?? [:]
            cookies[name] = value
            jar.domains[cleaned] = cookies
        }
        jars[sourceId] = jar
        lock.unlock()
    }

    private func matches(host: String, domain: String) -> Bool {
        let cleaned = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if cleaned.isEmpty { return true }
        return host == cleaned || host.hasSuffix("." + cleaned)
    }

    private func serialize(_ values: [String: String]) -> String {
        values.keys.sorted().map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "; ")
    }
}
