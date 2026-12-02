import Foundation
import JavaScriptCore
import SwiftSoup
import CryptoKit

public enum LegadoJSError: LocalizedError, Equatable {
    case runtime(String)
    case script(String)
    case timeout
    case http(String)

    public var errorDescription: String? {
        switch self {
        case .runtime(let message): return "Legado JS 运行时错误：\(message)"
        case .script(let message): return "Legado JS 规则报错：\(message)"
        case .timeout: return "Legado JS 规则执行超时"
        case .http(let message): return "Legado JS 网络请求失败：\(message)"
        }
    }
}

/// Legado `@js:` / `<js>` 规则的 JavaScriptCore 执行器。
///
/// 这不是完整的 Android Legado：Java 反射、任意 `Packages.*`、WebView 仍然没有。
/// 但书源脚本里最高频的 `java.ajax/get/post/getString/getElements`、
/// `source.getLoginInfo`、`cookie.*`、`cache.*`、`org.jsoup.Jsoup.parse().select()`
/// 已经可用，足够让大量只在搜索/详情/图片列表里做字符串处理的源跑起来。
public final class LegadoJSEngine: @unchecked Sendable {
    private let session: URLSession
    private let userAgent: String
    private let cookieStore: SourceCookieStore
    private let blockLock = NSLock()
    private var blockedUntil: [String: Date] = [:]

