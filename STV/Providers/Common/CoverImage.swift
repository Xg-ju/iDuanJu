import Foundation
import ImageIO
import UIKit
import CommonCrypto
import CoreImage
import SwiftUI
import WebKit

/// How a remote cover must be decoded before UIImage can show it.
enum CoverKind {
    case plain
    /// Huangguo AI CDN (pic.drleao.cn / pic.gwvoos.com / pic.hfdqcn.cn): whole body is AES-128-CBC ciphertext (no padding).
    case aiAES
    /// Huangguo legacy/cloudfront CDN: first 100 bytes XOR with repeating "2019ysapp7527".
    case legacyXOR
}

enum CoverCrypto {
    /// From AI site crypto-worker.js media_key / media_iv (ASCII digits→chars).
    static let aiKey = Array("f5d965df75336270".utf8)
    static let aiIV  = Array("97b60394abc2fbe1".utf8)
    /// From legacy frontend ue.imgKey.
    static let xorKey = Array("2019ysapp7527".utf8)

    static func kind(for url: String) -> CoverKind {
        let l = url.lowercased()
        if l.contains("pic.drleao.cn") || l.contains("drleao.") || l.contains("qnlycc.") || l.contains("gwvoos.") || l.contains("hfdqcn.")
            || (l.contains("//pic.") && l.contains("/upload_01/")) { return .aiAES }
        if l.contains("lkkwip.cn") || l.contains("/cf") && l.contains("/image/") { return .legacyXOR }
        // Relative legacy paths are absolutized before fetch; treat bare cf* as XOR.
        if url.hasPrefix("cf") || url.hasPrefix("hc") { return .legacyXOR }
        return .plain
    }

    static func decrypt(_ data: Data, kind: CoverKind) throws -> Data {
        switch kind {
        case .plain: return data
        case .aiAES:
            guard data.count >= 16, data.count % 16 == 0 else { throw ProviderError.invalid("AI cover length") }
            var out = [UInt8](repeating: 0, count: data.count)
            var moved = 0
            let st = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                             aiKey, aiKey.count, aiIV, [UInt8](data), data.count, &out, out.count, &moved)
            guard st == kCCSuccess else { throw ProviderError.invalid("AI cover AES \(st)") }
            return Data(out[0..<moved])
        case .legacyXOR:
            var b = [UInt8](data)
            let n = min(100, b.count)
            for i in 0..<n { b[i] ^= xorKey[i % xorKey.count] }
            return Data(b)
        }
    }
}

/// Decode sizes (longest side, px). Views that know their size pass one; others are bucketed from their measured size.
enum CoverPixels {
    /// 52–76 pt rows and shelves.
    static let thumb = 240
    /// Three-column 3:4 posters on every iPhone scale.
    static let poster = 480
    /// Two-column 16:9 cards.
    static let wide = 640
    /// Full-width artwork.
    static let hero = 1080
    static let ladder = [240, 480, 640, 1080, 1600]
    static func bucket(_ px: CGFloat) -> Int { ladder.first { CGFloat($0) >= px } ?? 1600 }
}

/// 全站封面 URL 归一化（唯一入口）：各源/插件/书源给的封面形态五花八门，
/// 以前只有抖音区补 `//`、音乐区补 `//`，其余 `//cdn…`、`&amp;`、空格/中文、
/// `https:\/\/`、引号包裹、data: 等一律在下载层被判 invalid → 某些作品封面空白。
/// 现在 CoverStore 所有入口（缓存查/下载/预取/背景）先过这里，缓存键也统一。
/// 相对路径（无 host）无从补全（不知道片源地址），返回 nil 让上层直接画失败占位，
/// 不再发注定失败的请求；相对路径应在各源解析时用其 base 补全。
enum CoverURL {
    /// 不经网络、原样透传的内部 scheme（插件图/本地文件/Telegram/DEBUG fixture）。
    private static let passthrough = ["idjimg://", "file://", "tdfile://", "fixture://"]

    static func normalize(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        // BOM / 零宽字符常混在抓取的 URL 里，URL(string:) 直接判 nil。
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{200C}\u{200D}"))
        // 引号包裹（JSON/HTML 残留）与转义斜杠、HTML 实体（&amp; 毁掉签名 query）。
        if text.count >= 2, (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = text.replacingOccurrences(of: "\\/", with: "/")
        if text.contains("&") { text = HTML.unescape(text) }
        guard !text.isEmpty, !isPlaceholder(text) else { return nil }
        let lower = text.lowercased()
        if passthrough.contains(where: { lower.hasPrefix($0) }) {
            // 本地文件路径可能含空格/中文，URL(string:) 会判 nil 后误入网络下载。
            return lower.hasPrefix("file://") ? percentEncode(text) : text
        }
        if lower.hasPrefix("data:image/") { return text }
        if text.hasPrefix("//") { text = "https:" + text }
        // scheme 大小写不一（HTTP://…）：统一小写，host/path 大小写敏感不动。
        if let sep = text.range(of: "://") {
            let scheme = text[..<sep.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            text = scheme + String(text[sep.lowerBound...])
        } else {
            return nil // 相对路径/裸域名：无 base 不可达
        }
        let encoded = percentEncode(text)
        guard let url = URL(string: encoded), let host = url.host, !host.isEmpty else { return nil }
        return encoded
    }

    /// 懒加载占位图（blank.gif 等）不是封面：显示出来就是一块空白/透明图，
    /// 判空走失败占位（或 fallback 封面）反而有图。只认明确的占位文件名。
    static func isPlaceholder(_ raw: String) -> Bool {
        let path = raw.lowercased().split(separator: "?").first.map(String.init) ?? ""
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        let stem = name.split(separator: ".").first.map(String.init) ?? name
        return ["blank", "spacer", "transparent", "loading", "lazyload", "1x1", "pixel", "grey", "gray"].contains(stem)
            && ["gif", "png", "jpg", "jpeg", "webp", "svg"].contains(name.split(separator: ".").last.map(String.init) ?? "")
    }

    /// 空格/中文/竖线等非法字符编码，已有 %XX 不二次编码（签名 URL 不能动）。
    private static func percentEncode(_ text: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=")
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "%" {
                let a = text.index(after: i)
                if a < text.endIndex, text[a].isHexDigit {
                    let b = text.index(after: a)
                    if b < text.endIndex, text[b].isHexDigit {
                        out.append(contentsOf: text[i...b]); i = text.index(after: b); continue
                    }
                }
                out += "%25"; i = a; continue
            }
            if ch.isASCII, allowed.contains(ch) { out.append(ch) }
            else { for byte in String(ch).utf8 { out += String(format: "%%%02X", byte) } }
            i = text.index(after: i)
        }
        return out
    }

    /// 首选失败后依次可试的等价地址（同图异路）：http↔https 互换、
    /// iOS16 解不了的 .avif/.svg（及个别坏 .webp）换 .jpg 兄弟文件、
    /// 签名过期（auth/expires/token 类 query）去掉 query 试公开对象。
    /// 只在首选失败后用，签名因此失效也只是多一次有界请求。
    static func variants(of url: String) -> [String] {
        var schemeFlip: String?
        var extSwap: [String] = []
        var queryStrip: String?
        if url.hasPrefix("http://") { schemeFlip = "https://" + url.dropFirst(7) }
        else if url.hasPrefix("https://") { schemeFlip = "http://" + url.dropFirst(8) }
        if var comps = URLComponents(string: url) {
            let ext = (comps.path as NSString).pathExtension.lowercased()
            if ["avif", "svg", "webp", "heic", "heif"].contains(ext) {
                comps.path = (comps.path as NSString).deletingPathExtension + ".jpg"
                if let s = comps.string { extSwap.append(s) }
                if comps.scheme == "https" { comps.scheme = "http"; if let s = comps.string { extSwap.append(s) } }
            }
            if let q = comps.query?.lowercased(),
               ["auth", "expires", "expire", "token", "sign", "signature", "key-pair", "policy"].contains(where: { q.contains($0) }) {
                comps.query = nil
                queryStrip = comps.string
            }
        }
        // http 首选先升级 https；https 首选先换 .jpg 兄弟文件，降 http 放后面。
        let ordered = url.hasPrefix("http://")
            ? [schemeFlip].compactMap { $0 } + extSwap + [queryStrip].compactMap { $0 }
            : extSwap + [schemeFlip, queryStrip].compactMap { $0 }
        var out: [String] = []
        for s in ordered where s != url && !out.contains(s) { out.append(s) }
        return out
    }

    /// 失败是否值得退避重试：上游/网络瞬时错误重试，参数/未授权类不重试
    /// （插件未授权重试会反复弹域名授权）。
    static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let e = error as? ProviderError {
            if case .upstream = e { return true }
            return false
        }
        if let e = error as? URLError {
            return ![.cancelled, .badURL, .unsupportedURL].contains(e.code)
        }
        return false
    }
}

