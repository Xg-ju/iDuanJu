import Foundation
import CryptoKit
import CommonCrypto
import Security

extension MusicProviderHub {
    // MARK: - Direct Personal NAS Connectors (Navidrome / Emby / 飞牛音乐 fnOS, Zero Core)

    func fetchNASTracks(config: MusicNASConfig) async -> [MusicTrack] {
        switch config.kind {
        case .navidrome: return await fetchNavidromeTracks(config: config, query: nil)
        case .emby: return await fetchEmbyTracks(config: config, query: nil)
        case .fnos: return await fetchFnosTracks(config: config, query: nil)
        default: return []
        }
    }

    func searchNAS(config: MusicNASConfig, query: String) async -> [MusicTrack] {
        switch config.kind {
        case .navidrome: return await fetchNavidromeTracks(config: config, query: query)
        case .emby: return await fetchEmbyTracks(config: config, query: query)
        case .fnos: return await fetchFnosTracks(config: config, query: query)
        default: return []
        }
    }

    static let nasPageSize = 200
    static let nasMaxTracks = 10_000

    func fetchNavidromeTracks(config: MusicNASConfig, query: String?) async -> [MusicTrack] {
        let base = config.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty, !config.username.isEmpty else { return [] }
        let salt = String(UUID().uuidString.prefix(8))
        let md5Input = Data((config.password + salt).utf8)
        let token = Insecure.MD5.hash(data: md5Input).map { String(format: "%02x", $0) }.joined()
        let authQ = "u=\(Self.urlEnc(config.username))&t=\(token)&s=\(salt)&v=1.16.1&c=iduanju&f=json"

        func parseSongs(_ rawSongs: [[String: Any]]) -> [MusicTrack] {
            rawSongs.compactMap { s in
                guard let id = s["id"] as? String, let title = s["title"] as? String else { return nil }
                let artist = s["artist"] as? String ?? "未知歌手"
                let album = s["album"] as? String ?? ""
                let dur = Double(s["duration"] as? Int ?? 210)
                let suffix = (s["suffix"] as? String ?? "FLAC").uppercased()
                let br = s["bitRate"] as? Int ?? 0
                let coverId = s["coverArt"] as? String ?? id
                let coverURL = "\(base)/rest/getCoverArt.view?\(authQ)&id=\(Self.urlEnc(coverId))&size=500"
                let streamURL = "\(base)/rest/stream.view?\(authQ)&id=\(Self.urlEnc(id))&format=raw"
                return MusicTrack(
                    id: "navidrome:\(id)",
                    source: .navidrome,
                    sourceId: id,
                    title: title,
                    artist: artist,
                    album: album,
                    coverURL: coverURL,
                    durationSec: max(10, dur),
                    qualityLabel: br > 0 ? "\(suffix) \(br)k" : "\(suffix) 无损",
                    entitlement: .full,
                    streamURL: streamURL,
                    streamHeaders: nil,
                    pluginId: nil,
                    extraHash: nil
                )
            }
        }

        // nil = 拉取失败（断网/非 200/解析失败/服务端 status=failed，如鉴权错误），
        // [] = 服务端确认无结果。两者必须分开：分页中途失败若把已收集的残缺结果
        // 交出去，会替换掉完整旧曲库；返回 [] 则由 MusicStore 保留旧数据。
        func fetchSubsonicSongs(_ endpoint: String) async -> [[String: Any]]? {
            guard let url = URL(string: endpoint),
                  let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let sub = root["subsonic-response"] as? [String: Any] else { return nil }
            if let status = sub["status"] as? String, status != "ok" { return nil }
            if let sr = sub["searchResult3"] as? [String: Any] {
                return sr["song"] as? [[String: Any]] ?? []
            }
            if let rs = sub["randomSongs"] as? [String: Any] {
                return rs["song"] as? [[String: Any]] ?? []
            }
            return nil
        }

        if let q = query, !q.isEmpty {
            let endpoint = "\(base)/rest/search3.view?\(authQ)&query=\(Self.urlEnc(q))&songCount=50&albumCount=0&artistCount=0"
            return parseSongs(await fetchSubsonicSongs(endpoint) ?? [])
        }

        // OpenSubsonic full-library pagination via search3 with empty query; fallback to getRandomSongs if server rejects empty query.
        var collected: [MusicTrack] = []
        var seen = Set<String>()
        var offset = 0
        while collected.count < Self.nasMaxTracks {
            let endpoint = "\(base)/rest/search3.view?\(authQ)&query=&songCount=\(Self.nasPageSize)&songOffset=\(offset)&albumCount=0&artistCount=0"
            guard let raw = await fetchSubsonicSongs(endpoint) else {
                // 中途失败：整批作废返回空，保留旧曲库；首屏就失败才走随机兜底。
                if !collected.isEmpty { return [] }
                break
            }
            if raw.isEmpty { break }
            var added = 0
            for t in parseSongs(raw) where seen.insert(t.id).inserted {
                collected.append(t)
                added += 1
            }
            offset += raw.count
            // 满页却一首新增都没有（服务端忽略 offset 反复回同一页，或整页解析不出）：
            // 结果必然残缺，作废保留旧库，而不是拿第一页冒充全库。
            if added == 0, raw.count >= Self.nasPageSize { return [] }
            if raw.count < Self.nasPageSize { break }
        }
        if !collected.isEmpty { return collected }

        let fallback = "\(base)/rest/getRandomSongs.view?\(authQ)&size=200"
        return parseSongs(await fetchSubsonicSongs(fallback) ?? [])
    }

