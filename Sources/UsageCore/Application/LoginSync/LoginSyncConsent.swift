import Foundation

/// The key buttons of "Codex 로그인 사본" (ADR 0010). Putting a key in is the
/// consent to pass this Mac's Codex logins through iCloud Drive, sealed, so
/// `AppSettings.codexLoginSync` turns on only once the key file holds a key,
/// and off only once the key file is gone. The caller has the engine take the
/// change up (`UsageEngine.settingsChanged`), after a failure too: the key
/// file may have changed before the setting failed to.
public struct LoginSyncConsent: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// The key file could not be written or removed; the setting is as it was.
        case keyFile(String)
        /// "Use This Key" found no key file any more; the setting is as it was.
        case noKeyFile
        /// The key file was changed, but the setting could not be saved.
        case settings(String)
    }

    let environment: Environment
    let settings: SettingsStore

    public init(environment: Environment, settings: SettingsStore) {
        self.environment = environment
        self.settings = settings
    }

    /// "Make New Key" and "Use Pasted Key": `key` saved, then the consent.
    public func use(_ key: LoginSyncKey) throws(Failure) -> AppSettings {
        do {
            try LoginSyncKeyStore(environment: environment).save(key)
        } catch {
            throw .keyFile(String(describing: error))
        }
        return try consent(true)
    }

    /// "Use This Key": the key file left from before, as it is. Whether it
    /// reads shows once the engine has taken it up.
    public func useKept() throws(Failure) -> AppSettings {
        guard LoginSyncKeyStore(environment: environment).mayExist else { throw .noKeyFile }
        return try consent(true)
    }

    /// "Remove Key": the key file deleted, then the consent taken back. The
    /// next pass writes this Mac's file with no key check and nothing sealed.
    public func remove() throws(Failure) -> AppSettings {
        do {
            try LoginSyncKeyStore(environment: environment).remove()
        } catch {
            throw .keyFile(String(describing: error))
        }
        return try consent(false)
    }

    private func consent(_ on: Bool) throws(Failure) -> AppSettings {
        do {
            return try settings.update { $0.codexLoginSync = on }
        } catch {
            throw .settings(String(describing: error))
        }
    }
}
