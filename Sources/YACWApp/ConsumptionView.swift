import SwiftUI
import YACWCore

/// "Por agente": consumption of the OpenClaw daily files (local folder, read-only), with estimated cost.
struct ConsumptionSection: View {
    @ObservedObject var model: AppModel
    let now: Date
    @State private var range = 0     // 0 = latest UTC day, 1 = last 7 available days

    private var limit: TimeInterval { model.consumptionStaleHours * 3600 }

    var body: some View {
        let st = model.consumptionState
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Por agente").font(.headline)
                Spacer()
                Picker("", selection: $range) {
                    Text("Dia UTC mais recente").tag(0); Text("Últimos 7 dias").tag(1)
                }.pickerStyle(.segmented).frame(width: 320).labelsHidden()
            }
            statusLines(st)
            if let latest = st.days.first {
                let days = range == 0 ? [latest] : Array(st.days.prefix(7))
                let rep = ConsumptionReport.period(days: days, pricing: model.apiPricing, scale: model.costScale)
                dayHeader(latest, count: days.count)
                table(rep)
                if rep.anyPromptTierWarning { Text("⚠ " + Self.tierHint + ". " + Self.rangeLegend).font(.caption2).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true) }
                cacheBlock(rep)
                calibrationBlock
                Text("Custo estimado (tokens × preços de fontes secundárias, não verificados). † = inclui preço marcado como assumido. Acima de 100 mil tokens de prompt o Haiku tem faixa mais cara que o arquivo não permite aplicar: a estimativa pode subestimar. Modelo sem preço mostra só tokens.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func statusLines(_ st: ConsumptionState) -> some View {
        switch st.availability {
        case .notConfigured: Text("Pasta de consumo não configurada.").font(.caption).foregroundColor(.secondary)
        case .folderMissing: Text("Pasta de consumo não encontrada.").font(.caption).foregroundColor(.orange)
        case .unreadable: Text("Sem permissão para ler a pasta de consumo.").font(.caption).foregroundColor(.orange)
        case .noFiles: Text("Nenhum arquivo corresponde a \"\(model.consumptionPattern)\" nesta pasta.").font(.caption).foregroundColor(.orange)
        case .ok: EmptyView()
        }
        if st.missingTodayFile(now: now, afterHours: model.consumptionMissingHours) {
            Text("sem arquivo do dia UTC atual (mais de \(Int(model.consumptionMissingHours)) h desde 00:00 UTC)").font(.caption).foregroundColor(.orange)
        }
        if !st.unknownFormat.isEmpty {
            Text("Formato desconhecido em \(st.unknownFormat.count) arquivo(s): só schema_version 1 é aceito (\(st.unknownFormat[0])).").font(.caption).foregroundColor(.red)
        }
        if st.failingFiles > 0 {
            Text("\(st.failingFiles) arquivo(s) ilegível(is) há mais de 10 min (sincronização incompleta?). Mostrando a última leitura válida.").font(.caption).foregroundColor(.orange)
        }
    }

