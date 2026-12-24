import CryptoKit
import Foundation

/// 本地 store 的安全解码：区分「没有数据」和「数据坏了/结构不兼容」。
///
/// 旧写法普遍是 `decode(...) ?? []`：只要一条记录字段变了，整个收藏/书架/插件
/// 列表就会在内存里变空，下一次 save 又把空数组写回，原始数据永久丢失。
/// 这里失败时先把原始字节隔离到 Application Support/StoreQuarantine（同内容
/// 只存一份，自动修剪），数组/字典再逐条抢救能解的条目。调用方在 reload 时
/// 若抢救结果为空且内存里还有数据，应保留内存数据而不是替换成空。
enum SafeStoreCodec {
    /// 普通解码；失败隔离原始数据后返回 nil（缺失数据也返回 nil，不隔离）。
    static func decode<T: Decodable>(_ type: T.Type, from data: Data?, label: String,
                                     configureDecoder: ((JSONDecoder) -> Void)? = nil) -> T? {
        guard let data, !data.isEmpty else { return nil }
        let decoder = JSONDecoder(); configureDecoder?(decoder)
        if let value = try? decoder.decode(type, from: data) { return value }
        quarantine(data, label: label)
        return nil
    }

    static func decode<T: Decodable>(_ type: T.Type, defaultsKey: String,
                                     defaults: UserDefaults = .standard) -> T? {
        decode(type, from: defaults.data(forKey: defaultsKey), label: defaultsKey)
    }

    /// 数组解码：整表失败时逐条抢救，坏条目丢弃、好条目保留。
    /// 返回 nil 表示没有数据；返回 [] 表示有数据但一条都没抢救出来
    /// （原始字节已隔离，reload 的调用方应保留内存旧值）。
    static func decodeArray<Element: Decodable>(_ element: Element.Type, from data: Data?,
                                                label: String,
                                                configureDecoder: ((JSONDecoder) -> Void)? = nil) -> [Element]? {
        guard let data, !data.isEmpty else { return nil }
        let decoder = JSONDecoder(); configureDecoder?(decoder)
        if let value = try? decoder.decode([Element].self, from: data) { return value }
        quarantine(data, label: label)
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let rows = raw as? [Any] else { return [] }
        return rows.compactMap { row in decodeFragment(Element.self, row: row, decoder: decoder) }
    }

    static func decodeArray<Element: Decodable>(_ element: Element.Type, defaultsKey: String,
                                                defaults: UserDefaults = .standard) -> [Element]? {
        decodeArray(element, from: defaults.data(forKey: defaultsKey), label: defaultsKey)
    }

    /// 字典解码：整表失败时逐值抢救。
    static func decodeDictionary<Value: Decodable>(_ value: Value.Type, from data: Data?,
                                                   label: String,
                                                   configureDecoder: ((JSONDecoder) -> Void)? = nil) -> [String: Value]? {
        guard let data, !data.isEmpty else { return nil }
        let decoder = JSONDecoder(); configureDecoder?(decoder)
        if let decoded = try? decoder.decode([String: Value].self, from: data) { return decoded }
        quarantine(data, label: label)
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let rows = raw as? [String: Any] else { return [:] }
        var out: [String: Value] = [:]
        for (key, row) in rows {
            guard let decoded = decodeFragment(Value.self, row: row, decoder: decoder) else { continue }
            out[key] = decoded
        }
        return out
    }

    static func decodeDictionary<Value: Decodable>(_ value: Value.Type, defaultsKey: String,
                                                   defaults: UserDefaults = .standard) -> [String: Value]? {
        decodeDictionary(value, from: defaults.data(forKey: defaultsKey), label: defaultsKey)
    }

    /// 单条抢救：标量条目（字符串数组等）不能直接 JSONSerialization，
    /// 包一层数组再解。
    private static func decodeFragment<T: Decodable>(_ type: T.Type, row: Any,
                                                     decoder: JSONDecoder) -> T? {
        if row is [Any] || row is [String: Any] {
            guard let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            return try? decoder.decode(type, from: data)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: [row]),
              let wrapped = try? decoder.decode([T].self, from: data) else { return nil }
        return wrapped.first
    }

    /// reload 专用：键被同步删除（无数据）或合法存了空集合时返回空；
    /// 数据存在但一条都抢救不出来、且内存里还有旧值时返回 nil，
    /// 调用方据此保留内存旧值，不让坏数据把界面和下一次落盘一起清空。
    static func reloadArray<Element: Decodable>(_ element: Element.Type, defaultsKey: String,
                                                current: [Element],
                                                defaults: UserDefaults = .standard) -> [Element]? {
        guard let data = defaults.data(forKey: defaultsKey), !data.isEmpty else { return [] }
        let decoded = decodeArray(element, from: data, label: defaultsKey) ?? []
        if decoded.isEmpty, !current.isEmpty, rawCollectionCount(data) > 0 { return nil }
        return decoded
    }

    static func reloadDictionary<Value: Decodable>(_ value: Value.Type, defaultsKey: String,
                                                   current: [String: Value],
                                                   defaults: UserDefaults = .standard) -> [String: Value]? {
        guard let data = defaults.data(forKey: defaultsKey), !data.isEmpty else { return [:] }
        let decoded = decodeDictionary(value, from: data, label: defaultsKey) ?? [:]
        if decoded.isEmpty, !current.isEmpty, rawCollectionCount(data) > 0 { return nil }
        return decoded
    }

    private static func rawCollectionCount(_ data: Data) -> Int {
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { return 1 }
        if let rows = raw as? [Any] { return rows.count }
        if let rows = raw as? [String: Any] { return rows.count }
        return 1
    }

    // MARK: - 隔离区

    static var quarantineDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("StoreQuarantine", isDirectory: true)
    }

    private static let lock = NSLock()
    private static var quarantinedHashes: Set<String> = []

    /// 把解不出来的原始字节存一份。文件名带内容哈希，同一份坏数据反复
    /// reload 也只占一份；总量超限时删最旧的。
    static func quarantine(_ data: Data, label: String) {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let stamp = "\(label)-\(digest.prefix(16))"
        lock.lock()
        let already = quarantinedHashes.contains(stamp)
        if !already { quarantinedHashes.insert(stamp) }
        lock.unlock()
        guard !already else { return }

        let fm = FileManager.default
        let dir = quarantineDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeLabel = label.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_",
                                                   options: .regularExpression)
        let name = "\(safeLabel)-\(digest.prefix(16)).json"
        let url = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
        }
        pruneQuarantine()
    }

    private static func pruneQuarantine(maxFiles: Int = 24, maxBytes: Int64 = 32 * 1024 * 1024) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: quarantineDirectory,
                                                     includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard entries.count > maxFiles || total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where entries.count > maxFiles || total > maxBytes {
            try? fm.removeItem(at: entry.url)
            total -= entry.size
            entries.removeAll { $0.url == entry.url }
        }
    }
}