    public init(session: URLSession? = nil,
                userAgent: String = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) "
                    + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1",
                cookieStore: SourceCookieStore = .shared) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            self.session = URLSession(configuration: config)
        }
        self.userAgent = userAgent
        self.cookieStore = cookieStore
    }

    public static func containsScript(_ rule: String) -> Bool {
        let lower = rule.lowercased()
        return lower.contains("@js:") || lower.contains("<js")
    }

    /// 执行一条字符串规则。`result` 是 Legado 的上一段规则结果，脚本里可直接读。
    public func evaluateString(script: String,
                               source: LegadoSource,
                               html: String,
                               baseUrl: String? = nil,
                               result: String = "",
                               variables: [String: String] = [:],
                               book: OnlineBook? = nil,
                               chapter: OnlineChapter? = nil,
                               timeout: TimeInterval = 8) async throws -> String {
        let input = LegadoJSRunInput(script: script,
                                     source: source,
                                     html: html,
                                     baseUrl: baseUrl ?? source.url,
                                     result: result,
                                     variables: variables,
                                     book: book,
                                     chapter: chapter,
                                     mode: .string)
        let value = try await run(input, timeout: timeout)
        return value.first ?? ""
    }

    /// 执行一条列表规则，返回每个元素（HTML 或 JSON 字符串）。
    public func evaluateElements(script: String,
                                 source: LegadoSource,
                                 html: String,
                                 baseUrl: String? = nil,
                                 result: String = "",
                                 variables: [String: String] = [:],
                                 book: OnlineBook? = nil,
                                 chapter: OnlineChapter? = nil,
                                 timeout: TimeInterval = 8) async throws -> [String] {
        let input = LegadoJSRunInput(script: script,
                                     source: source,
                                     html: html,
                                     baseUrl: baseUrl ?? source.url,
                                     result: result,
                                     variables: variables,
                                     book: book,
                                     chapter: chapter,
                                     mode: .elements)
        return try await run(input, timeout: timeout)
    }

    /// 处理规则里内嵌的 `<js>...</js>`。返回替换后的字符串。
    public func evaluateInline(_ template: String,
                               source: LegadoSource,
                               html: String,
                               baseUrl: String? = nil,
                               variables: [String: String] = [:],
                               book: OnlineBook? = nil,
                               chapter: OnlineChapter? = nil,
                               timeout: TimeInterval = 8) async throws -> String {
        guard template.contains("<js>") else { return template }
        var output = ""
        var cursor = template.startIndex
        while let start = template.range(of: "<js>", range: cursor..<template.endIndex),
              let end = template.range(of: "</js>", range: start.upperBound..<template.endIndex) {
            output += template[cursor..<start.lowerBound]
            let script = String(template[start.upperBound..<end.lowerBound])
            let value = try await evaluateString(script: script,
                                                 source: source,
                                                 html: html,
                                                 baseUrl: baseUrl,
                                                 variables: variables,
                                                 book: book,
                                                 chapter: chapter,
                                                 timeout: timeout)
            output += value
            cursor = end.upperBound
        }
        output += template[cursor..<template.endIndex]
        return output
    }

    // MARK: 执行

    private func run(_ input: LegadoJSRunInput, timeout: TimeInterval) async throws -> [String] {
        guard !isBlocked(input.source.id) else { throw LegadoJSError.timeout }

        return try await withCheckedThrowingContinuation { continuation in
            let gate = JSRunGate(continuation: continuation)
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(
                deadline: .now() + .milliseconds(Int(max(timeout, 1) * 1000)),
                repeating: .never,
                leeway: .milliseconds(50)
            )
            timer.setEventHandler { [weak self] in
                // JSContext 没有 terminate API。至少让调用方准时返回，并把该源
                // 暂时拉黑，避免同一条死循环脚本不断占用新的后台线程。
                self?.block(input.source.id)
                gate.resume(.failure(LegadoJSError.timeout))
            }
            timer.resume()

            DispatchQueue.global(qos: .userInitiated).async {
                defer { timer.cancel() }
                do {
                    let value = try self.executeOnCurrentThread(input)
                    gate.resume(.success(value))
                } catch {
                    gate.resume(.failure(error))
                }
            }
        }
    }

    private func block(_ sourceId: String, seconds: TimeInterval = 600) {
        blockLock.lock()
        blockedUntil[sourceId] = Date().addingTimeInterval(seconds)
        blockLock.unlock()
    }

    private func isBlocked(_ sourceId: String) -> Bool {
        blockLock.lock()
        defer { blockLock.unlock() }
        guard let until = blockedUntil[sourceId] else { return false }
        if until <= Date() {
            blockedUntil[sourceId] = nil
            return false
        }
        return true
    }

    private func executeOnCurrentThread(_ input: LegadoJSRunInput) throws -> [String] {
        guard let context = JSContext() else {
            throw LegadoJSError.runtime("无法创建 JavaScriptCore 上下文")
        }

        let runtime = LegadoJSRuntime(input: input,
                                     session: session,
                                     cookieStore: cookieStore,
                                     userAgent: userAgent)
        installBlocks(on: context, runtime: runtime)

        context.evaluateScript(Self.prelude)
        if let exception = context.exception, !exception.isUndefined {
            throw LegadoJSError.runtime(exception.toString() ?? "初始化失败")
        }

        context.setObject(input.source.id, forKeyedSubscript: "__sourceId" as NSString)
        context.setObject(input.source.name, forKeyedSubscript: "__sourceName" as NSString)
        context.setObject(input.source.header ?? "", forKeyedSubscript: "__sourceHeader" as NSString)
        context.setObject(input.html, forKeyedSubscript: "__html" as NSString)
        context.setObject(input.baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        context.setObject(input.result, forKeyedSubscript: "result" as NSString)
        for (key, value) in input.variables {
            context.setObject(value, forKeyedSubscript: key as NSString)
        }

        var bookObject: [String: Any] = [:]
        if let book = input.book {
            bookObject = [
                "name": book.name,
                "author": book.author,
                "bookUrl": book.bookUrl,
                "coverUrl": book.coverUrl,
                "intro": book.intro,
                "kind": book.kind,
                "wordCount": book.wordCount,
                "lastChapter": book.lastChapter
            ]
        }
        context.setObject(bookObject, forKeyedSubscript: "book" as NSString)

        var chapterObject: [String: Any] = [:]
        if let chapter = input.chapter {
            chapterObject = ["name": chapter.name, "url": chapter.url, "updateTime": chapter.updateTime]
        }
        context.setObject(chapterObject, forKeyedSubscript: "chapter" as NSString)

        let script = input.script
        let needsReturnWrapper = script.range(of: #"(?m)^\s*return\b"#, options: .regularExpression) != nil
        let expression = needsReturnWrapper ? "(function(){ \(script)\n })()" : script

        let value = context.evaluateScript(expression)
        if let exception = context.exception, !exception.isUndefined {
            throw LegadoJSError.script(exception.toString() ?? "脚本执行失败")
        }

        switch input.mode {
        case .string:
            return [Self.stringValue(value, context: context)]
        case .elements:
            return Self.elementValues(value, context: context)
        }
    }

    private func installBlocks(on context: JSContext, runtime: LegadoJSRuntime) {
        let http: @convention(block) (JSValue) -> JSValue = { args in
            do {
                let body = try runtime.http(args)
                return JSValue(object: body, in: context)
            } catch {
                context.exception = JSValue(newErrorFromMessage: Self.errorText(error), in: context)
                return JSValue(undefinedIn: context)
            }
        }
        context.setObject(http, forKeyedSubscript: "__legadoHTTP" as NSString)

        let rule: @convention(block) (JSValue, JSValue) -> JSValue = { rule, html in
            let value = runtime.ruleString(rule: rule.toString() ?? "",
                                           html: html.isUndefined || html.isNull
                                                ? runtime.input.html
                                                : html.toString() ?? "")
            return JSValue(object: value, in: context)
        }
        context.setObject(rule, forKeyedSubscript: "__legadoRule" as NSString)

        let elements: @convention(block) (JSValue, JSValue) -> JSValue = { rule, html in
            let values = runtime.ruleElements(rule: rule.toString() ?? "",
                                              html: html.isUndefined || html.isNull
                                                   ? runtime.input.html
                                                   : html.toString() ?? "")
            let array = JSValue(newArrayIn: context)!
            for (index, item) in values.enumerated() {
                array.setObject(item, atIndexedSubscript: index)
            }
            return array
        }
        context.setObject(elements, forKeyedSubscript: "__legadoElements" as NSString)

        let select: @convention(block) (JSValue, JSValue) -> JSValue = { html, selector in
            let rows = runtime.select(html: html.toString() ?? "", selector: selector.toString() ?? "")
            let array = JSValue(newArrayIn: context)!
            for (index, row) in rows.enumerated() {
                array.setObject(row, atIndexedSubscript: index)
            }
            return array
        }
        context.setObject(select, forKeyedSubscript: "__legadoSelect" as NSString)

        let attr: @convention(block) (JSValue, JSValue) -> JSValue = { html, name in
            JSValue(object: runtime.attribute(html: html.toString() ?? "",
                                              name: name.toString() ?? ""),
                    in: context)
        }
        context.setObject(attr, forKeyedSubscript: "__legadoAttr" as NSString)

        let base64EncodeBlock: @convention(block) (JSValue) -> JSValue = { value in
            JSValue(object: runtime.base64Encode(value.toString() ?? ""), in: context)
        }
        context.setObject(base64EncodeBlock, forKeyedSubscript: "__legadoBase64Encode" as NSString)

        let base64DecodeBlock: @convention(block) (JSValue) -> JSValue = { value in
            JSValue(object: runtime.base64Decode(value.toString() ?? ""), in: context)
        }
        context.setObject(base64DecodeBlock, forKeyedSubscript: "__legadoBase64Decode" as NSString)

        let md5Block: @convention(block) (JSValue) -> JSValue = { value in
            JSValue(object: runtime.md5(value.toString() ?? ""), in: context)
        }
        context.setObject(md5Block, forKeyedSubscript: "__legadoMD5" as NSString)

        let urlEncodeBlock: @convention(block) (JSValue) -> JSValue = { value in
            JSValue(object: runtime.urlEncode(value.toString() ?? ""), in: context)
        }
        context.setObject(urlEncodeBlock, forKeyedSubscript: "__legadoURLEncode" as NSString)

        let timeFormatBlock: @convention(block) (JSValue) -> JSValue = { value in
            JSValue(object: runtime.timeFormat(value.toDouble()), in: context)
        }
        context.setObject(timeFormatBlock, forKeyedSubscript: "__legadoTimeFormat" as NSString)

        let loginInfoBlock: @convention(block) () -> JSValue = {
            JSValue(object: runtime.loginInfo, in: context)
        }
        context.setObject(loginInfoBlock, forKeyedSubscript: "__legadoLoginInfo" as NSString)

        let setLoginInfoBlock: @convention(block) (JSValue) -> JSValue = { value in
            runtime.loginInfo = value.toString() ?? ""
            return JSValue(undefinedIn: context)
        }
        context.setObject(setLoginInfoBlock, forKeyedSubscript: "__legadoSetLoginInfo" as NSString)

        let getVariableBlock: @convention(block) () -> JSValue = {
            JSValue(object: runtime.variable, in: context)
        }
        context.setObject(getVariableBlock, forKeyedSubscript: "__legadoGetVariable" as NSString)

        let setVariableBlock: @convention(block) (JSValue) -> JSValue = { value in
            runtime.variable = value.toString() ?? ""
            return JSValue(undefinedIn: context)
        }
        context.setObject(setVariableBlock, forKeyedSubscript: "__legadoSetVariable" as NSString)

        let cookieBlock: @convention(block) (JSValue) -> JSValue = { url in
            JSValue(object: runtime.cookie(url: url.toString() ?? ""), in: context)
        }
        context.setObject(cookieBlock, forKeyedSubscript: "__legadoCookie" as NSString)

        let setCookieBlock: @convention(block) (JSValue, JSValue) -> JSValue = { url, cookie in
            runtime.setCookie(url: url.toString() ?? "", raw: cookie.toString() ?? "")
            return JSValue(undefinedIn: context)
        }
        context.setObject(setCookieBlock, forKeyedSubscript: "__legadoSetCookie" as NSString)

        let cacheGetBlock: @convention(block) (JSValue) -> JSValue = { key in
            JSValue(object: runtime.cacheGet(key.toString() ?? ""), in: context)
        }
        context.setObject(cacheGetBlock, forKeyedSubscript: "__legadoCacheGet" as NSString)

        let cachePutBlock: @convention(block) (JSValue, JSValue) -> JSValue = { key, value in
            runtime.cachePut(key.toString() ?? "", value.toString() ?? "")
            return JSValue(undefinedIn: context)
        }
        context.setObject(cachePutBlock, forKeyedSubscript: "__legadoCachePut" as NSString)

        let logBlock: @convention(block) (JSValue) -> JSValue = { message in
            runtime.log(message.toString() ?? "")
            return JSValue(undefinedIn: context)
        }
        context.setObject(logBlock, forKeyedSubscript: "__legadoLog" as NSString)
    }

    // MARK: 值转换

    private static func stringValue(_ value: JSValue?, context: JSContext) -> String {
        guard let value, !value.isUndefined, !value.isNull else { return "" }
        if value.isString { return value.toString() ?? "" }
        if value.isNumber || value.isBoolean { return value.toString() ?? "" }
        if value.isArray {
            let values = elementValues(value, context: context)
            return values.first ?? ""
        }
        if value.isObject {
            if let json = context.objectForKeyedSubscript("JSON"),
               let string = json.invokeMethod("stringify", withArguments: [value])?.toString(),
               !string.isEmpty, string != "null" {
                return string
            }
        }
        return value.toString() ?? ""
    }

    private static func elementValues(_ value: JSValue?, context: JSContext) -> [String] {
        guard let value, !value.isUndefined, !value.isNull else { return [] }
        if value.isArray {
            guard let array = value.toArray() else { return [] }
            return array.compactMap { item in
                if let text = item as? String { return text }
                if let object = item as? [String: Any],
                   let outer = object["_outerHtml"] as? String, !outer.isEmpty {
                    return outer
                }
                if JSONSerialization.isValidJSONObject(item),
                   let data = try? JSONSerialization.data(withJSONObject: item),
                   let text = String(data: data, encoding: .utf8) {
                    return text
                }
                return String(describing: item)
            }
        }
        let single = stringValue(value, context: context)
        return single.isEmpty ? [] : [single]
    }

    private static func errorText(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: JS 预置

    private static let prelude = #"""
    function __legadoBodyString(value) {
      if (value == null) return '';
      if (typeof value === 'object') {
        try { return JSON.stringify(value); } catch (e) { return String(value); }
      }
      return String(value);
    }
    function __legadoBody(response) {
      if (!response || response.error) return '';
      return response.body == null ? '' : String(response.body);
    }
    var java = {
      ajax: function(url, headers) { return __legadoBody(__legadoHTTP({url: String(url), method: 'GET', headers: headers || null})); },
      get: function(url, headers) { return __legadoBody(__legadoHTTP({url: String(url), method: 'GET', headers: headers || null})); },
      post: function(url, body, headers) { return __legadoBody(__legadoHTTP({url: String(url), method: 'POST', body: __legadoBodyString(body), headers: headers || null})); },
      head: function(url, headers) { return __legadoBody(__legadoHTTP({url: String(url), method: 'HEAD', headers: headers || null})); },
      getResponse: function(url, headers) { return __legadoHTTP({url: String(url), method: 'GET', headers: headers || null}); },
      getString: function(rule, html) { return __legadoRule(String(rule), html == null ? '' : String(html)); },
      getElements: function(rule, html) { return __legadoElements(String(rule), html == null ? '' : String(html)); },
      base64Encode: function(value) { return __legadoBase64Encode(String(value)); },
      base64Decode: function(value) { return __legadoBase64Decode(String(value)); },
      md5Encode: function(value) { return __legadoMD5(String(value)); },
      md5Encode16: function(value) { return __legadoMD5(String(value)).substring(8, 24); },
      urlEncode: function(value) { return __legadoURLEncode(String(value)); },
      encodeURI: function(value) { return __legadoURLEncode(String(value)); },
      timeFormat: function(value) { return __legadoTimeFormat(Number(value) || 0); },
      log: function(value) { __legadoLog(String(value)); return value; },
      getRegex: function(pattern, text, index) {
        var match = String(text).match(new RegExp(pattern));
        if (!match) return '';
        var i = index == null ? 0 : Number(index);
        return match[i] == null ? '' : match[i];
      }
    };
    var source = {
      getKey: function() { return __sourceId; },
      getName: function() { return __sourceName; },
      getUrl: function() { return baseUrl; },
      getHeader: function() { return __sourceHeader; },
      getLoginInfo: function() { return __legadoLoginInfo(); },
      setLoginInfo: function(value) { __legadoSetLoginInfo(String(value)); },
      getVariable: function() { return __legadoGetVariable(); },
      setVariable: function(value) { __legadoSetVariable(String(value)); }
    };
    var cookie = {
      getCookie: function(url) { return __legadoCookie(String(url)); },
      setCookie: function(url, value) { __legadoSetCookie(String(url), String(value)); },
      removeCookie: function(url) { __legadoSetCookie(String(url), ''); }
    };
    var cache = {
      get: function(key) { return __legadoCacheGet(String(key)); },
      put: function(key, value) { __legadoCachePut(String(key), String(value)); },
      delete: function(key) { __legadoCachePut(String(key), ''); }
    };
    function __legadoMakeElement(object) {
      object.text = function() { return this._text || ''; };
      object.html = function() { return this._html || ''; };
      object.outerHtml = function() { return this._outerHtml || ''; };
      object.attr = function(name) { return __legadoAttr(this._outerHtml || '', String(name)); };
      object.select = function(selector) {
        return __legadoWrapList(__legadoSelect(this._outerHtml || '', String(selector)).map(__legadoMakeElement));
      };
      object.size = function() { return 1; };
      object.get = function() { return this; };
      return object;
    }
    function __legadoWrapList(list) {
      list.text = function() { return list.length ? (list[0].text ? list[0].text() : (list[0]._text || '')) : ''; };
      list.html = function() { return list.length ? (list[0].html ? list[0].html() : (list[0]._html || '')) : ''; };
      list.attr = function(name) { return list.length && list[0].attr ? list[0].attr(name) : ''; };
      list.size = function() { return list.length; };
      list.get = function(index) { return list[index]; };
      return list;
    }
    var org = {
      jsoup: {
        Jsoup: {
          parse: function(html) {
            return {
              select: function(selector) {
                return __legadoWrapList(__legadoSelect(String(html), String(selector)).map(__legadoMakeElement));
              }
            };
          }
        }
      }
    };
    """#
}

// MARK: - 单次执行输入

private enum LegadoJSMode: Sendable {
    case string
    case elements
}

private struct LegadoJSRunInput: Sendable {
    var script: String
    var source: LegadoSource
    var html: String
    var baseUrl: String
    var result: String
    var variables: [String: String]
    var book: OnlineBook?
    var chapter: OnlineChapter?
    var mode: LegadoJSMode
}

/// Swift 的 continuation 只能 resume 一次；超时和 JS 完成可能同时发生，这里做一次性门闩。
private final class JSRunGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<[String], Error>

    init(continuation: CheckedContinuation<[String], Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<[String], Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(with: result)
    }
}

// MARK: - 运行时

private final class LegadoJSRuntime: @unchecked Sendable {
    let input: LegadoJSRunInput
    private let session: URLSession
    private let cookieStore: SourceCookieStore
    private let userAgent: String

    init(input: LegadoJSRunInput,
         session: URLSession,
         cookieStore: SourceCookieStore,
         userAgent: String) {
        self.input = input
        self.session = session
        self.cookieStore = cookieStore
        self.userAgent = userAgent
    }

    var loginInfo: String {
        get { UserDefaults.standard.string(forKey: "legado.login.\(input.source.id)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "legado.login.\(input.source.id)") }
    }

    var variable: String {
        get { UserDefaults.standard.string(forKey: "legado.variable.\(input.source.id)") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "legado.variable.\(input.source.id)") }
    }

    func ruleString(rule: String, html: String) -> String {
        RuleRunner.string(rule, html: html.isEmpty ? input.html : html, baseUrl: input.baseUrl)
    }

    func ruleElements(rule: String, html: String) -> [String] {
        RuleRunner.elements(rule, html: html.isEmpty ? input.html : html, baseUrl: input.baseUrl)
    }

    func select(html: String, selector: String) -> [[String: String]] {
        guard let doc = try? SwiftSoup.parse(html),
              let elements = try? doc.select(selector).array() else { return [] }
        return elements.map { element in
            [
                "_text": (try? element.text()) ?? "",
                "_html": (try? element.html()) ?? "",
                "_outerHtml": (try? element.outerHtml()) ?? ""
            ]
        }
    }

    func attribute(html: String, name: String) -> String {
        guard let doc = try? SwiftSoup.parse(html),
              let element = try? doc.select("*").first() else { return "" }
        return (try? element.attr(name)) ?? ""
    }

    func base64Encode(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
    }

    func base64Decode(_ value: String) -> String {
        guard let data = Data(base64Encoded: value, options: [.ignoreUnknownCharacters]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func md5(_ value: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    func timeFormat(_ timestamp: Double) -> String {
        guard timestamp > 0 else { return "" }
        let date = Date(timeIntervalSince1970: timestamp > 10_000_000_000 ? timestamp / 1000 : timestamp)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    func cookie(url: String) -> String {
        guard let parsed = URL(string: url) else { return "" }
        return cookieStore.cookieHeader(sourceId: input.source.id, url: parsed)
    }

    func setCookie(url: String, raw: String) {
        guard let parsed = URL(string: url) else { return }
        if raw.isEmpty {
            cookieStore.removeCookies(sourceId: input.source.id, url: parsed)
        } else {
            cookieStore.setCookie(sourceId: input.source.id, url: parsed, raw: raw)
        }
    }

    func cacheGet(_ key: String) -> String {
        LegadoJSCache.shared.get(sourceId: input.source.id, key: key)
    }

    func cachePut(_ key: String, _ value: String) {
        LegadoJSCache.shared.put(sourceId: input.source.id, key: key, value: value)
    }

    func log(_ message: String) {
        #if DEBUG
        print("[LegadoJS] \(input.source.name): \(message)")
        #endif
    }

    // MARK: 网络

    func http(_ arguments: JSValue) throws -> String {
        let dictionary = arguments.toDictionary() ?? [:]
        var values: [String: Any] = [:]
        for (key, value) in dictionary {
            if let key = key as? String { values[key] = value }
        }

        let rawURL = (values["url"] as? String) ?? arguments.toString() ?? ""
        guard !rawURL.isEmpty else { throw LegadoJSError.http("URL 为空") }

        let spec = SourceClient.requestSpec(rawURL)
        let urlString = RuleRunner.resolveURL(spec.url, baseUrl: input.source.url)
        guard let url = URL(string: urlString) else { throw LegadoJSError.http("无效 URL：\(rawURL)") }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpMethod = (values["method"] as? String)?.uppercased() ?? spec.method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        for (key, value) in SourceClient.parseHeader(input.source.header) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in spec.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let headers = values["headers"] as? [String: Any] {
            for (key, value) in headers {
                request.setValue(String(describing: value), forHTTPHeaderField: key)
            }
        }
        let cookie = cookieStore.cookieHeader(sourceId: input.source.id, url: url)
        if !cookie.isEmpty, request.value(forHTTPHeaderField: "Cookie") == nil {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let body = values["body"] as? String ?? spec.body
        if let body, request.httpMethod != "GET", request.httpMethod != "HEAD" {
            request.httpBody = body.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultResponse: URLResponse?
        var resultError: Error?
        let task = session.dataTask(with: request) { data, response, error in
            resultData = data
            resultResponse = response
            resultError = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            throw LegadoJSError.http("请求超时：\(urlString)")
        }
        if let resultError {
            throw LegadoJSError.http(resultError.localizedDescription)
        }
        if let response = resultResponse as? HTTPURLResponse {
            cookieStore.store(sourceId: input.source.id, url: url, response: response)
            guard (200...399).contains(response.statusCode) else {
                throw LegadoJSError.http("站点返回 HTTP \(response.statusCode)")
            }
        }
        guard let data = resultData else {
            throw LegadoJSError.http("响应为空")
        }
        if let response = resultResponse {
            if let text = SourceClient.decode(data: data, response: response) {
                return text
            }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        throw LegadoJSError.http("响应无法解码")
    }
}

// MARK: - 源内缓存

private final class LegadoJSCache: @unchecked Sendable {
    static let shared = LegadoJSCache()
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func get(sourceId: String, key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return values["\(sourceId)|\(key)"] ?? ""
    }

    func put(sourceId: String, key: String, value: String) {
        lock.lock()
        if value.isEmpty {
            values["\(sourceId)|\(key)"] = nil
        } else {
            values["\(sourceId)|\(key)"] = value
        }
        lock.unlock()
    }
}