/// SVG 光栅化并发闸（最多 2 个离屏 WebView 同时渲染）。
private actor CoverSVGGate {
    static let shared = CoverSVGGate()
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if running < 2 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { running = max(0, running - 1) }
        else { waiters.removeFirst().resume() }
    }
}

/// 等离屏 WebView 导航完成（带超时，只 resume 一次）。
private final class CoverSVGWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var outcome: Result<Void, Error>?

    func wait(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            if let outcome { c.resume(with: outcome); return }
            continuation = c
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(ProviderError.upstream("cover svg timeout")))
            }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard outcome == nil else { return }
        outcome = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(.failure(error))
    }
}

/// Cancellation for work already queued on the decode queue.
private final class CoverCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}

/// One running load shared by every view asking for the same thing. It is cancelled once all of them are gone, so a fast
/// scroll does not leave a queue of downloads and decodes nobody is looking at any more.
private final class CoverFlight<T> {
    let task: Task<T, Error>
    var waiters = 0
    var gone = 0
    init(_ task: Task<T, Error>) { self.task = task }
}

/// Disk+memory cache of decrypted cover images. Shared by all poster views.
/// Disk reads and decoding run on a small concurrent queue (never on the main thread, never serialised on the actor), and
/// images are decoded to the size they are shown at.
actor CoverStore {
    static let shared = CoverStore()
    private nonisolated let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = Int(min(160 * 1024 * 1024, ProcessInfo.processInfo.physicalMemory / 32))
        return cache
    }()
    private var images: [String: CoverFlight<UIImage>] = [:]
    private var bodies: [String: CoverFlight<PluginMedia.DisplayPayload>] = [:]
    private var trimmed = false
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        // Covers are kept (decrypted) in `diskDir`; a second copy in URLCache only costs disk and memory.
        c.urlCache = nil
        return URLSession(configuration: c)
    }()
    /// 直连会话（系统代理全关）：音乐 CDN 走系统代理会挂，是原音乐独立缓存的
    /// 硬要求。缓存/解码仍全站共用这一份，只是传输层不同。
    private let directSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 25
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "HTTPProxy": "", "HTTPSProxy": "", "SOCKSProxy": "",
        ]
        return URLSession(configuration: c)
    }()

    private static let diskDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("stv-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private static func diskFile(_ url: String) -> URL { diskDir.appendingPathComponent(Bytes.hex(Bytes.md5(url)) + ".img") }

    private static let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "stv.cover.decode"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
        return q
    }()
    private static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        let cancel = CoverCancel()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                decodeQueue.addOperation {
                    if cancel.isSet { c.resume(throwing: CancellationError()); return }
                    c.resume(with: Result { try autoreleasepool { try work() } })
                }
            }
        } onCancel: { cancel.set() }
    }

    private static func key(_ url: String, _ px: Int?) -> NSString {
        // data: 内联图整串可达 MB 级，缓存键用摘要，别把原文塞进 NSCache 键。
        let base = url.hasPrefix("data:") ? "data:" + Bytes.hex(Bytes.md5(url)) : url
        return (px.map { "\(base)|px\($0)" } ?? base) as NSString
    }

    /// Synchronous thread-safe memory lookup so views (e.g. detail hero) render on frame 0 without flashing a placeholder.
    nonisolated func cachedImage(url raw: String, fallback: String? = nil, maxPixelSize: Int? = nil) -> UIImage? {
        for candidate in [raw, fallback ?? ""] {
            guard let url = CoverURL.normalize(candidate) else { continue }
            if let hit = memory.object(forKey: Self.key(url, maxPixelSize)) { return hit }
            if maxPixelSize != nil, let hit = memory.object(forKey: Self.key(url, nil)) { return hit }
        }
        return nil
    }

    /// Any decoded size of `url`, largest first: what to show while the exact size is on its way.
    nonisolated func cachedVariant(url raw: String, fallback: String? = nil) -> UIImage? {
        for candidate in [raw, fallback ?? ""] {
            guard let url = CoverURL.normalize(candidate) else { continue }
            if let hit = memory.object(forKey: Self.key(url, nil)) { return hit }
            for px in CoverPixels.ladder.reversed() { if let hit = memory.object(forKey: Self.key(url, px)) { return hit } }
        }
        return nil
    }

    func image(url raw: String, headers: [String: String] = [:], maxPixelSize: Int? = nil, maxWidth: Int? = nil, direct: Bool = false) async throws -> UIImage {
        guard let url = CoverURL.normalize(raw) else { throw ProviderError.invalid("empty cover") }
        let key: NSString
        if let maxWidth, maxPixelSize == nil {
            key = ((Self.key(url, nil) as String) + "|w\(maxWidth)") as NSString
        } else {
            key = Self.key(url, maxPixelSize)
        }
        if let hit = memory.object(forKey: key) { return hit }
        // flight 按传输层+headers 分开：直连与普通、带防盗链 Referer 与不带，
        // 不能互相合并成对方的失败；缓存键不分，拿到图后全站共用。
        let headerMark = headers.isEmpty ? "" : "|" + Bytes.hex(Bytes.md5(headers.sorted { $0.key.lowercased() < $1.key.lowercased() }.map { "\($0.key.lowercased()):\($0.value)" }.joined(separator: "\n")))
        let name = (key as String) + (direct ? "|direct" : "") + headerMark
        let flight: CoverFlight<UIImage>
        if let running = images[name] {
            flight = running
        } else {
            flight = CoverFlight(Task.detached(priority: .userInitiated) { try await self.load(url: url, headers: headers, px: maxPixelSize, maxWidth: maxWidth, direct: direct) })
            images[name] = flight
        }
        flight.waiters += 1
        let task = flight.task
        do {
            let img = try await withTaskCancellationHandler { try await task.value } onCancel: { Task { await self.leaveImage(name) } }
            if images[name] === flight { images[name] = nil }
            cache(img, key)
            return img
        } catch {
            if images[name] === flight { images[name] = nil }
            throw error
        }
    }

    private func leaveImage(_ name: String) {
        guard let f = images[name] else { return }
        f.gone += 1
        if f.gone >= f.waiters { f.task.cancel(); images[name] = nil }
    }
    private func leaveBody(_ url: String) {
        guard let f = bodies[url] else { return }
        f.gone += 1
        if f.gone >= f.waiters { f.task.cancel(); bodies[url] = nil }
    }

    private nonisolated func load(url: String, headers: [String: String], px: Int?, maxWidth: Int? = nil, direct: Bool = false) async throws -> UIImage {
        #if DEBUG
        if url.hasPrefix("fixture://"), let art = CoverFixture.art(url) { return art }
        #endif
        if url.hasPrefix("tdfile://") {
            // Telegram media read through TDLib (restricted / private channels): downloadFile → local path.
            let local = try await TDLibService.shared.file(url)
            return try await Self.offMain { try Self.decode(file: local, px: px, maxWidth: maxWidth) }
        }
        if url.hasPrefix("file://"), let u = URL(string: url) {
            // Downloaded Telegram photos / offline manga pages / imported book covers.
            return try await Self.offMain { try Self.decode(file: u, px: px, maxWidth: maxWidth) }
        }
        if url.hasPrefix("data:image/") {
            // 内联封面（部分书源/插件直接给 base64）：本地解码，不落盘不发请求。
            guard let comma = url.firstIndex(of: ",") else { throw ProviderError.invalid("cover data url") }
            let meta = url[..<comma].lowercased()
            let payload = String(url[url.index(after: comma)...])
            let data: Data?
            if meta.contains(";base64") {
                data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            } else {
                data = payload.removingPercentEncoding.flatMap { $0.data(using: .utf8) }
            }
            guard let data, !data.isEmpty, data.count <= 30 << 20 else { throw ProviderError.invalid("cover data url") }
            if Self.isSVG(data) { return try await Self.rasterizeSVG(data, px: px) }
            return try await Self.offMain { try Self.decode(data: data, px: px, maxWidth: maxWidth) }
        }
        let disk = Self.diskFile(url)
        if FileManager.default.fileExists(atPath: disk.path) {
            if let img = try? await Self.offMain({ try Self.decode(file: disk, px: px, maxWidth: maxWidth) }) { return img }
            // 磁盘里可能是旧版存下的 SVG 原文（ImageIO 解不了）：光栅化后
            // 以 PNG 回写，下次直接命中解码；其余坏字节照旧淘汰重下。
            if let raw = try? Data(contentsOf: disk), Self.isSVG(raw),
               let img = try? await Self.rasterizeSVG(raw, px: px) {
                if let png = img.pngData() { try? png.write(to: disk, options: .atomic) }
                return img
            }
            // Evict undecodable/corrupt cached bytes so future loads don't keep failing ImageIO on stale ciphertext.
            try? FileManager.default.removeItem(at: disk)
        }
        try Task.checkCancellation()
        // One raw file on disk per URL, persisted only after ImageIO validates the bytes.
        let payload = try await body(url: url, headers: headers, direct: direct)
        switch payload {
        case .data(let data):
            // SVG（IPTV 台标/部分片源 logo 极常见）：ImageIO 解不了，以前
            // 直接判失败走占位。现在光栅化成位图，落盘存 PNG 而非原文。
            if Self.isSVG(data) {
                let img = try await Self.rasterizeSVG(data, px: px)
                Task.detached(priority: .utility) {
                    if !FileManager.default.fileExists(atPath: disk.path),
                       let png = img.pngData() {
                        try? png.write(to: disk, options: .atomic)
                    }
                }
                return img
            }
            let img = try await Self.offMain { try Self.decode(data: data, px: px, maxWidth: maxWidth) }
            Task.detached(priority: .utility) {
                if !FileManager.default.fileExists(atPath: disk.path) {
                    try? data.write(to: disk, options: .atomic)
                }
            }
            return img
        case .image(let unscrambled):
            let img = try await Self.offMain { Self.downsample(image: unscrambled, px: px, maxWidth: maxWidth) }
            Task.detached(priority: .utility) {
                if !FileManager.default.fileExists(atPath: disk.path),
                   let bytes = unscrambled.jpegData(compressionQuality: 0.90) {
                    try? bytes.write(to: disk, options: .atomic)
                }
            }
            return img
        }
    }

    /// Downloaded (and decrypted) bytes or directly unscrambled display image; disk caching happens asynchronously.
    private func body(url: String, headers: [String: String], direct: Bool = false) async throws -> PluginMedia.DisplayPayload {
        let headerMark = headers.isEmpty ? "" : "|" + Bytes.hex(Bytes.md5(headers.sorted { $0.key.lowercased() < $1.key.lowercased() }.map { "\($0.key.lowercased()):\($0.value)" }.joined(separator: "\n")))
        let flightKey = (Self.key(url, nil) as String) + (direct ? "|direct" : "") + headerMark
        let flight: CoverFlight<PluginMedia.DisplayPayload>
        if let running = bodies[flightKey] {
            flight = running
        } else {
            let session = direct ? directSession : session
            flight = CoverFlight(Task.detached(priority: .userInitiated) {
                if url.hasPrefix(PluginMedia.scheme) {
                    // Plugin images: allow-list + per-plugin cookies + bounded native transforms (PluginMedia).
                    return try await PluginMedia.loadForDisplay(url)
                } else {
                    return .data(try await Self.download(url: url, headers: headers, session: session))
                }
            })
            bodies[flightKey] = flight
            trimOnce()
        }
        flight.waiters += 1
        let task = flight.task
        defer { if bodies[flightKey] === flight { bodies[flightKey] = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { Task { await self.leaveBody(flightKey) } }
    }

    /// 一次下载尝试：地址 + 完整 headers + 尝试前退避。
    private struct CoverAttempt {
        var url: String
        var headers: [String: String]
        var delay: TimeInterval = 0
    }

    /// 合并 headers（大小写不敏感、调用方优先）并补默认值：
    /// Accept 只列 iOS16 ImageIO 能解的格式——UA 声称新版 Safari 时，
    /// 不少 CDN 按 Accept: */* 内容协商回 AVIF，iOS16 解不了就是空白封面。
    private static func requestHeaders(url: String, given: [String: String], refererMode: Int) -> [String: String] {
        var out: [String: String] = [:]
        func set(_ k: String, _ v: String) {
            if let old = out.keys.first(where: { $0.lowercased() == k.lowercased() }) { out.removeValue(forKey: old) }
            out[k] = v
        }
        for (k, v) in CoverHeaders.for(url: url) { set(k, v) }
        if CoverCrypto.kind(for: url) == .legacyXOR {
            set("Referer", HuangguoClient.frontendURL + "/")
            set("Origin", HuangguoClient.frontendURL)
        }
        for (k, v) in given where !v.isEmpty { set(k, v) }
        // refererMode: 0=按上（已知防盗链表/调用方），1=换站根 Referer，2=去掉 Referer/Origin。
        // 防盗链有两种：无 Referer 403、带错 Referer 403，两种都要能试。
        if refererMode == 1, let host = URL(string: url)?.host {
            set("Referer", "https://\(host)/")
            set("Origin", "https://\(host)")
        } else if refererMode == 2 {
            for k in out.keys.filter({ ["referer", "origin"].contains($0.lowercased()) }) { out.removeValue(forKey: k) }
        }
        if !out.keys.contains(where: { $0.lowercased() == "user-agent" }) { set("User-Agent", HuangguoClient.userAgent) }
        if !out.keys.contains(where: { $0.lowercased() == "accept" }) {
            // svg 放最后：能给位图先给位图，只有 svg 时也收（load 里光栅化）。
            set("Accept", "image/jpeg,image/png,image/webp,image/gif,image/heic,image/heif,image/bmp,image/tiff,image/svg+xml")
        }
        if !out.keys.contains(where: { $0.lowercased() == "accept-language" }) {
            set("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
        }
        return out
    }

    /// 200 但不是能显示的图：验证页 HTML、iOS16 解不了的 AVIF、1x1 追踪像素。
    /// 返回原因则换等价地址/策略重试，而不是把空白图缓存下来。
    /// SVG 不在此列：load 里光栅化（台标/logo 常见形态）。
    private static func unusableBody(_ data: Data, contentType: String, kind: CoverKind) -> String? {
        guard kind == .plain else { return nil } // 加密封面密文本就不是图片魔数
        let type = contentType.lowercased()
        if type.contains("image/svg") || isSVG(data) { return nil }
        if type.contains("text/html") || type.contains("application/xhtml") { return "cover html" }
        let head = [UInt8](data.prefix(64))
        let text = String(decoding: head, as: UTF8.self).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<!doctype") || text.hasPrefix("<html") || text.hasPrefix("<?xml") {
            return "cover html"
        }
        // AVIF: ftyp 品牌 avif/avis，ImageIO 解码 iOS17+ 才有，iOS16 换 .jpg 兄弟文件。
        if head.count >= 12, Array(head[4..<8]) == Array("ftyp".utf8),
           ["avif", "avis"].contains(String(decoding: head[8..<12], as: UTF8.self)) {
            if #available(iOS 17.0, *) { return nil }
            return "cover avif"
        }
        // 1x1/2x2 占位像素（GIF/PNG 头可直接读尺寸）：显示出来就是空白。
        if head.count >= 10, Array(head[0..<4]) == Array("GIF8".utf8) {
            let w = Int(head[6]) | Int(head[7]) << 8, h = Int(head[8]) | Int(head[9]) << 8
            if w <= 2 && h <= 2 { return "cover placeholder pixel" }
        }
        if head.count >= 24, Array(head[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            func be32(_ i: Int) -> Int { head[i..<i + 4].reduce(0) { ($0 << 8) | Int($1) } }
            if be32(16) <= 2 && be32(20) <= 2 { return "cover placeholder pixel" }
        }
        return nil
    }

    /// 下载封面：首选失败后有界重试——防盗链换 Referer 策略、瞬时错误退避
    /// （0.4s/1.2s，最多 2 次）、http↔https 与 .avif→.jpg 等等价地址。
    /// 总尝试 ≤6 次；永久性 4xx（400/405/410 等）不无谓重试变体之外的策略。
    private static func download(url: String, headers: [String: String], session: URLSession) async throws -> Data {
        guard let normalized = CoverURL.normalize(url), let first = URL(string: normalized),
              first.scheme == "http" || first.scheme == "https" else {
            throw ProviderError.invalid("empty cover")
        }
        // 已知同对象 https 可达的 CDN 首选直接升级（原有行为），其余 http 原样首试、
        // 失败再走 variants 升级，避免 http-only 主机被盲目升级打死。
        var primary = normalized
        if first.scheme == "http", let h = first.host?.lowercased(),
           ["fqnovelpic.com", "douyinpic.com", "byteimg.com"].contains(where: { h == $0 || h.hasSuffix("." + $0) }) {
            primary = "https://" + normalized.dropFirst(7)
        }
        var queue: [CoverAttempt] = [CoverAttempt(url: primary, headers: requestHeaders(url: primary, given: headers, refererMode: 0))]
        var variants = CoverURL.variants(of: primary)
        var refererAlternated = false
        var transientRetries = 0
        var attempts = 0
        var lastError: Error = ProviderError.upstream("cover download")
        while !queue.isEmpty, attempts < 6 {
            let attempt = queue.removeFirst()
            attempts += 1
            if attempt.delay > 0 {
                try await Task.sleep(nanoseconds: UInt64(attempt.delay * 1_000_000_000))
            }
            try Task.checkCancellation()
            guard let u = URL(string: attempt.url) else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = 20
            for (k, v) in attempt.headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, resp) = try await session.data(for: req)
                let http = resp as? HTTPURLResponse
                let code = http?.statusCode ?? 0
                if (200..<300).contains(code), !data.isEmpty {
                    if data.count > 30 << 20 { lastError = ProviderError.invalid("cover too large"); break }
                    let kind = CoverCrypto.kind(for: attempt.url)
                    if let why = unusableBody(data, contentType: http?.value(forHTTPHeaderField: "Content-Type") ?? "", kind: kind) {
                        lastError = ProviderError.upstream(why)
                        // 验证页/防盗链页：先换 Referer 策略，再换等价地址。
                        if why.contains("html"), !refererAlternated, attempt.url == primary {
                            refererAlternated = true
                            let mode = attempt.headers.keys.contains { $0.lowercased() == "referer" } ? 2 : 1
                            queue.insert(CoverAttempt(url: primary, headers: requestHeaders(url: primary, given: headers, refererMode: mode)), at: 0)
                        } else if !variants.isEmpty {
                            let v = variants.removeFirst()
                            queue.insert(CoverAttempt(url: v, headers: requestHeaders(url: v, given: headers, refererMode: 0)), at: 0)
                        }
                        continue
                    }
                    return try CoverCrypto.decrypt(data, kind: kind)
                }
                lastError = ProviderError.upstream(data.isEmpty && code == 200 ? "cover empty body" : "cover HTTP \(code)")
                if [401, 403, 404, 410].contains(code), !refererAlternated, attempt.url == primary {
                    refererAlternated = true
                    let mode = attempt.headers.keys.contains { $0.lowercased() == "referer" } ? 2 : 1
                    queue.insert(CoverAttempt(url: primary, headers: requestHeaders(url: primary, given: headers, refererMode: mode)), at: 0)
                } else if code == 408 || code == 429 || code >= 500, transientRetries < 2 {
                    transientRetries += 1
                    var retry = attempt
                    retry.delay = transientRetries == 1 ? 0.4 : 1.2
                    if code == 429, let after = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) {
                        retry.delay = min(max(after, 0.4), 3)
                    }
                    queue.insert(retry, at: 0)
                } else if !variants.isEmpty, [401, 403, 404, 410, 408, 429].contains(code) || code >= 500 || code == 200 {
                    let v = variants.removeFirst()
                    queue.insert(CoverAttempt(url: v, headers: requestHeaders(url: v, given: headers, refererMode: 0)), at: 0)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let e as URLError where e.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
                // 网络瞬时错误（超时/断连/TLS）：退避重试一次，再换 scheme 等价地址。
                if transientRetries < 2 {
                    transientRetries += 1
                    var retry = attempt
                    retry.delay = transientRetries == 1 ? 0.4 : 1.2
                    queue.insert(retry, at: 0)
                } else if !variants.isEmpty {
                    let v = variants.removeFirst()
                    queue.insert(CoverAttempt(url: v, headers: requestHeaders(url: v, given: headers, refererMode: 0)), at: 0)
                }
            }
        }
        throw lastError
    }

    // MARK: SVG 光栅化

    /// 字节是不是 SVG 文档（允许 BOM / XML 声明 / DOCTYPE 前缀）。
    static func isSVG(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \t\r\n"))
        if head.hasPrefix("<svg") { return true }
        if head.hasPrefix("<?xml") || head.hasPrefix("<!doctype svg") {
            return head.contains("<svg")
        }
        return false
    }

    /// SVG → 位图：离屏 WKWebView 以 <img> 方式载入（SVG-as-image 不跑
    /// 脚本、不拉外部子资源，再关 JS 双保险），contain 居中、透明底，
    /// 截图即结果。并发限 2，网格整屏台标不会同时起一堆 WebView；
    /// 结果由调用方以 PNG 落盘，同一张只光栅化一次。
    private static func rasterizeSVG(_ data: Data, px: Int?) async throws -> UIImage {
        guard data.count <= 5 << 20 else { throw ProviderError.invalid("cover svg too large") }
        await CoverSVGGate.shared.acquire()
        do {
            let image = try await renderSVG(data, px: px)
            await CoverSVGGate.shared.release()
            return image
        } catch {
            await CoverSVGGate.shared.release()
            throw error
        }
    }

    @MainActor
    private static func renderSVG(_ data: Data, px: Int?) async throws -> UIImage {
        let side = CGFloat(min(max(px ?? CoverPixels.wide, 64), 1024))
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.suppressesIncrementalRendering = true
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: side, height: side),
                                configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=\(Int(side)),initial-scale=1">
        <style>html,body{margin:0;padding:0;background:transparent}img{display:block;width:100vw;height:100vh;object-fit:contain}</style>
        </head><body><img src="data:image/svg+xml;base64,\(data.base64EncodedString())"></body></html>
        """
        let waiter = CoverSVGWaiter()
        webView.navigationDelegate = waiter
        webView.loadHTMLString(html, baseURL: nil)
        try await waiter.wait(timeout: 8)
        // didFinish 后给图片解码/首帧一点时间，避免截到空白。
        try? await Task.sleep(nanoseconds: 60_000_000)
        let shot = WKSnapshotConfiguration()
        shot.rect = webView.bounds
        shot.snapshotWidth = NSNumber(value: Double(side))
        let image: UIImage = try await withCheckedThrowingContinuation { (c: CheckedContinuation<UIImage, Error>) in
            webView.takeSnapshot(with: shot) { image, error in
                if let image { c.resume(returning: image) }
                else { c.resume(throwing: error ?? ProviderError.invalid("cover svg snapshot")) }
            }
        }
        // 离屏渲染偶发截到全透明空白：判失败走重试/占位，别把空白图落盘缓存。
        guard !isBlank(image) else { throw ProviderError.upstream("cover svg blank") }
        return image
    }

    /// 缩到 32×32 抽查 alpha：全透明即空白（白色台标 alpha 非零，不误判）。
    private static func isBlank(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return true }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        return stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 0 }
    }

    // MARK: Decode (decode queue only)

    /// Downsamples an already-decoded `CGImage` directly without re-encoding to JPEG and decoding a second time.
    private static func downsample(image: UIImage, px: Int?, maxWidth: Int? = nil) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = cg.width, h = cg.height
        let full = max(w, h)
        let effectivePx: Int?
        if let px {
            effectivePx = px
        } else if let maxWidth, w > 0, h > 0 {
            if w > maxWidth {
                effectivePx = min(8192, max(maxWidth, Int((Double(full) * Double(maxWidth) / Double(w)).rounded())))
            } else if full > 8192 {
                effectivePx = 8192
            } else {
                effectivePx = nil
            }
        } else {
            effectivePx = nil
        }
        guard let limit = effectivePx, full > limit, w > 0, h > 0 else { return image }
        let scale = Double(limit) / Double(full)
        let tw = max(1, Int((Double(w) * scale).rounded()))
        let th = max(1, Int((Double(h) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let scaled = ctx.makeImage() else { return image }
        return UIImage(cgImage: scaled, scale: 1, orientation: .up)
    }

    private static func decode(file: URL, px: Int?, maxWidth: Int? = nil) throws -> UIImage {
        guard FileManager.default.fileExists(atPath: file.path), let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
            throw ProviderError.invalid("local image missing")
        }
        return try decode(source, px: px, maxWidth: maxWidth)
    }

    private static func decode(data: Data, px: Int?, maxWidth: Int? = nil) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ProviderError.invalid("cover not an image") }
        return try decode(source, px: px, maxWidth: maxWidth)
    }

    /// Bitmap with the EXIF orientation applied, decoded here and now: `UIImage(data:)` would decode lazily on the main thread.
    private static func decode(_ source: CGImageSource, px: Int?, maxWidth: Int? = nil) throws -> UIImage {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let full = max(w, h)
        // 1x1/2x2 是懒加载/追踪占位像素，解出来也是一块空白：判失败走 fallback/占位图。
        if w > 0, h > 0, w <= 2, h <= 2 { throw ProviderError.invalid("cover placeholder pixel") }
        let effectivePx: Int?
        if let px {
            effectivePx = px
        } else if let maxWidth, w > 0, h > 0 {
            if w > maxWidth {
                effectivePx = min(8192, max(maxWidth, Int((Double(full) * Double(maxWidth) / Double(w)).rounded())))
            } else if full > 8192 {
                effectivePx = 8192
            } else {
                effectivePx = nil
            }
        } else {
            // 未指定尺寸也不能原图全尺寸解码（超大封面内存爆→被系统杀/空白），封顶 4096。
            effectivePx = 4096
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, full > 0 ? min(effectivePx ?? full, full) : effectivePx ?? 4096),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ProviderError.invalid("cover not an image")
        }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }

    private func cache(_ image: UIImage, _ key: NSString) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memory.setObject(image, forKey: key, cost: cost)
    }

    // MARK: Backdrops

    private static let ci = CIContext(options: [.cacheIntermediates: false])

    nonisolated func cachedBackdrop(url raw: String, fallback: String? = nil) -> UIImage? {
        for candidate in [raw, fallback ?? ""] {
            guard let url = CoverURL.normalize(candidate) else { continue }
            if let hit = memory.object(forKey: ((Self.key(url, nil) as String) + "|backdrop") as NSString) { return hit }
        }
        return nil
    }

    /// A tiny, already blurred and saturated copy for hero backgrounds. Scaling it up costs nothing per frame, unlike a
    /// live `.blur` layer that the GPU has to redo whenever anything under it moves.
    func backdrop(url raw: String, headers: [String: String] = [:]) async throws -> UIImage {
        guard let url = CoverURL.normalize(raw) else { throw ProviderError.invalid("empty cover") }
        let key = ((Self.key(url, nil) as String) + "|backdrop") as NSString
        if let hit = memory.object(forKey: key) { return hit }
        let source: UIImage
        if let hit = cachedVariant(url: url) { source = hit } else { source = try await image(url: url, headers: headers, maxPixelSize: CoverPixels.thumb) }
        let out = try await Self.offMain { () throws -> UIImage in
            guard let cg = source.cgImage else { throw ProviderError.invalid("cover not an image") }
            let k = 96 / CGFloat(max(cg.width, cg.height, 1))
            let small = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: k, y: k))
            let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 5)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.2])
                .cropped(to: small.extent)
            guard let result = Self.ci.createCGImage(soft, from: small.extent.integral) else { throw ProviderError.invalid("backdrop") }
            return UIImage(cgImage: result)
        }
        cache(out, key)
        return out
    }

    // MARK: Disk

    /// Keeps the cover folder under 300 MB: oldest files go first, once per launch, in the background.
    private func trimOnce() {
        guard !trimmed else { return }
        trimmed = true
        Task.detached(priority: .background) {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            guard let files = try? fm.contentsOfDirectory(at: Self.diskDir, includingPropertiesForKeys: Array(keys)) else { return }
            var list = files.compactMap { f -> (URL, Int, Date)? in
                guard let v = try? f.resourceValues(forKeys: keys) else { return nil }
                return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
            }
            var total = list.reduce(0) { $0 + $1.1 }
            guard total > 300 << 20 else { return }
            list.sort { $0.2 < $1.2 }
            for (f, size, _) in list where total > 240 << 20 { try? fm.removeItem(at: f); total -= size }
        }
    }

    /// 列表/网格预取下一屏封面：走同一 flight 合并与缓存，重复调用不重复下载。
    /// 上限 24 张，避免预取把正在显示的图挤出解码队列。
    nonisolated func prefetch(urls: [String], maxPixelSize: Int = CoverPixels.poster, direct: Bool = false) {
        var seen = Set<String>()
        for raw in urls.prefix(24) {
            guard let url = CoverURL.normalize(raw), seen.insert(url).inserted else { continue }
            if cachedImage(url: url, maxPixelSize: maxPixelSize) != nil { continue }
            Task(priority: .utility) { _ = try? await self.image(url: url, maxPixelSize: maxPixelSize, direct: direct) }
        }
    }

    /// 磁盘封面缓存大小（缓存管理页分项列大小用）。
    nonisolated static func diskBytes() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: Self.diskDir)
        try? FileManager.default.createDirectory(at: Self.diskDir, withIntermediateDirectories: true)
    }
}

#if DEBUG
/// `fixture://RRGGBB`: deterministic artwork (gradient + shapes) so glass, scrims and crops can be judged without real images.
enum CoverFixture {
    static func art(_ url: String) -> UIImage? {
        let hex = url.dropFirst("fixture://".count).prefix(6)
        guard let v = UInt32(hex, radix: 16) else { return nil }
        func c(_ k: CGFloat) -> UIColor {
            UIColor(red: min(1, CGFloat(v >> 16 & 0xff) / 255 * k), green: min(1, CGFloat(v >> 8 & 0xff) / 255 * k), blue: min(1, CGFloat(v & 0xff) / 255 * k), alpha: 1)
        }
        let portrait = url.hasSuffix("/p")
        let size = portrait ? CGSize(width: 360, height: 480) : CGSize(width: 480, height: 270)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            let g = CGGradient(colorsSpace: nil, colors: [c(1.25).cgColor, c(0.45).cgColor] as CFArray, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            for i in 0..<5 {
                let d = size.width * (0.55 - CGFloat(i) * 0.09), x = size.width * (0.12 + CGFloat((i * 37) % 70) / 100), y = size.height * (0.10 + CGFloat((i * 53) % 75) / 100)
                (i % 2 == 0 ? c(1.6) : c(0.3)).withAlphaComponent(0.35).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
            }
        }
    }
}
#endif

enum CoverPhase { case loading, failed }

/// Cached, downsampled remote image filling its frame, over a placeholder for "not here yet" / "failed".
struct CoverImage<Placeholder: View>: View {
    let url: String
    var headers: [String: String] = [:]
    var corner: CGFloat = 0
    /// Longest side to decode to (px). `nil`: bucketed from the measured size.
    var maxPixelSize: Int? = nil
    /// Tried when `url` is empty or fails (e.g. detail-page cover dead → list-card cover).
    var fallback: String? = nil
    /// When set, the cover is one accessibility element with this id and value loaded / failed / loading.
    var a11yID: String? = nil
    /// 直连去代理传输（音乐 CDN）；缓存仍全站共用。
    var direct: Bool = false
    /// 占位实底（防空白透底）；氛围背景等明确不要占位的调用方关掉。
    var placeholderFill: Bool = true
    /// fill 裁剪铺满（海报默认）；fit 完整显示不裁（台标/logo 用）。
    var contentMode: ContentMode = .fill
    let placeholder: (CoverPhase) -> Placeholder
    @State private var image: UIImage?
    /// image 属于哪个 url|fallback：cell 复用/hero 切页 url 变了旧图不上屏（串图）。
    @State private var imageKey = ""
    @State private var failed = false
    @State private var measured: Int?
    @Environment(\.displayScale) private var scale

    init(url: String, headers: [String: String] = [:], corner: CGFloat = 0, maxPixelSize: Int? = nil, fallback: String? = nil, a11yID: String? = nil, direct: Bool = false, placeholderFill: Bool = true, contentMode: ContentMode = .fill,
         @ViewBuilder placeholder: @escaping (CoverPhase) -> Placeholder) {
        self.url = url
        self.headers = headers
        self.corner = corner
        self.maxPixelSize = maxPixelSize
        self.fallback = fallback
        self.a11yID = a11yID
        self.direct = direct
        self.placeholderFill = placeholderFill
        self.contentMode = contentMode
        self.placeholder = placeholder
        let store = CoverStore.shared
        _image = State(initialValue: store.cachedImage(url: url, fallback: fallback, maxPixelSize: maxPixelSize) ?? store.cachedVariant(url: url, fallback: fallback))
        _imageKey = State(initialValue: url + "|" + (fallback ?? ""))
    }

    private var want: Int? { maxPixelSize ?? measured }
    private var currentKey: String { url + "|" + (fallback ?? "") }
    private var displayImage: UIImage? { imageKey == currentKey ? image : nil }

    var body: some View {
        // No GeometryReader here: this is the most frequent view in scrolling cells.
        Color.clear
            .overlay {
                if let image = displayImage {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode).transition(.opacity)
                } else {
                    // 占位恒有实底：调用方给 Color.clear 时也不空白透底。
                    ZStack {
                        if placeholderFill { STVTheme.elevated(opacity: 1) }
                        placeholder(failed ? .failed : .loading)
                    }
                }
            }
            .modifier(CoverClip(corner: corner))
            // scaledToFill overflows its frame and clipping only clips drawing; without a content shape the invisible
            // overflow kept receiving touches (1.2b4: the hero backdrop sat on top of the search bar / channel row).
            .contentShape(Rectangle())
            .modifier(CoverMeasure(active: maxPixelSize == nil) { size in
                let b = CoverPixels.bucket(max(size.width, size.height) * scale)
                // Only ever upgrade: a transition shrinking the cell must not trigger another decode.
                if b > (measured ?? 0) { measured = b }
            })
            .animation(.easeOut(duration: 0.2), value: displayImage == nil)
            .modifier(CoverA11y(id: a11yID, state: displayImage != nil ? "loaded" : failed ? "failed" : "loading"))
            .task(id: "\(url)|\(fallback ?? "")|\(want ?? 0)") { await load() }
    }

    private func load() async {
        guard let want else { return }
        if failed { failed = false }
        if let hit = CoverStore.shared.cachedImage(url: url, fallback: fallback, maxPixelSize: want) {
            if image !== hit { image = hit }
            imageKey = currentKey
            return
        }
        // The cell may have been reused for another series: never keep the previous artwork.
        let variant = CoverStore.shared.cachedVariant(url: url, fallback: fallback)
        if image !== variant { image = variant }
        imageKey = currentKey
        // 有限次退避重试（共 3 轮，间隔 0.6s/1.8s）：瞬时网络/CDN 抖动自愈，
        // 不再一次失败就永久占位。下载层内部已有变体/退避，这里兜插件图与
        // 解码失败等整链路重试；参数/未授权类错误不重试（见 CoverURL.isRetryable）。
        // 视图消失时 .task 取消，退避 sleep 随之取消，不留后台请求。
        let candidates = [url, fallback ?? ""].compactMap { CoverURL.normalize($0) }
        var unique: [String] = []
        for u in candidates where !unique.contains(u) { unique.append(u) }
        guard !unique.isEmpty else { if image == nil { failed = true }; return }
        for round in 0..<3 {
            if round > 0 {
                do { try await Task.sleep(nanoseconds: round == 1 ? 600_000_000 : 1_800_000_000) }
                catch { return }
            }
            var retryable = false
            for u in unique {
                do {
                    let loaded = try await CoverStore.shared.image(url: u, headers: headers, maxPixelSize: want, direct: direct)
                    try Task.checkCancellation()
                    image = loaded
                    imageKey = currentKey
                    failed = false
                    #if DEBUG
                    if u != url { print("[STV] cover fallback used: \(url.prefix(80)) → \(u.prefix(80))") }
                    #endif
                    return
                } catch {
                    if Task.isCancelled { return }
                    if CoverURL.isRetryable(error) { retryable = true }
                }
            }
            if !retryable { break }
        }
        if image == nil { failed = true }
    }
}

/// SwiftUI cover that decrypts AI AES / legacy XOR when needed.
struct CoverView: View {
    let url: String
    var headers: [String: String] = [:]
    var corner: CGFloat = 14
    var maxPixelSize: Int? = nil
    var fallback: String? = nil
    var a11yID: String? = nil
    /// Set `false` for ambient backdrops so a cold load never flashes a placeholder.
    var showPlaceholder: Bool = true
    var contentMode: ContentMode = .fill

    var body: some View {
        CoverImage(url: url, headers: headers, corner: corner, maxPixelSize: maxPixelSize, fallback: fallback, a11yID: a11yID, placeholderFill: showPlaceholder, contentMode: contentMode) { phase in
            if showPlaceholder {
                // A still fill: one repeating shimmer animation per cell kept the render loop busy during every scroll.
                // 加载/失败都有实底+图标，绝不空白（失败重试耗尽后停在此占位）。
                ZStack {
                    STVTheme.elevated(opacity: 1)
                    Image(systemName: phase == .failed ? "film" : "photo")
                        .font(.stv(20)).foregroundStyle(STVTheme.tertiary)
                }
            }
        }
    }
}

/// 全站统一远程图组件（内存 NSCache + 磁盘缓存 + 解码降采样到显示尺寸，
/// 底层即 `CoverStore`/`CoverImage`，发现/网格/首页海报已在用）。
/// 新代码一律用它，不要再写 `AsyncImage`（无共享缓存、原图全分辨率解码、
/// 滚动复用时重复下载）或自建 NSCache。
///
/// ```swift
/// // 头像/网格封面：maxPixelSize 按显示尺寸给档位
/// SharedRemoteImage(url: avatarURL, corner: 22, maxPixelSize: CoverPixels.thumb) { _ in
///     STVTheme.elevated
/// }
/// // 列表预取：CoverStore.shared.prefetch(urls: nextPageCovers, maxPixelSize: CoverPixels.poster)
/// // 音乐等直连去代理源：CoverStore.shared.image(url:direct:) 传 direct: true，
/// // 缓存仍是这一份（YMCoverImage 即此路）。
/// ```
/// 注意：`url` 为空/nil 时只画 placeholder；默认 scaledToFill 裁剪到 frame，
/// 台标/logo 传 contentMode: .fit 完整显示。
struct SharedRemoteImage<Placeholder: View>: View {
    let url: String?
    var headers: [String: String] = [:]
    var corner: CGFloat = 0
    /// 长边解码上限（px）；nil 时按实测显示尺寸自动分档（CoverPixels.ladder）。
    var maxPixelSize: Int? = nil
    var fallback: String? = nil
    var contentMode: ContentMode = .fill
    let placeholder: (CoverPhase) -> Placeholder

    init(url: String?, headers: [String: String] = [:], corner: CGFloat = 0,
         maxPixelSize: Int? = nil, fallback: String? = nil, contentMode: ContentMode = .fill,
         @ViewBuilder placeholder: @escaping (CoverPhase) -> Placeholder) {
        self.url = url
        self.headers = headers
        self.corner = corner
        self.maxPixelSize = maxPixelSize
        self.fallback = fallback
        self.contentMode = contentMode
        self.placeholder = placeholder
    }

    var body: some View {
        if CoverURL.normalize(url) != nil || CoverURL.normalize(fallback) != nil {
            CoverImage(url: url ?? "", headers: headers, corner: corner,
                       maxPixelSize: maxPixelSize, fallback: fallback,
                       contentMode: contentMode, placeholder: placeholder)
        } else {
            // 空/相对/占位图 URL：直接失败占位（实底+调用方占位），不空白、不发请求。
            ZStack {
                STVTheme.elevated(opacity: 1)
                placeholder(.failed)
            }
            .modifier(CoverClip(corner: corner))
        }
    }
}

private struct CoverClip: ViewModifier {
    let corner: CGFloat
    func body(content: Content) -> some View {
        if corner > 0 { content.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)) } else { content.clipped() }
    }
}

private struct CoverMeasure: ViewModifier {
    let active: Bool
    let action: (CGSize) -> Void
    func body(content: Content) -> some View {
        if active { content.compatOnSize(action: action) } else { content }
    }
}

private struct CoverA11y: ViewModifier {
    let id: String?
    let state: String
    func body(content: Content) -> some View {
        if let id { content.accessibilityElement(children: .ignore).accessibilityIdentifier(id).accessibilityValue(state) }
        else { content.accessibilityHidden(true) }
    }
}

/// Blurred, saturated artwork filling its frame (hero grounds). Pre-rendered off the main thread, see `CoverStore.backdrop`.
struct CoverBackdrop: View {
    let url: String
    var fallback: String? = nil
    var headers: [String: String] = [:]
    @State private var image: UIImage?
    @State private var imageKey = ""

    init(url: String, fallback: String? = nil, headers: [String: String] = [:]) {
        self.url = url
        self.fallback = fallback
        self.headers = headers
        _image = State(initialValue: CoverStore.shared.cachedBackdrop(url: url, fallback: fallback))
        _imageKey = State(initialValue: url + "|" + (fallback ?? ""))
    }

    var body: some View {
        Color.clear
            .overlay {
                // url 变了旧 backdrop 不残留（新图失败时宁可空底也不串图）。
                if let image, imageKey == url + "|" + (fallback ?? "") {
                    Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                }
            }
            .clipped()
            .animation(.easeInOut(duration: 0.4), value: image.map(ObjectIdentifier.init))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: url + "|" + (fallback ?? "")) {
                for u in [url, fallback ?? ""] where !u.isEmpty {
                    if let b = try? await CoverStore.shared.backdrop(url: u, headers: headers) {
                        if !Task.isCancelled { image = b; imageKey = url + "|" + (fallback ?? "") }
                        return
                    }
                    if Task.isCancelled { return }
                }
            }
    }
}

/// Skeleton block. Opacity pulse only (no moving gradient, no mask): composited without re-rendering.
/// 大块骨架（hero/筛选面板/行卡）必须 `structured: true` 带内部结构线
/// （标题行/副行/按钮位），禁止只给高度整宽一块假装加载（收敛批4）；
/// 小块（封面/文字行本身）不带线，结构由组合方画。
struct ShimmerBlock: View {
    var corner: CGFloat = 12
    var structured: Bool = false
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            // 骨架恒近实底：elevated 随卡片透明度派生，背景开启+低透明度时骨架会透成空框。
            .fill(STVTheme.elevated(opacity: 1))
            .overlay {
                if structured { structureLines }
            }
            .opacity(dim ? 0.55 : 0.95)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }

    /// 内部结构线：左上标题粗线 + 两行副线 + 左下按钮位，
    /// 与真实卡的文字区同位置，加载完成不跳版。
    private var structureLines: some View {
        GeometryReader { geo in
            let w = geo.size.width
            VStack(alignment: .leading, spacing: 8) {
                line(width: min(w * 0.42, 220), height: 16)
                line(width: min(w * 0.62, 320), height: 11)
                line(width: min(w * 0.50, 260), height: 11)
                Spacer(minLength: 0)
                Capsule().fill(STVTheme.tertiary.opacity(0.35))
                    .frame(width: 108, height: 32)
            }
            .padding(16)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private func line(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(STVTheme.tertiary.opacity(0.35))
            .frame(width: max(24, width), height: height)
    }
}

/// Extra request headers some cover CDNs need (hotlink protection). Filled from live probes.
enum CoverHeaders {
    /// Host suffix → Referer. Live probe 2026-11: pix-cdn77.phncdn.com answers 403 without the
    /// pornhub Referer (pix-fl / ei don't care); the others are hotlink-protected CDNs where sending
    /// the site's own Referer is what a browser does anyway.
    static let referers: [(String, String)] = [
        ("phncdn.com", "https://www.pornhub.com/"),
        ("xvideos-cdn.com", "https://www.xvideos.com/"),
        ("xnxx-cdn.com", "https://www.xnxx.com/"),
        ("hembed.com", "https://hanime1.me/"),
        ("jable.tv", "https://jable.tv/"),
        ("mrstcdn.store", "https://missav.ws/"),
        ("fourhoi.com", "https://missav.ws/"),
        ("supjav.com", "https://supjav.com/"),
        ("eporner.com", "https://www.eporner.com/"),
        ("ypncdn.com", "https://www.youporn.com/"),
        ("rdtcdn.com", "https://www.redtube.com/"),
        ("hqporner.com", "https://hqporner.com/"),
        // 经典防盗链图片 CDN（无本站 Referer 直接 403）：插件/书源/漫画封面常来自这些站。
        ("doubanio.com", "https://movie.douban.com/"),
        ("hdslb.com", "https://www.bilibili.com/"),
        ("sinaimg.cn", "https://weibo.com/"),
        ("zhimg.com", "https://www.zhihu.com/"),
        ("dmm.co.jp", "https://www.dmm.co.jp/"),
        ("music.126.net", "https://music.163.com/"),
        ("gtimg.cn", "https://y.qq.com/"),
        ("qpic.cn", "https://y.qq.com/"),
        ("xmcdn.com", "https://www.ximalaya.com/"),
        ("ytimg.com", "https://www.youtube.com/"),
        ("twimg.com", "https://x.com/"),
    ]
    static func `for`(url: String) -> [String: String] {
        guard let h = URL(string: CoverURL.normalize(url) ?? url)?.host?.lowercased() else { return [:] }
        for (suffix, ref) in referers where h == suffix || h.hasSuffix("." + suffix) { return ["Referer": ref] }
        return [:]
    }
}

/// Which cover the detail hero shows: the detail page's own cover, else the list card's.
enum DetailCover {
    static func pick(detail: String, list: String) -> String {
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return d.isEmpty ? list : d
    }
}
