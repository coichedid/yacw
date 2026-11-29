import Foundation

/// Stable, English identifier of the API source state in the exported file (schema version 1).
/// Values are part of the file contract: never rename one, only add.
public enum ApiExportState: String, CaseIterable, Sendable {
    /// Last read succeeded and a forecast exists.
    case ok
    /// Last read succeeded; the balance did not drop in the analysed window.
    case noConsumption = "no_consumption"
    /// Last read succeeded; fewer than 2 snapshots at least 1 h apart in the current segment (no burn rate yet).
    case insufficientData = "insufficient_data"
    /// The source is on but no read has succeeded yet and no failure is recorded.
    case awaitingFirstRead = "awaiting_first_read"
    /// No failure recorded, but the last successful read is older than 3 read intervals (same rule as the app's "stale").
    case stale
    /// Latest attempt failed: login expired / missing (HTTP 401/403).
    case sessionExpired = "session_expired"
    /// Latest attempt failed: the response no longer has the sampled shape.
    case endpointChanged = "endpoint_changed"
    /// Latest attempt failed: no connection.
    case offline
    /// Latest attempt failed with another HTTP status.
    case httpError = "http_error"
    /// Latest attempt failed for any other reason (e.g. organization id not set).
    case error
}

/// What the file says. Exactly these fields, nothing else (no org id, tranche ids, cookies, tokens, headers, URLs, raw responses).
public struct ApiExportDocument: Equatable, Sendable {
    public static let schemaVersion = 1
    /// Exact set of keys of the exported JSON object.
    public static let keys: Set<String> = ["schema_version", "generated_at", "balance_read_at", "state", "currency", "balance",
                                           "burn_per_day_24h", "burn_per_day_7d", "days_to_zero"]

    public var generatedAt: Date
    /// Time of the last SUCCESSFUL read; never moved by a failed attempt.
    public var balanceReadAt: Date?
    public var state: ApiExportState
    public var currency: String?
    /// Last known balance in currency units (minor / 10^exponent); nil when no read ever succeeded, never 0 as a fallback.
    public var balance: Double?
    public var burnPerDay24h: Double?
    public var burnPerDay7d: Double?
    public var daysToZero: Double?

    public init(generatedAt: Date, balanceReadAt: Date?, state: ApiExportState, currency: String?, balance: Double?,
                burnPerDay24h: Double?, burnPerDay7d: Double?, daysToZero: Double?) {
        self.generatedAt = generatedAt; self.balanceReadAt = balanceReadAt; self.state = state; self.currency = currency
        self.balance = balance; self.burnPerDay24h = burnPerDay24h; self.burnPerDay7d = burnPerDay7d; self.daysToZero = daysToZero
    }

    /// Pure mapping from the existing types. `staleAfter` = 3 read intervals (the app's `apiStale` rule).
    public static func make(state: ApiServiceState, report: ApiReport, staleAfter: TimeInterval, now: Date) -> ApiExportDocument {
        let last = state.snapshots.last
        let st: ApiExportState
        if let f = state.failure {
            switch f {
            case .sessionExpired: st = .sessionExpired
            case .endpointChanged: st = .endpointChanged
            case .offline: st = .offline
            case .http: st = .httpError
            default: st = .error
            }
        } else if let t = last?.ts, now.timeIntervalSince(t) > staleAfter {
            st = .stale
        } else {
            switch report.condition {
            case .noData: st = .awaitingFirstRead
            case .insufficient: st = .insufficientData
            case .noConsumption: st = .noConsumption
            case .ok: st = .ok
            }
        }
        func burn(_ p: ApiPace) -> Double? {
            switch p {
            case .rate(let perDay, _, _): return perDay
            case .noConsumption: return 0      // measured: the balance did not drop in the window
            case .insufficient: return nil     // not computable
            }
        }
        return ApiExportDocument(generatedAt: now, balanceReadAt: last?.ts, state: st, currency: last?.currency, balance: last?.value,
                                 burnPerDay24h: burn(report.pace24), burnPerDay7d: burn(report.pace7), daysToZero: report.daysLeft)
    }

    private static func num(_ v: Double?) -> Any {
        guard let v, v.isFinite else { return NSNull() }
        return NSDecimalNumber(string: String(format: "%.6f", v))   // prints as a short decimal (13.37), not 13.370000000000001
    }

    /// Pure JSON (UTF-8, sorted keys, no BOM).
    public func jsonData() -> Data {
        let o: [String: Any] = [
            "schema_version": Self.schemaVersion,
            "generated_at": ApiDates.format(generatedAt),
            "balance_read_at": balanceReadAt.map { ApiDates.format($0) as Any } ?? NSNull(),
            "state": state.rawValue,
            "currency": currency.map { $0 as Any } ?? NSNull(),
            "balance": Self.num(balance),
            "burn_per_day_24h": Self.num(burnPerDay24h),
            "burn_per_day_7d": Self.num(burnPerDay7d),
            "days_to_zero": Self.num(daysToZero),
        ]
        let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        return (d ?? Data("{}".utf8)) + Data("\n".utf8)
    }

