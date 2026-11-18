import Foundation

/// OpenClaw daily consumption files (read-only): JSON content, any extension, schema_version 1.
/// Sample: docs/samples/openclaw-consumption.sanitized.json.
public struct ConsumptionRow: Equatable, Sendable {
    public var agent: String
    public var model: String
    public var messages: Int
    public var input: Int, output: Int, cacheRead: Int, cacheWrite: Int
    public init(agent: String, model: String, messages: Int = 0, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.agent = agent; self.model = model; self.messages = messages
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
    public var tokenTotal: Int { input + output + cacheRead + cacheWrite }
}

public struct ConsumptionDay: Equatable, Sendable {
    public var dateUTC: String          // "yyyy-MM-dd"
    public var generatedAt: Date?
    public var status: String?
    /// Accepted rows only (model starts with "claude-" and at least one token). Totals are recomputed from these.
    public var rows: [ConsumptionRow]
    public var ignoredRows: Int
    public init(dateUTC: String, generatedAt: Date?, status: String?, rows: [ConsumptionRow], ignoredRows: Int = 0) {
        self.dateUTC = dateUTC; self.generatedAt = generatedAt; self.status = status; self.rows = rows; self.ignoredRows = ignoredRows
    }
    public var isPartial: Bool { status == "partial" }
    public var dayStart: Date? { ConsumptionParser.day(dateUTC) }
    public var tokenTotal: Int { rows.reduce(0) { $0 + $1.tokenTotal } }
    /// Stale = the file is old *and* can still change: a "partial" file or the current UTC day. A closed day is final.
    public func isStale(now: Date, limit: TimeInterval) -> Bool {
        guard let g = generatedAt, now.timeIntervalSince(g) > limit else { return false }
        if isPartial { return true }
        guard let s = dayStart else { return false }
        return now >= s && now < s.addingTimeInterval(86400)
    }
}

public enum ConsumptionParseResult: Equatable, Sendable {
    case ok(ConsumptionDay)
    /// Valid JSON that is not schema_version 1 (or lacks the fields the reader needs): "formato desconhecido".
    case unknownFormat(String)
    /// Not parseable JSON (typically a file still being synced).
    case unparseable
}

public enum ConsumptionParser {
    static let utc: TimeZone = TimeZone(identifier: "UTC")!

    public static func day(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; f.timeZone = utc
        return f.date(from: s)
    }

    public static func parse(_ raw: Data) -> ConsumptionParseResult {
        var data = raw
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return .unparseable }
        guard let o = any as? [String: Any] else { return .unknownFormat("não é um objeto JSON") }
        guard let v = o["schema_version"] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() else { return .unknownFormat("schema_version ausente") }
        guard v.doubleValue == 1 else { return .unknownFormat("schema_version \(v)") }
        guard let date = o["date_utc"] as? String, day(date) != nil else { return .unknownFormat("date_utc ausente ou inválido") }
        guard let list = o["by_agent_model"] as? [Any] else { return .unknownFormat("by_agent_model ausente") }

        var rows: [ConsumptionRow] = [], ignored = 0
        for item in list {
            guard let d = item as? [String: Any], let agent = d["agent"] as? String, let model = d["model"] as? String else { ignored += 1; continue }
            let r = ConsumptionRow(agent: agent, model: model, messages: n(d["messages"]), input: n(d["input"]), output: n(d["output"]),
                                   cacheRead: n(d["cache_read"]), cacheWrite: n(d["cache_write"]))
            // `total.messages` counts the ignored rows too, which is why totals are recomputed from accepted rows only.
            if r.tokenTotal == 0 || !model.hasPrefix("claude-") { ignored += 1; continue }
            rows.append(r)
        }
        return .ok(ConsumptionDay(dateUTC: date, generatedAt: (o["generated_at"] as? String).flatMap(ApiDates.parse),
                                  status: o["status"] as? String, rows: rows, ignoredRows: ignored))
    }

    /// Whole non-negative numbers; anything else counts as 0 (tolerated, never a crash).
    private static func n(_ v: Any?) -> Int {
        guard let x = v as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID() else { return 0 }
        let d = x.doubleValue
        return d.isFinite && d >= 0 && d < 1e15 ? Int(d) : 0
    }
}

// MARK: - Folder scanning

public enum ConsumptionAvailability: Equatable, Sendable { case notConfigured, folderMissing, unreadable, noFiles, ok }

public struct ConsumptionFileEntry: Equatable, Sendable {
    public var name: String
    public var mtime: Date
    public init(name: String, mtime: Date) { self.name = name; self.mtime = mtime }
}

/// Read-only access to the user's folder. Nothing in this app ever writes there.
public enum ConsumptionFS {
    /// Shell-style `*` / `?` match on the file name (not the content or the extension rules of any tool).
    public static func matches(pattern: String, name: String) -> Bool {
        !pattern.isEmpty && !pattern.contains("/") && fnmatch(pattern, name, 0) == 0
    }

