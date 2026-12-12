import CryptoKit
import Foundation
import Security

/// Sparkle sign_update -p 生成的 Ed25519 签名随同名 .sig 附件发布。
/// 只信任当前应用内置的公钥，解压或挂载之前必须通过校验。
enum UpdateSignature {
    struct Invalid: LocalizedError {
        var errorDescription: String? { "更新包签名缺失或校验失败，已停止安装。" }
    }

    static func verify(_ file: URL, from archive: URL) async throws {
        guard archive.scheme == "https",
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            throw Invalid()
        }
        let url = archive.appendingPathExtension("sig")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 128,
              let text = String(data: data, encoding: .utf8) else { throw Invalid() }
        try verify(Data(contentsOf: file, options: .mappedIfSafe), signature: text, publicKey: key)
    }

    static func verify(_ data: Data, signature: String, publicKey: String) throws {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              sig.count == 64, key.isValidSignature(sig, for: data) else { throw Invalid() }
    }

    /// DMG 也必须由当前应用的代码签名证书签署，防止与其他产品的更新包混用。
    static func verifyDiskImage(_ image: URL, application: URL = Bundle.main.bundleURL) throws {
        func certificate(_ url: URL) throws -> Data {
            var code: SecStaticCode?
            var info: CFDictionary?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any],
                  let certificates = fields[kSecCodeInfoCertificates as String] as? [SecCertificate],
                  let leaf = certificates.first else { throw Invalid() }
            return SecCertificateCopyData(leaf) as Data
        }
        guard try certificate(image) == certificate(application) else { throw Invalid() }
    }
}