    /// What counts as "balance or state changed" for the write decision.
    public var changeKey: ApiExportKey { ApiExportKey(state: state, currency: currency, balance: balance.map { String(format: "%.6f", $0) }) }
}

public struct ApiExportKey: Equatable, Sendable {
    public var state: ApiExportState
    public var currency: String?
    public var balance: String?
}

/// Write / throttle decision, pure. Writes at once when balance or state changed, when nothing was written yet or an export
/// setting changed; otherwise at most once per `minInterval`.
public struct ApiExportTracker: Equatable, Sendable {
    public static let minInterval: TimeInterval = 15 * 60
    public private(set) var lastKey: ApiExportKey?
    public private(set) var lastWriteAt: Date?
    public init() {}

    public func shouldWrite(_ doc: ApiExportDocument, settingsChanged: Bool, now: Date) -> Bool {
        guard let k = lastKey, let t = lastWriteAt else { return true }
        if settingsChanged || doc.changeKey != k { return true }
        let age = now.timeIntervalSince(t)
        return age >= Self.minInterval || age < 0     // a clock moved backwards must not freeze the export
    }

    public mutating func recordWrite(_ doc: ApiExportDocument, at: Date) { lastKey = doc.changeKey; lastWriteAt = at }
}

public enum ApiExportNameIssue: Equatable, Sendable {
    case empty, hasSeparator, hasWildcard, reservedName, notMarkdown, controlCharacter, tooLong, collidesWithConsumption

    /// PT-BR text for the settings group.
    public var message: String {
        switch self {
        case .empty: return "Nome do arquivo vazio."
        case .hasSeparator: return "O nome não pode ter / \\ ou : (é só um nome de arquivo)."
        case .hasWildcard: return "O nome não pode ter curingas (* ? [ ])."
        case .reservedName: return "Nome inválido (\".\" e \"..\" não servem)."
        case .notMarkdown: return "O nome precisa terminar em .md (o Obsidian Sync só leva arquivos conhecidos)."
        case .controlCharacter: return "O nome tem caracteres de controle ou espaços nas pontas."
        case .tooLong: return "Nome longo demais."
        case .collidesWithConsumption: return "Este nome casa com o padrão de consumo da mesma pasta: o leitor de consumo o leria."
        }
    }
}

public enum ApiExportWriteError: Error, Equatable, Sendable {
    case folderMissing, targetIsSymlink, targetIsDirectory, failed
    /// PT-BR text; never contains a path.
    public var message: String {
        switch self {
        case .folderMissing: return "A pasta de exportação não existe (o YACW não cria pastas)."
        case .targetIsSymlink: return "O arquivo de destino é um link simbólico: nada foi escrito."
        case .targetIsDirectory: return "O destino é uma pasta: nada foi escrito."
        case .failed: return "Não foi possível escrever o arquivo de exportação."
        }
    }
}

public enum ApiExport {
    public static let defaultFileName = "yacw_balance.md"

    /// `nil` = valid. A plain file name: no separators, wildcards, empty, "." / "..", must end in `.md`. When the export
    /// folder is the consumption folder, a name the consumption pattern matches is rejected.
    public static func validate(fileName: String, exportDir: String, consumptionDir: String, consumptionPattern: String) -> ApiExportNameIssue? {
        let n = fileName
        if n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if n == "." || n == ".." { return .reservedName }
        if n.contains("/") || n.contains("\\") || n.contains(":") { return .hasSeparator }
        if n.contains(where: { "*?[]".contains($0) }) { return .hasWildcard }
        if n != n.trimmingCharacters(in: .whitespacesAndNewlines) || n.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) { return .controlCharacter }
        if n.utf8.count > 255 { return .tooLong }
        guard n.lowercased().hasSuffix(".md"), n.count > 3 else { return .notMarkdown }
        if sameFolder(exportDir, consumptionDir), ConsumptionFS.matches(pattern: consumptionPattern, name: n) { return .collidesWithConsumption }
        return nil
    }

    /// Both non-empty and the same directory (tilde expanded, `..` and symlinks resolved, case-insensitive like the default macOS volume).
    public static func sameFolder(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return URL(fileURLWithPath: (t as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        }
        guard let x = norm(a), let y = norm(b) else { return false }
        return x == y
    }

    /// Atomic write (temporary file + rename in the same folder). Does not create folders and refuses a symlink or a directory as
    /// the target. Never deletes or renames anything else. Errors carry no path.
    public static func write(_ data: Data, dir: String, fileName: String) -> ApiExportWriteError? {
        guard !fileName.isEmpty, !fileName.contains("/"), fileName != ".", fileName != ".." else { return .failed }   // defense in depth
        let d = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = URL(fileURLWithPath: (d as NSString).expandingTildeInPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard !d.isEmpty, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return .folderMissing }
        let target = folder.appendingPathComponent(fileName)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: target.path) {     // lstat: does not follow a link
            switch attrs[.type] as? FileAttributeType {
            case .typeSymbolicLink?: return .targetIsSymlink
            case .typeDirectory?: return .targetIsDirectory
            default: break
            }
        }
        do { try data.write(to: target, options: .atomic); return nil } catch { return .failed }
    }
}
