import CryptoKit
import Foundation

/// 插件完整性与作者签名校验（与 Android `PluginSignature.kt` 同一规格）：
/// - `integrity.files` / 简写 `integrity.hash` 声明的 sha256 必须与实际文件一致；
/// - `integrity.signature` 是 Ed25519，签名载荷为
///   `idj1\n<id>\n<version>\n<文件名>:<sha256-…>`（文件名排序）；
/// - 首次带签名安装钉住作者公钥（TOFU），之后更新必须同钥签名；
/// - 已钉钥的插件拒绝无签名更新；从未签名的插件仍可无签名安装/更新
///   （兼容现有生态，界面上应标明未签名），但一旦带签名就必须验过。
enum PluginSignature {
    struct Verified {
        /// 实际文件哈希（入口文件）。
        var fileHashes: [String: String]
        /// 验过的作者公钥（无签名时为 nil）。
        var publicKey: String?
    }

    /// 校验一份待安装/待恢复的插件。`pinnedPublicKey` 为本机已钉住的作者钥。
    static func verify(manifest: PluginManifest, entryData: Data,
                       pinnedPublicKey: String?) throws -> Verified {
        let actualHash = PluginManifest.fileHash(entryData)
        let fileHashes = [manifest.entry: actualHash]
        let integrity = manifest.integrity

        if let declared = integrity?.files {
            for (name, expected) in declared {
                guard name == manifest.entry else {
                    throw PluginError.integrity("integrity.files 声明了未知文件 \(name)（idj1 只有入口文件）")
                }
                guard expected == actualHash else {
                    throw PluginError.integrity("文件 \(name) 哈希不匹配，包可能被篡改或损坏")
                }
            }
        }
        if let shorthand = integrity?.hash, shorthand != actualHash {
            throw PluginError.integrity("integrity 哈希不匹配，包可能被篡改或损坏")
        }

        guard let signature = integrity?.signature else {
            if pinnedPublicKey != nil {
                throw PluginError.integrity("已安装版本带作者签名，新版本没有签名，已拒绝更新")
            }
            return Verified(fileHashes: fileHashes, publicKey: nil)
        }

        guard signature.alg == "ed25519" else {
            throw PluginError.integrity("不支持的签名算法 \(signature.alg)")
        }
        if let pinnedPublicKey, pinnedPublicKey != signature.publicKey {
            throw PluginError.integrity("签名公钥与已钉住的作者钥不一致，已拒绝更新")
        }
        guard let keyData = Data(base64Encoded: signature.publicKey), keyData.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw PluginError.integrity("签名公钥格式不对（应为 base64 的 32 字节 Ed25519 公钥）")
        }
        guard let signatureData = Data(base64Encoded: signature.value), signatureData.count == 64 else {
            throw PluginError.integrity("签名值格式不对（应为 base64 的 64 字节 Ed25519 签名）")
        }
        // 签名覆盖声明的全部文件哈希；没声明 files 时覆盖入口文件实际哈希。
        let covered = integrity?.files ?? fileHashes
        let payload = PluginManifest.signingPayload(id: manifest.id, version: manifest.version,
                                                    fileHashes: covered)
        guard key.isValidSignature(signatureData, for: payload) else {
            throw PluginError.integrity("作者签名校验失败，包可能被篡改")
        }
        return Verified(fileHashes: fileHashes, publicKey: signature.publicKey)
    }

    /// 运行时加载前复核已安装文件：与安装时钉住的哈希、manifest 声明、
    /// 作者签名/钉钥全部一致才允许执行。
    static func verifyInstalled(_ rec: InstalledPlugin, entryData: Data) throws {
        let actualHash = PluginManifest.fileHash(entryData)
        if let pinned = rec.fileHashes[rec.manifest.entry], pinned != actualHash {
            throw PluginError.integrity("插件脚本已被修改（与安装时哈希不一致），已拒绝运行；请重新安装")
        }
        _ = try verify(manifest: rec.manifest, entryData: entryData, pinnedPublicKey: rec.publicKey)
    }
}
