import CommonCrypto
import CryptoKit
import Foundation

struct VaultError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// 隱藏資料夾：每張圖都用公鑰加密存成 .albumlock 檔，
/// 所以上鎖時也能丟圖進來，但要有密碼（或復原碼）解出私鑰才看得到。
final class Vault: @unchecked Sendable {
    static let ext = "albumlock"
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("相簿小工具/隱藏資料夾")
    }

    struct Info: Codable, Equatable { var name: String; var created: Date?; var modified: Date? }
    private struct Wrapped: Codable { var salt: Data, rounds: Int, sealed: Data }
    private struct Config: Codable { var version = 1; var publicKey: Data; var password: Wrapped; var recovery: Wrapped }

    let directory: URL
    private var configURL: URL { directory.appendingPathComponent("vault.json") }
    private var backupURL: URL { directory.appendingPathComponent("vault.backup.json") }
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let magic = Data("ALBUM1".utf8)
    private static let rounds = 600_000

    private let gate = NSLock()
    private var secret: Curve25519.KeyAgreement.PrivateKey?
    private var key: Curve25519.KeyAgreement.PrivateKey? {
        get { gate.withLock { secret } }
        set { gate.withLock { secret = newValue } }
    }

    init(_ directory: URL) { self.directory = directory }

    var isSetUp: Bool { config != nil }
    var isUnlocked: Bool { key != nil }
    func lock() { key = nil }

    private var config: Config? {
        for url in [configURL, backupURL] {
            if let data = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Config.self, from: data) { return c }
        }
        return nil
    }

    var blobs: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == Vault.ext }
    }

    // MARK: 密碼與復原碼

    /// 第一次設定，或（已解鎖時）換新密碼。回傳新的復原碼，舊的密碼和復原碼同時失效。
    func setPassword(_ password: String) throws -> String {
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        if isSetUp {
            guard let key else { throw VaultError("要先解鎖才能更改密碼。") }
            privateKey = key
        } else {
            // 設定檔不見但還有加密圖片時，不能產生新鑰匙，否則舊圖片會永遠打不開
            guard blobs.isEmpty else { throw VaultError("隱藏資料夾的設定檔不見了，為了保護裡面的圖片，先不重新設定。") }
            privateKey = .init()
        }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") // 32 個，不含容易看錯的 I O 0 1
        var random = SystemRandomNumberGenerator()
        let code = (0..<25).map { _ in letters[Int.random(in: 0..<32, using: &random)] }
        let config = Config(publicKey: privateKey.publicKey.rawRepresentation,
                            password: try Vault.wrap(privateKey, with: password),
                            recovery: try Vault.wrap(privateKey, with: String(code)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(config)
        try data.write(to: configURL, options: .atomic)
        try data.write(to: backupURL, options: .atomic)
        key = privateKey
        return stride(from: 0, to: 25, by: 5).map { String(code[$0..<$0 + 5]) }.joined(separator: "-")
    }

    func unlock(password: String) -> Bool { unlock(config?.password, password) }

    func unlock(recoveryCode: String) -> Bool {
        unlock(config?.recovery, recoveryCode.uppercased().filter { $0.isLetter || $0.isNumber })
    }

    private func unlock(_ wrapped: Wrapped?, _ text: String) -> Bool {
        guard let wrapped,
              let box = try? AES.GCM.SealedBox(combined: wrapped.sealed),
              let derived = try? Vault.derive(text, wrapped.salt, wrapped.rounds),
              let raw = try? AES.GCM.open(box, using: derived),
              let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) else { return false }
        key = privateKey
        return true
    }

    private static func wrap(_ key: Curve25519.KeyAgreement.PrivateKey, with text: String) throws -> Wrapped {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(key.rawRepresentation, using: derive(text, salt, rounds))
        return Wrapped(salt: salt, rounds: rounds, sealed: box.combined!)
    }

    private static func derive(_ text: String, _ salt: Data, _ rounds: Int) throws -> SymmetricKey {
        // 同一個字可能有不同編碼，先統一
        let password = Array(text.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, Array(salt), salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, out.count)
        guard status == kCCSuccess else { throw VaultError("密碼處理失敗。") }
        return SymmetricKey(data: out)
    }

    // MARK: 圖片進出

    /// 加密存入，確認寫好之後才刪除原檔。
    func hide(_ url: URL, name: String? = nil) throws -> URL {
        guard let config else { throw VaultError("還沒設定隱藏資料夾的密碼。") }
        let values = try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let info = Info(name: name ?? url.lastPathComponent, created: values.creationDate, modified: values.contentModificationDate)
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: config.publicKey)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: Vault.suite, info: Vault.magic)
        let header = try sender.seal(JSONEncoder().encode(info))
        let body = try sender.seal(Data(contentsOf: url))

        var out = Vault.magic
        out.append(sender.encapsulatedKey) // 32 bytes
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(header)
        out.append(body)

        let blob = directory.appendingPathComponent(UUID().uuidString + "." + Vault.ext).plain
        do {
            try Vault.writeSafely(out, to: blob)
            try FileManager.default.removeItem(at: url)
        } catch {
            try? FileManager.default.removeItem(at: blob) // 原檔還在，不留半成品
            throw error
        }
        return blob
    }

    /// 解密放回一般資料夾，確認寫好之後才刪除加密檔。
    func reveal(_ blob: URL, to url: URL) throws {
        let (info, data) = try open(blob)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw VaultError("目的地已經有同名檔案。") }
        do { try Vault.writeSafely(data, to: url) } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        var dates: [FileAttributeKey: Any] = [:]
        dates[.creationDate] = info.created
        dates[.modificationDate] = info.modified
        try? FileManager.default.setAttributes(dates, ofItemAtPath: url.path)
        try FileManager.default.removeItem(at: blob)
    }

    func open(_ blob: URL) throws -> (Info, Data) {
        let raw = try Data(contentsOf: blob)
        var (recipient, info, rest) = try openHeader(raw)
        return (info, try recipient.open(rest))
    }

    /// 只解開檔名，不用讀整張圖。
    func info(_ blob: URL) throws -> Info {
        let file = try FileHandle(forReadingFrom: blob)
        defer { try? file.close() }
        return try openHeader(file.read(upToCount: 16_384) ?? Data()).1
    }

    private func openHeader(_ raw: Data) throws -> (HPKE.Recipient, Info, Data) {
        guard let key else { throw VaultError("隱藏資料夾已上鎖。") }
        let m = Vault.magic.count
        guard raw.count > m + 36, raw.prefix(m) == Vault.magic else { throw VaultError("檔案已損壞。") }
        let sealedKey = Data(raw[m..<m + 32])
        let size = raw[m + 32..<m + 36].enumerated().reduce(0) { $0 + Int($1.element) << (8 * $1.offset) }
        let end = m + 36 + size
        guard raw.count >= end else { throw VaultError("檔案已損壞。") }
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Vault.suite, info: Vault.magic, encapsulatedKey: sealedKey)
        let info = try JSONDecoder().decode(Info.self, from: recipient.open(Data(raw[m + 36..<end])))
        return (recipient, info, Data(raw[end...]))
    }

    private static func writeSafely(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .withoutOverwriting)
        let file = try FileHandle(forUpdating: url)
        try file.synchronize()
        try file.close()
        guard try Data(contentsOf: url) == data else { throw VaultError("寫入後檢查不一致，已取消，原圖沒有動。") }
    }
}
