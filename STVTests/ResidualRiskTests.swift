import CryptoKit
import XCTest
@testable import STV

/// 1.0.80 后残余风险：插件签名/哈希真校验、store 解码抢救、备份凭据排除。
final class ResidualRiskTests: XCTestCase {

    // MARK: 插件签名

    private func signedManifest(source: Data, key: Curve25519.Signing.PrivateKey,
                                version: String = "1.0.0") throws -> PluginManifest {
        let hash = PluginManifest.fileHash(source)
        let payload = PluginManifest.signingPayload(id: "com.test.signed", version: version,
                                                    fileHashes: ["main.js": hash])
        let signature = try key.signature(for: payload)
        var manifest = PluginTests.manifest(id: "com.test.signed")
        manifest.version = version
        manifest.integrity = PluginManifest.Integrity(
            files: ["main.js": hash],
            signature: PluginManifest.Signature(
                alg: "ed25519",
                publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
                value: signature.base64EncodedString()))
        return manifest
    }

    func testSignedPluginVerifiesAndPinsKey() throws {
        let source = Data(PluginTests.stub.utf8)
        let key = Curve25519.Signing.PrivateKey()
        let manifest = try signedManifest(source: source, key: key)
        let verified = try PluginSignature.verify(manifest: manifest, entryData: source,
                                                  pinnedPublicKey: nil)
        XCTAssertEqual(verified.publicKey, key.publicKey.rawRepresentation.base64EncodedString())
        XCTAssertEqual(verified.fileHashes["main.js"], PluginManifest.fileHash(source))
    }

    func testTamperedSourceFailsHashAndSignature() throws {
        let source = Data(PluginTests.stub.utf8)
        let key = Curve25519.Signing.PrivateKey()
        let manifest = try signedManifest(source: source, key: key)
        XCTAssertThrowsError(try PluginSignature.verify(
            manifest: manifest, entryData: Data("tampered".utf8), pinnedPublicKey: nil))
    }

    func testUnsignedUpdateRejectedAfterPinning() throws {
        let source = Data(PluginTests.stub.utf8)
        let key = Curve25519.Signing.PrivateKey()
        let pinned = key.publicKey.rawRepresentation.base64EncodedString()
        let unsigned = PluginTests.manifest(id: "com.test.signed")
        XCTAssertThrowsError(try PluginSignature.verify(
            manifest: unsigned, entryData: source, pinnedPublicKey: pinned))
        // 从未钉钥的插件仍可无签名安装（兼容现有生态）。
        let verified = try PluginSignature.verify(manifest: unsigned, entryData: source,
                                                  pinnedPublicKey: nil)
        XCTAssertNil(verified.publicKey)
    }

    func testDifferentKeyRejectedAfterPinning() throws {
        let source = Data(PluginTests.stub.utf8)
        let author = Curve25519.Signing.PrivateKey()
        let attacker = Curve25519.Signing.PrivateKey()
        let manifest = try signedManifest(source: source, key: attacker)
        XCTAssertThrowsError(try PluginSignature.verify(
            manifest: manifest, entryData: source,
            pinnedPublicKey: author.publicKey.rawRepresentation.base64EncodedString()))
    }

    func testMalformedSignatureRejectedCleanly() throws {
        let source = Data(PluginTests.stub.utf8)
        var manifest = PluginTests.manifest(id: "com.test.signed")
        manifest.integrity = PluginManifest.Integrity(
            files: ["main.js": PluginManifest.fileHash(source)],
            signature: PluginManifest.Signature(alg: "ed25519", publicKey: "not-base64!!", value: "x"))
        XCTAssertThrowsError(try PluginSignature.verify(
            manifest: manifest, entryData: source, pinnedPublicKey: nil))
    }

    func testShorthandHashVerified() throws {
        let source = Data(PluginTests.stub.utf8)
        var manifest = PluginTests.manifest(id: "com.test.signed")
        manifest.integrity = PluginManifest.Integrity(hash: PluginManifest.fileHash(source))
        _ = try PluginSignature.verify(manifest: manifest, entryData: source, pinnedPublicKey: nil)
        manifest.integrity = PluginManifest.Integrity(hash: "sha256-bogus")
        XCTAssertThrowsError(try PluginSignature.verify(
            manifest: manifest, entryData: source, pinnedPublicKey: nil))
    }