    @ViewBuilder private func dayHeader(_ d: ConsumptionDay, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(count == 1 ? "dia UTC \(d.dateUTC)" : "\(count) dias (dia UTC mais recente: \(d.dateUTC))").font(.subheadline)
            if let g = d.generatedAt { Text("· gerado \(Fmt.time(g, now: now))").font(.caption).foregroundColor(.secondary) }
            if d.isPartial { chip("parcial", .orange) }
            if d.isStale(now: now, limit: limit) { chip("desatualizado", .red) }
            if model.costScale != 1 { chip("calibrado ×\(Fmt.ratio(model.costScale))", .purple) }
        }
        if let s = d.dayStart {
            Text("O dia UTC fecha às \(Fmt.time(s.addingTimeInterval(86400), now: s.addingTimeInterval(86400))) no seu fuso.")
                .font(.caption2).foregroundColor(.secondary)
        }
    }

    private func chip(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1)
            .background(c.opacity(0.18)).foregroundColor(c).clipShape(Capsule())
    }

    private func table(_ rep: PeriodReport) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 3) {
            GridRow {
                Text("Agente").gridColumnAlignment(.leading); Text("Modelo").gridColumnAlignment(.leading)
                Text("Msgs"); Text("Prompt médio"); Text("Entrada"); Text("Saída"); Text("Cache leit."); Text("Cache escr."); Text("Custo est."); Text("%")
            }.font(.caption.weight(.semibold)).foregroundColor(.secondary)
            Divider().gridCellColumns(10)
            ForEach(Array(rep.lines.enumerated()), id: \.offset) { _, l in
                GridRow {
                    Text(l.agent).gridColumnAlignment(.leading)
                    Text(Fmt.shortModel(l.model)).gridColumnAlignment(.leading)
                    Text("\(l.messages)")
                    Text(l.avgPrompt.map { Fmt.tokens(Int($0.rounded())) + (l.promptTierWarning ? " ⚠" : "") } ?? "—")
                        .foregroundColor(l.promptTierWarning ? .orange : .primary).help(l.promptTierWarning ? Self.tierHint : "")
                    Text(Fmt.tokens(l.input)); Text(Fmt.tokens(l.output)); Text(Fmt.tokens(l.cacheRead)); Text(Fmt.tokens(l.cacheWrite))
                    Text(Fmt.estimateRange(l.cost, l.costMax))
                    Text(l.share.map { Fmt.percent($0 * 100) } ?? "—")
                }.font(.caption.monospacedDigit())
            }
            if !rep.lines.isEmpty {
                Divider().gridCellColumns(10)
                GridRow {
                    Text("Total").gridColumnAlignment(.leading); Text("")
                    Text("\(rep.totalMessages)"); Text(rep.totalAvgPrompt.map { Fmt.tokens(Int($0.rounded())) } ?? "—")
                    Text(Fmt.tokens(rep.lines.reduce(0) { $0 + $1.input })); Text(Fmt.tokens(rep.lines.reduce(0) { $0 + $1.output }))
                    Text(Fmt.tokens(rep.lines.reduce(0) { $0 + $1.cacheRead })); Text(Fmt.tokens(rep.lines.reduce(0) { $0 + $1.cacheWrite }))
                    Text(Fmt.estimateRange(.init(usd: rep.totalCost, assumed: rep.anyAssumed), rep.hasRange ? .init(usd: rep.totalCostMax, assumed: rep.anyAssumed) : nil) + (rep.hasUnpriced ? " +" : ""))
                    Text("")
                }.font(.caption.monospacedDigit().weight(.semibold))
            }
        }
        .help(rep.hasUnpriced ? "\"+\": há modelos sem preço; o total cobre só os que têm preço." : "")
    }

    static let tierHint = "média por chamada acima de 100 mil: o custo estimado pode estar subestimado; a coluna de custo mostra uma faixa"
    static let rangeLegend = "faixa: mínimo = faixa de preço normal; máximo = faixa acima de 100 mil aplicada a todas as chamadas. O arquivo não permite saber o valor exato. A coluna % usa o mínimo."

    @ViewBuilder private func cacheBlock(_ rep: PeriodReport) -> some View {
        let parts = rep.agents.compactMap { a in a.cacheHitRate.map { "\(a.agent) \(Fmt.percent($0 * 100))" } }
        if !parts.isEmpty {
            Text("Acerto de cache por agente: " + parts.joined(separator: " · ")).font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var calibrationBlock: some View {
        if let p = model.calibrationPoints.first, p.hasRange {
            let pos = p.position == .below ? "abaixo" : (p.position == .above ? "acima" : "dentro")
            Text("Calibração (dia UTC \(p.dateUTC)): queda do saldo \(ApiFormat.money(p.spent, code: "USD")) \(pos) da faixa estimada \(ApiFormat.money(p.estimated, code: "USD"))–\(ApiFormat.money(p.estimatedMax, code: "USD")). Sem fator único por causa da faixa; custos não calibrados.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let p = model.calibrationPoints.first {
            Text("Calibração (dia UTC \(p.dateUTC)): estimativa ×\(Fmt.ratio(p.factor)) = queda do saldo (\(ApiFormat.money(p.spent, code: "USD")) ÷ \(ApiFormat.money(p.estimated, code: "USD"))). "
                 + (model.calibrateByBalance ? "Aplicada aos custos acima." : "Informativa: não aplicada aos valores."))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if model.apiEnabled {
            Text("Calibração indisponível: precisa de um dia UTC fechado, com arquivo completo, sem recarga e com leituras do saldo cobrindo o dia todo.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
