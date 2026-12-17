import Foundation

/// What reading the config file found.
public enum ConfigLoad: Sendable, Equatable {
    case missing
    case loaded(Config)
    case unparsable(String)
}

/// The config file on disk. Reads and atomic writes, nothing else.
public struct ConfigFile: Sendable {
    public var url: URL

    public init(url: URL) { self.url = url }

    /// `~/.config/droidbar/config.json`.
    public static var defaultURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".config/droidbar/config.json")
    }

    /// The `DROIDBAR_CONFIG` environment variable if set, else the default path.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> ConfigFile {
        if let path = environment["DROIDBAR_CONFIG"], !path.isEmpty {
            return ConfigFile(url: URL(fileURLWithPath: expandTilde(path)))
        }
        return ConfigFile(url: defaultURL)
    }

    public func read() -> ConfigLoad {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unparsable("could not read \(url.path): \(error.localizedDescription)")
        }
        do {
            return .loaded(try Self.decoder.decode(Config.self, from: data))
        } catch {
            return .unparsable(Self.describe(error))
        }
    }

    /// Writes atomically, creating the folder if needed.
    public func write(_ config: Config) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encode(config).write(to: url, options: .atomic)
    }

    public static func encode(_ config: Config) throws -> Data {
        var data = try encoder.encode(config)
        data.append(0x0A)
        return data
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        func path(_ context: DecodingError.Context) -> String {
            let p = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return p.isEmpty ? "" : " at \(p)"
        }
        switch error {
        case let .dataCorrupted(context):
            let underlying = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return (underlying ?? context.debugDescription) + path(context)
        case let .keyNotFound(key, context):
            return "missing \"\(key.stringValue)\"" + path(context)
        case let .typeMismatch(_, context), let .valueNotFound(_, context):
            return context.debugDescription + path(context)
        @unknown default:
            return error.localizedDescription
        }
    }
}

/// Holds the settings in memory and decides when the file may be written (ADR 1).
///
/// - The file is re-read on `reload()` (each time the menu opens) and before every save.
/// - If it cannot be parsed, the last good settings stay in memory, `problem` says why, and
///   the file is never written until it parses again.
public final class ConfigManager {
    public enum Mode: Sendable {
        /// The app: creates the file with defaults and saves changes.
        case readWrite
        /// `--dump-state`: creates the file if missing, never changes an existing one.
        case createOnly
    }

    public let file: ConfigFile
    public let mode: Mode
    public private(set) var config: Config
    /// Why the file could not be used, shown as a warning row. Nil when all is well.
    public private(set) var problem: String?

    public init(file: ConfigFile, mode: Mode) {
        self.file = file
        self.mode = mode
        self.config = Config()
        reload()
    }

    /// Re-reads the file. Creates it with defaults if it does not exist.
    @discardableResult
    public func reload() -> Config {
        switch file.read() {
        case let .loaded(config):
            problem = nil
            guard config.needsMigration else {
                self.config = config
                break
            }
            // Once per file: the saved result has `configVersion` 2, so it is not migrated again.
            // `--dump-state` migrates in memory only and never writes.
            self.config = config.migrated()
            if mode == .readWrite {
                do {
                    try file.write(self.config)
                } catch {
                    problem = "Could not save \(file.url.path): \(error.localizedDescription)"
                }
            }
        case .missing:
            config = Config()
            problem = nil
            do {
                try file.write(config)
            } catch {
                problem = "Could not create \(file.url.path): \(error.localizedDescription)"
            }
        case let .unparsable(reason):
            problem = "Config file not loaded: \(reason.trimmingCharacters(in: CharacterSet(charactersIn: "."))). Changes are not saved until it is fixed."
        }
        return config
    }

    /// Applies `change` to freshly read settings and saves them if anything changed.
    /// Returns false when the change was kept in memory only.
    @discardableResult
    public func update(_ change: (inout Config) -> Void) -> Bool {
        reload()
        var updated = config
        change(&updated)
        config = updated
        guard problem == nil else { return false }
        guard mode == .readWrite else { return false }
        if case let .loaded(onDisk) = file.read(), onDisk == updated { return true }
        do {
            try file.write(updated)
            return true
        } catch {
            problem = "Could not save \(file.url.path): \(error.localizedDescription)"
            return false
        }
    }
}