    func testInstalledFileTamperRefusedAtRuntime() throws {
        let source = Data(PluginTests.stub.utf8)
        let manifest = PluginTests.manifest(id: "com.test.signed")
        let rec = InstalledPlugin(manifest: manifest,
                                  fileHashes: ["main.js": PluginManifest.fileHash(source)],
                                  origin: "test")
        try PluginSignature.verifyInstalled(rec, entryData: source)
        XCTAssertThrowsError(try PluginSignature.verifyInstalled(rec, entryData: Data("evil".utf8)))
    }

    // MARK: store 解码抢救

    private struct Row: Codable, Equatable { var id: Int; var name: String }

    func testDecodeArraySalvagesGoodRows() {
        let data = Data(#"[{"id":1,"name":"a"},{"id":"bad","name":"b"},{"id":3,"name":"c"}]"#.utf8)
        let rows = SafeStoreCodec.decodeArray(Row.self, from: data, label: "test.rows")
        XCTAssertEqual(rows, [Row(id: 1, name: "a"), Row(id: 3, name: "c")])
    }

    func testDecodeDictionarySalvagesGoodValues() {
        let data = Data(#"{"a":{"id":1,"name":"a"},"b":{"id":"bad","name":"b"}}"#.utf8)
        let rows = SafeStoreCodec.decodeDictionary(Row.self, from: data, label: "test.dict")
        XCTAssertEqual(rows, ["a": Row(id: 1, name: "a")])
    }

    func testReloadKeepsMemoryWhenDataCorruptButClearsWhenLegitEmpty() {
        let defaults = UserDefaults(suiteName: "ResidualRiskTests")!
        defaults.removePersistentDomain(forName: "ResidualRiskTests")
        let current = [Row(id: 1, name: "a")]
        defaults.set(Data(#"[{"id":"bad"}]"#.utf8), forKey: "rows")
        XCTAssertNil(SafeStoreCodec.reloadArray(Row.self, defaultsKey: "rows",
                                                current: current, defaults: defaults),
                     "全坏数据 reload 应保留内存旧值")
        defaults.set(Data("[]".utf8), forKey: "rows")
        XCTAssertEqual(SafeStoreCodec.reloadArray(Row.self, defaultsKey: "rows",
                                                  current: current, defaults: defaults), [],
                       "合法空数组（同步删除）应生效")
        defaults.removeObject(forKey: "rows")
        XCTAssertEqual(SafeStoreCodec.reloadArray(Row.self, defaultsKey: "rows",
                                                  current: current, defaults: defaults), [])
    }

    // MARK: 备份凭据排除

    func testSensitiveDefaultsKeysExcluded() {
        for key in ["stv.music.nas", "stv.music.sources", "stv.legado.cookies.v1",
                    "stv.legado.state", "stv.hg.web.cookie", "stv.webdav.password",
                    "stv.foo.apiToken", "stv.foo.sessionid"] {
            XCTAssertTrue(SyncDefaultsKeys.isSensitive(key), key)
            XCTAssertFalse(AppBackup.shouldBackupDefaultsKey(key), key)
        }
        for key in ["stv.progress", "stv.music.favorites", "stv.home.sourceOrder"] {
            XCTAssertFalse(SyncDefaultsKeys.isSensitive(key), key)
        }
    }

    func testArchiveSanitizationStripsCredentials() throws {
        var archive = AppBackup.Archive(appVersion: "test")
        var portable = AppBackup.PortableData()
        portable.hongguoAccount = HongguoWebAccount.PortableAuth(
            nickname: "n", avatarUrl: nil, cookieHeader: "secret", cookies: nil,
            updatedAtMs: 1, loggedOutAtMs: 0)
        var music = AppBackup.PortableData.MusicData()
        music.nasConfigs = [AppBackup.PortableData.MusicNASItem(
            id: "nas1", kind: "navidrome", name: "NAS", serverURL: "https://nas.example",
            username: "user", password: "hunter2", enabled: true)]
        music.sources = [AppBackup.PortableData.MusicSourceItem(
            id: "s1", kind: "netease", enabled: true, customCookie: "MUSIC_U=secret",
            accountNickname: "nick")]
        portable.music = music
        portable.legadoAuth = AppBackup.PortableData.LegadoAuthData(
            states: ["https://src.example": AppBackup.PortableData.LegadoSourceAuthItem(
                loginInfo: "{\"token\":\"x\"}", loginHeader: "{\"Cookie\":\"y\"}",
                webLogin: "1", updatedAtMs: 10, loggedOutAtMs: nil)],
            cookies: [AppBackup.PortableData.PortableCookie(
                name: "c", value: "v", domain: "src.example", path: "/", secure: true)])
        portable.pluginBundles = [AppBackup.PortableData.PluginBundleItem(
            id: "com.test.signed", bundleText: "{}", storageJson: "{\"token\":\"x\"}",
            cookies: [AppBackup.PortableData.PortableCookie(
                name: "c", value: "v", domain: "x.example", path: "/", secure: true)])]
        archive.portable = portable
        archive.pluginFiles = ["com.test.signed": [
            "main.js": Data("x".utf8).base64EncodedString(),
            "cookies.plist": Data("secret".utf8).base64EncodedString(),
            "storage.json": Data("secret".utf8).base64EncodedString(),
        ]]

        let sanitized = AppBackup.sanitizedArchive(archive)
        XCTAssertNil(sanitized.portable?.hongguoAccount)
        XCTAssertEqual(sanitized.portable?.music?.nasConfigs?.first?.password, "")
        XCTAssertEqual(sanitized.portable?.music?.nasConfigs?.first?.username, "user",
                       "非敏感 NAS 配置保留")
        XCTAssertNil(sanitized.portable?.music?.sources?.first?.customCookie)
        XCTAssertEqual(sanitized.portable?.music?.sources?.first?.accountNickname, "nick")
        XCTAssertNil(sanitized.portable?.legadoAuth?.cookies)
        XCTAssertNil(sanitized.portable?.legadoAuth?.states?["https://src.example"]?.loginInfo)
        XCTAssertNil(sanitized.portable?.pluginBundles?.first?.cookies)
        XCTAssertNil(sanitized.portable?.pluginBundles?.first?.storageJson)
        XCTAssertNil(sanitized.pluginFiles["com.test.signed"]?["cookies.plist"])
        XCTAssertNil(sanitized.pluginFiles["com.test.signed"]?["storage.json"])
        XCTAssertNotNil(sanitized.pluginFiles["com.test.signed"]?["main.js"])

        // 编码再解码也不带凭据。
        let roundTrip = try AppBackup.decodeArchive(try AppBackup.encodeArchive(archive))
        XCTAssertNil(roundTrip.portable?.music?.sources?.first?.customCookie)
        XCTAssertEqual(roundTrip.portable?.music?.nasConfigs?.first?.password, "")
    }

    func testLegadoHeaderSanitization() {
        let json = #"{"User-Agent":"UA","Cookie":"session=secret","Authorization":"Bearer x"}"#
        let cleaned = AppBackup.sanitizedHeaderString(json)
        XCTAssertTrue(cleaned.contains("User-Agent"))
        XCTAssertFalse(cleaned.contains("secret"))
        XCTAssertFalse(cleaned.contains("Bearer"))
        let lines = "User-Agent: UA\nCookie: session=secret"
        let cleanedLines = AppBackup.sanitizedHeaderString(lines)
        XCTAssertTrue(cleanedLines.contains("User-Agent"))
        XCTAssertFalse(cleanedLines.contains("secret"))
    }

    func testOversizedArchiveRejected() {
        let huge = Data(repeating: 0x7B, count: (129 << 20))
        XCTAssertThrowsError(try AppBackup.decodeArchive(huge))
    }
}