    func fetchEmbyTracks(config: MusicNASConfig, query: String?) async -> [MusicTrack] {
        let base = config.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty else { return [] }

        var token = ""
        var uid = ""
        if !config.username.isEmpty, let authURL = URL(string: "\(base)/Users/AuthenticateByName") {
            var authReq = URLRequest(url: authURL)
            authReq.httpMethod = "POST"
            authReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authReq.setValue("Emby Client=\"iDuanJu\", Device=\"iOS\", DeviceId=\"idj-ios\", Version=\"1.6\"", forHTTPHeaderField: "X-Emby-Authorization")
            authReq.httpBody = try? JSONSerialization.data(withJSONObject: ["Username": config.username, "Pw": config.password])
            if let (aData, aResp) = try? await session.data(for: authReq),
               (aResp as? HTTPURLResponse)?.statusCode == 200,
               let aRoot = (try? JSONSerialization.jsonObject(with: aData)) as? [String: Any],
               let t = aRoot["AccessToken"] as? String, !t.isEmpty {
                token = t
                uid = (aRoot["User"] as? [String: Any])?["Id"] as? String ?? ""
            }
        }
        if token.isEmpty {
            let rawKey = config.password.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty else { return [] }
            token = rawKey
        }

        func parseItems(_ items: [[String: Any]]) -> [MusicTrack] {
            items.compactMap { it in
                guard let id = it["Id"] as? String, let name = it["Name"] as? String else { return nil }
                let artistsArr = (it["Artists"] as? [String])?.filter { !$0.isEmpty } ?? []
                let albumArtist = (it["AlbumArtist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let artists = !artistsArr.isEmpty ? artistsArr.joined(separator: " / ") : (!albumArtist.isEmpty ? albumArtist : "未知歌手")
                let album = it["Album"] as? String ?? ""
                let ticks = it["RunTimeTicks"] as? Int64 ?? 2_100_000_000
                let dur = Double(ticks) / 10_000_000.0
                var qLabel = "NAS 原流"
                if let sources = it["MediaSources"] as? [[String: Any]], let first = sources.first {
                    let container = (first["Container"] as? String ?? "").uppercased()
                    let br = (first["Bitrate"] as? Int ?? 0) / 1000
                    if !container.isEmpty && br > 0 { qLabel = "\(container) \(br)k" }
                    else if !container.isEmpty { qLabel = "\(container) 原流" }
                }
                let cover = "\(base)/Items/\(id)/Images/Primary?maxWidth=500&api_key=\(Self.urlEnc(token))"
                let stream = "\(base)/Audio/\(id)/stream?static=true&api_key=\(Self.urlEnc(token))"
                return MusicTrack(
                    id: "emby:\(id)",
                    source: .emby,
                    sourceId: id,
                    title: name,
                    artist: artists,
                    album: album,
                    coverURL: cover,
                    durationSec: max(10, dur),
                    qualityLabel: qLabel,
                    entitlement: .full,
                    streamURL: stream,
                    streamHeaders: ["X-Emby-Token": token],
                    pluginId: nil,
                    extraHash: nil
                )
            }
        }

        let pathPrefix = uid.isEmpty ? "\(base)/Items" : "\(base)/Users/\(uid)/Items"
        let encToken = Self.urlEnc(token)

        if let q = query, !q.isEmpty {
            let endpoint = "\(pathPrefix)?IncludeItemTypes=Audio&Recursive=true&Limit=50&Fields=MediaSources&SearchTerm=\(Self.urlEnc(q))&api_key=\(encToken)"
            guard let listURL = URL(string: endpoint) else { return [] }
            var listReq = URLRequest(url: listURL)
            listReq.setValue(token, forHTTPHeaderField: "X-Emby-Token")
            guard let (data, resp) = try? await session.data(for: listReq),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = root["Items"] as? [[String: Any]] else { return [] }
            return parseItems(items)
        }

        // Full-library pagination via StartIndex + Limit=200 until TotalRecordCount is reached.
        // 中途任何失败/提前空页/满页零新增都整批作废返回空（MusicStore 保留旧曲库），
        // 绝不拿残缺结果替换完整旧库；只有正常翻到末页才返回收集结果。
        var collected: [MusicTrack] = []
        var seen = Set<String>()
        var startIndex = 0
        var totalExpected = Int.max
        while collected.count < Self.nasMaxTracks && startIndex < totalExpected {
            let endpoint = "\(pathPrefix)?IncludeItemTypes=Audio&Recursive=true&SortBy=Album,ParentIndexNumber,IndexNumber,SortName&SortOrder=Ascending&StartIndex=\(startIndex)&Limit=\(Self.nasPageSize)&Fields=MediaSources&api_key=\(encToken)"
            guard let listURL = URL(string: endpoint) else { return [] }
            var listReq = URLRequest(url: listURL)
            listReq.setValue(token, forHTTPHeaderField: "X-Emby-Token")
            guard let (data, resp) = try? await session.data(for: listReq),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = root["Items"] as? [[String: Any]] else { return [] }
            if let total = root["TotalRecordCount"] as? Int, total > 0 {
                totalExpected = min(total, Self.nasMaxTracks)
            }
            if items.isEmpty {
                // 首屏空 = 曲库真为空（返回空保留旧库）；已收集却未达总数就空 = 残缺，作废。
                return collected.isEmpty || startIndex >= totalExpected ? collected : []
            }
            var added = 0
            for t in parseItems(items) where seen.insert(t.id).inserted {
                collected.append(t)
                added += 1
            }
            startIndex += items.count
            if added == 0, items.count >= Self.nasPageSize { return [] }
            if items.count < Self.nasPageSize && totalExpected == Int.max { break }
        }
        return collected
    }

    func fetchFnosTracks(config: MusicNASConfig, query: String?) async -> [MusicTrack] {
        let base = config.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty, let loginURL = URL(string: "\(base)/music/api/v1/user/password-login") else { return [] }
        let pwHash = SHA256.hash(data: Data(config.password.utf8)).map { String(format: "%02x", $0) }.joined()
        var loginReq = URLRequest(url: loginURL)
        loginReq.httpMethod = "POST"
        loginReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginReq.setValue("v1", forHTTPHeaderField: "X-Music-API")
        loginReq.httpBody = try? JSONSerialization.data(withJSONObject: [
            "username": config.username,
            "password": pwHash,
            "deviceId": "iduanju0000000000000000000000001"
        ])
        guard let (lData, lResp) = try? await session.data(for: loginReq),
              (lResp as? HTTPURLResponse)?.statusCode == 200,
              let lRoot = (try? JSONSerialization.jsonObject(with: lData)) as? [String: Any],
              let token = (lRoot["data"] as? [String: Any])?["userToken"] as? String else { return [] }

        func parseFnos(_ list: [[String: Any]]) -> [MusicTrack] {
            list.compactMap { it in
                guard let guid = it["guid"] as? String, let title = it["title"] as? String else { return nil }
                let artist = (it["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? (it["artist"] as? String ?? "未知歌手")
                let album = it["albumTitle"] as? String ?? ""
                let dur = Double(it["duration"] as? Int ?? 210)
                let coverId = it["coverId"] as? String ?? ""
                let cover = coverId.isEmpty ? "" : "\(base)/music/api/v1/static/cover?coverId=\(Self.urlEnc(coverId))&size=500"
                let stream = "\(base)/music/api/v1/track/stream?guid=\(Self.urlEnc(guid))"
                return MusicTrack(
                    id: "fnos:\(guid)",
                    source: .fnos,
                    sourceId: guid,
                    title: title,
                    artist: artist,
                    album: album,
                    coverURL: cover,
                    durationSec: max(10, dur),
                    qualityLabel: "飞牛无损",
                    entitlement: .full,
                    streamURL: stream,
                    streamHeaders: ["Cookie": "music-token=\(token)", "X-Music-API": "v1"],
                    pluginId: nil,
                    extraHash: nil
                )
            }
        }

        if let q = query, !q.isEmpty {
            guard let url = URL(string: "\(base)/music/api/v1/search/track?q=\(Self.urlEnc(q))&page=1&pageSize=50") else { return [] }
            var req = URLRequest(url: url)
            req.setValue("music-token=\(token)", forHTTPHeaderField: "Cookie")
            req.setValue("v1", forHTTPHeaderField: "X-Music-API")
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let d = root["data"] as? [String: Any],
                  let list = (d["list"] as? [[String: Any]]) ?? (d["tracks"] as? [[String: Any]]) else { return [] }
            return parseFnos(list)
        }

        // 同 Emby：中途失败/提前空页/满页零新增整批作废返回空，保留旧曲库，
        // 不拿残缺结果替换；正常翻到末页（短页/达总数/总数未知时空页）才返回。
        var collected: [MusicTrack] = []
        var seen = Set<String>()
        var page = 1
        while collected.count < Self.nasMaxTracks {
            guard let url = URL(string: "\(base)/music/api/v1/track/list?page=\(page)&pageSize=\(Self.nasPageSize)") else { return [] }
            var req = URLRequest(url: url)
            req.setValue("music-token=\(token)", forHTTPHeaderField: "Cookie")
            req.setValue("v1", forHTTPHeaderField: "X-Music-API")
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let d = root["data"] as? [String: Any],
                  let list = (d["list"] as? [[String: Any]]) ?? (d["tracks"] as? [[String: Any]]) else { return [] }
            let total = (d["total"] as? Int) ?? (d["totalCount"] as? Int) ?? 0
            if list.isEmpty {
                if collected.isEmpty { return [] }
                return total > 0 && collected.count < total ? [] : collected
            }
            var added = 0
            for t in parseFnos(list) where seen.insert(t.id).inserted {
                collected.append(t)
                added += 1
            }
            if added == 0, list.count >= Self.nasPageSize { return [] }
            if list.count < Self.nasPageSize || (total > 0 && collected.count >= total) { break }
            page += 1
        }
        return collected
    }

}
