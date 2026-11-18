import Foundation
import YACWCore
import YACWSelfTest

// Prints rankings from local Claude Code logs. Read-only. `yacw-cli selftest` runs the checks.
if CommandLine.arguments.dropFirst().first == "selftest" { exit(try SelfTest.run()) }
// Offline helper for the API source: `api-balance --file <response.json> [--snapshots <balance.jsonl>]`.
// Decodes a saved response (e.g. docs/samples/anthropic-prepaid-credits.sanitized.json) and, optionally, analyses a snapshot file.
if CommandLine.arguments.dropFirst().first == "api-balance" {
    let args = CommandLine.arguments
    func opt(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    if let f = opt("--file") {
        do {
            let r = try ApiBalanceDecoder.decode(try Data(contentsOf: URL(fileURLWithPath: f)))
            print("saldo: \(ApiFormat.money(r.value, code: r.currency)) (\(r.amountMinor) / 10^\(r.exponent))")
            print("tranches: \(r.tranches.count) · expira em: \(r.nextExpiresAt.map(ApiDates.format) ?? "—")")
        } catch { print("erro: \(error)"); exit(1) }
    }
    if let f = opt("--snapshots") {
        let snaps = ApiSnapshotStore(url: URL(fileURLWithPath: f)).load()
        let rep = ApiAnalysis.report(snaps, now: Date())
        print("snapshots: \(snaps.count) · recargas: \(rep.recharges.count) · estado: \(rep.condition)")
        print("ritmo/dia: \(rep.ratePerDay.map { String(format: "%.4f", $0) } ?? "—") · base: \(rep.basis.map { "\($0)" } ?? "—") · dias restantes: \(rep.daysLeft.map { String(format: "%.1f", $0) } ?? "—")")
        print("expira antes de acabar: \(rep.expiresBeforeDepletion)")
    }
    if opt("--file") == nil && opt("--snapshots") == nil { print("uso: yacw-cli api-balance --file <resposta.json> [--snapshots <balance.jsonl>]"); exit(2) }
    exit(0)
}
// Offline helper for the consumption files: `api-consumption --dir <folder> --pattern <pattern>` (read-only).
if CommandLine.arguments.dropFirst().first == "api-consumption" {
    let args = CommandLine.arguments
    func opt(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    guard let dir = opt("--dir") else { print("uso: yacw-cli api-consumption --dir <pasta> [--pattern consumption_*.md]"); exit(2) }
    let svc = ConsumptionService()
    await svc.configure(dir: dir, pattern: opt("--pattern") ?? "consumption_*.md")
    let st = await svc.refresh()
    let prices = (try? ApiPricing.load()) ?? ApiPricing()
    print("pasta: \(st.availability) · dias: \(st.days.count) · formato desconhecido: \(st.unknownFormat.count) · ilegíveis: \(st.failingFiles)")
    if let d = st.days.first {
        let rep = ConsumptionReport.period(days: [d], pricing: prices)
        print("dia UTC \(d.dateUTC) · \(d.isPartial ? "parcial" : "completo") · \(d.isStale(now: Date(), limit: 7200) ? "desatualizado" : "recente") · linhas ignoradas: \(d.ignoredRows)")
        for l in rep.lines {
            let c = l.cost.map { "~US$ \(String(format: "%.4f", $0.usd))\($0.assumed ? " †" : "")" } ?? "sem preço"
            print("  \(l.agent) / \(l.model): in \(l.input) out \(l.output) cache-leit \(l.cacheRead) cache-escr \(l.cacheWrite) · \(c)\(l.share.map { String(format: " · %.0f%%", $0 * 100) } ?? "")")
        }
        for a in rep.agents { print("  cache hit \(a.agent): \(a.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—")") }
        print(String(format: "  total estimado: ~US$ %.4f%@", rep.totalCost, rep.hasUnpriced ? " (+ modelos sem preço)" : ""))
    }
    exit(0)
}
let pricing = try PricingTable.load()
let index = LogIndex()
index.refresh()
let records = index.records
let sessions = Aggregation.sessions(from: records, pricing: pricing)

func line(_ s: WorkSession) -> String {
    let cost = s.costUSD.map { String(format: "$%.2f", $0) } ?? "n/d"
    return String(format: "%@  %-28@  %-18@  %4d msgs  %6.0f min  %@",
                  ISO8601DateFormatter().string(from: s.start), String(s.project.prefix(28)) as NSString,
                  (s.dominantModel ?? "-") as NSString, s.messages, s.activeDuration / 60, cost)
}
if CommandLine.arguments.dropFirst().first == "origins" {
    // Metadata only: counts and dates per origin, plus the sessions of the last 7 days.
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
    for o in SessionOrigin.allCases {
        let ss = sessions.filter { $0.origin == o }
        print("\(o.label): \(ss.count) sessões, \(ss.filter { $0.title != nil }.count) com título, mais recente: \(ss.map(\.end).max().map(f.string) ?? "—"), últimos 7 dias: \(ss.filter { $0.end > Date().addingTimeInterval(-7 * 86400) }.count)")
    }
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "projects" {
    print("Raízes de log:"); index.activeRoots.forEach { print("  \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))") }
    print("Respostas únicas: \(records.count), sessões: \(sessions.count), sidechains: \(records.filter(\.isSidechain).count)")
    let chart = Dictionary(uniqueKeysWithValues: Insights.tokensByProject(records).map { ($0.name, $0.tokens) })
    var list: [String: Int] = [:]
    for s in sessions { list[s.project, default: 0] += s.usage.total }
    print("\n\("projeto".padding(toLength: 26, withPad: " ", startingAt: 0)) lista(sessões) mi   gráfico mi")
    for k in Set(chart.keys).union(list.keys).sorted(by: { (list[$0] ?? 0) > (list[$1] ?? 0) }) {
        print("\(k.padding(toLength: 26, withPad: " ", startingAt: 0)) \(String(format: "%14.1f %12.1f", Double(list[k] ?? 0) / 1e6, Double(chart[k] ?? 0) / 1e6))")
    }
    print(String(format: "\ntotal lista %.1f mi, total gráfico %.1f mi", Double(list.values.reduce(0, +)) / 1e6, Double(chart.values.reduce(0, +)) / 1e6))
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "compare" {
    // Summarizes ~/Library/Application Support/YACW/compare.log (written by the app when source C and a fresh
    // statusLine reading exist at the same time). `--record` appends the summary to docs/DECISIONS.md.
    let url = AppPaths.file("compare.log")
    guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
        print("Sem pares C×B ainda: ligue a fonte C, faça login e use o Claude Code (o par só é gravado com state.json recente)."); exit(0)
    }
    var out: [String] = []
    for w in ["5h", "7d"] {
        let deltas = text.split(separator: "\n").filter { $0.contains(" \(w) ") }.compactMap { l -> Double? in
            l.split(separator: " ").first { $0.hasPrefix("delta=") }.flatMap { Double($0.dropFirst(6)) }
        }
        guard !deltas.isEmpty else { continue }
        let mean = deltas.reduce(0, +) / Double(deltas.count), mx = deltas.map { abs($0) }.max()!
        out.append(String(format: "%@: %d pares, diferença média C−B %+.2f pt, máxima |Δ| %.1f pt", w, deltas.count, mean, mx))
    }
    out.forEach { print($0) }
    if CommandLine.arguments.contains("--record"), !out.isEmpty {
        let f = ISO8601DateFormatter().string(from: Date())
        let line = "- Conferência fonte C × B (\(f)): " + out.joined(separator: "; ") + ".\n"
        if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "docs/DECISIONS.md")) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close(); print("registrado em docs/DECISIONS.md") }
    }
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "status" {
    let coord = UpdateCoordinator(entries: [.init(StatuslineProvider())], logIndex: index, history: try? SQLiteHistoryStore(), pricing: pricing)
    let st = await coord.refresh()
    print("status: \(st.status)")
    print("5h: \(st.snapshot?.fiveHour.map { "\($0.usedPercent)% reset \($0.resetsAt)" } ?? "—")")
    print("projeção 5h: \(st.projection5h)")
    print("projeção 7d: \(st.projection7d)")
    exit(0)
}
print("Sessões: \(sessions.count), respostas únicas: \(records.count)")
print("\n== Mais caras"); Aggregation.topByCost(sessions).forEach { print(line($0)) }
print("\n== Mais recentes"); Aggregation.mostRecent(sessions).forEach { print(line($0)) }
print("\n== Mais longas"); Aggregation.longest(sessions).forEach { print(line($0)) }
let total = sessions.reduce(into: TokenUsage()) { $0 += $1.usage }
if let h = Aggregation.cacheHitRate(total) { print(String(format: "\nCache hit: %.1f%%", h * 100)) }