    public static func scan(dir: URL, pattern: String) -> (ConsumptionAvailability, [ConsumptionFileEntry]) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return (.folderMissing, []) }
        let urls: [URL]
        do { urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) }
        catch { return (.unreadable, []) }
        let entries = urls.compactMap { u -> ConsumptionFileEntry? in
            let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard v?.isRegularFile == true, matches(pattern: pattern, name: u.lastPathComponent) else { return nil }
            return ConsumptionFileEntry(name: u.lastPathComponent, mtime: v?.contentModificationDate ?? .distantPast)
        }
        return (entries.isEmpty ? .noFiles : .ok, entries)
    }
}

public struct ConsumptionState: Equatable, Sendable {
    public var availability: ConsumptionAvailability = .notConfigured
    /// One entry per UTC date (newest first).
    public var days: [ConsumptionDay] = []
    /// Files whose JSON is valid but not schema_version 1 (message per file, no names kept).
    public var unknownFormat: [String] = []
    /// Files that have failed to parse for longer than the grace period (the last valid copy is still shown).
    public var failingFiles = 0
    public var scannedAt: Date?
    public init() {}
}

extension ConsumptionState {
    /// Files exist (some match the pattern) but none has today's UTC date, and more than `afterHours` have passed since 00:00 UTC.
    /// An attention state, not an error. An empty folder keeps its own state (`noFiles`).
    public func missingTodayFile(now: Date, afterHours: Double) -> Bool {
        guard availability == .ok else { return false }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; f.timeZone = TimeZone(identifier: "UTC")
        let today = f.string(from: now)
        guard let start = ConsumptionParser.day(today) else { return false }
        return now.timeIntervalSince(start) > afterHours * 3600 && !days.contains { $0.dateUTC == today }
    }
}

/// Keeps the last valid copy of each file. A truncated / unparseable file (Obsidian Sync mid-write) is retried silently and
/// only reported once it has been failing for longer than `failGrace` (10 min).
public struct ConsumptionTracker: Sendable {
    public static let failGrace: TimeInterval = 600
    public static let maxFiles = 31

    private struct Item: Sendable {
        var mtime: Date
        var valid: ConsumptionDay?
        var unknown: String?
        var failingSince: Date?
    }
    private var items: [String: Item] = [:]
    public init() {}

    public mutating func update(entries: [ConsumptionFileEntry], read: (String) -> Data?, now: Date) -> ConsumptionState {
        let newest = entries.sorted { $0.mtime > $1.mtime }.prefix(Self.maxFiles)
        let names = Set(newest.map(\.name))
        items = items.filter { names.contains($0.key) }
        for e in newest {
            var it = items[e.name] ?? Item(mtime: .distantPast)
            // Unchanged modification time: the outcome of the last read stands (a broken file stays "failing").
            if items[e.name] == nil || it.mtime != e.mtime {
                it.mtime = e.mtime
                if let data = read(e.name) {
                    switch ConsumptionParser.parse(data) {
                    case .ok(let d): it.valid = d; it.unknown = nil; it.failingSince = nil
                    case .unknownFormat(let m): it.valid = nil; it.unknown = m; it.failingSince = nil
                    case .unparseable: it.unknown = nil; if it.failingSince == nil { it.failingSince = now }
                    }
                } else if it.failingSince == nil { it.failingSince = now }   // unreadable now: keep the last valid copy
            }
            items[e.name] = it
        }
        var st = ConsumptionState()
        st.availability = newest.isEmpty ? .noFiles : .ok
        st.scannedAt = now
        var byDate: [String: ConsumptionDay] = [:]
        for it in items.values {
            if let u = it.unknown { st.unknownFormat.append(u) }
            if let s = it.failingSince, now.timeIntervalSince(s) > Self.failGrace { st.failingFiles += 1 }
            guard let d = it.valid else { continue }
            if let old = byDate[d.dateUTC], (old.generatedAt ?? .distantPast) >= (d.generatedAt ?? .distantPast) { continue }
            byDate[d.dateUTC] = d
        }
        st.days = byDate.values.sorted { $0.dateUTC > $1.dateUTC }
        return st
    }
}

/// Reads the configured folder at most once per `minInterval`; folder and pattern come from Settings (nothing is fixed in code).
public actor ConsumptionService {
    private var tracker = ConsumptionTracker()
    private var dir: URL?
    private var pattern = "consumption_*.md"
    public private(set) var state = ConsumptionState()

    public init() {}

    public func configure(dir: String, pattern: String) {
        let t = dir.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = t.isEmpty ? nil : URL(fileURLWithPath: (t as NSString).expandingTildeInPath, isDirectory: true)
        if url != self.dir || pattern != self.pattern { tracker = ConsumptionTracker(); state = ConsumptionState() }
        self.dir = url; self.pattern = pattern
    }

    public func refresh(now: Date = Date()) -> ConsumptionState {
        guard let dir else { state = ConsumptionState(); return state }
        let (avail, entries) = ConsumptionFS.scan(dir: dir, pattern: pattern)
        guard avail == .ok else { var s = ConsumptionState(); s.availability = avail; s.scannedAt = now; state = s; return s }
        state = tracker.update(entries: entries, read: { try? Data(contentsOf: dir.appendingPathComponent($0)) }, now: now)
        return state
    }
}
