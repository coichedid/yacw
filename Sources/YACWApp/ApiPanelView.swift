import SwiftUI
import YACWCore

/// Window "YACW — API": credit balance, pace and forecast from the balance snapshots.
struct ApiPanelView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if !model.apiEnabled && !model.consumptionConfigured {
                        Text("Fonte \"API Anthropic\" desligada. Ative nas Configurações do popover e informe o ID da organização. Para ver o consumo por agente, escolha também a pasta de consumo.")
                            .font(.callout).foregroundColor(.secondary)
                    }
                    if model.apiEnabled {
                        balanceBlock(now: ctx.date)
                        Divider()
                        ApiBalanceDetails(model: model, now: ctx.date)
                    }
                    if model.consumptionConfigured || (model.demoMode && model.apiEnabled) {
                        if model.apiEnabled { Divider() }
                        ConsumptionSection(model: model, now: ctx.date)
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
    }

    private var header: some View {
        HStack {
            Text("API Anthropic").font(.title3.weight(.semibold))
            Spacer()
            let (t, c) = ApiPanelText.state(model)
            Text(t).font(.caption).foregroundColor(c).lineLimit(2).multilineTextAlignment(.trailing)
            if model.apiEnabled, case .sessionExpired? = model.apiState.failure {
                Button("Entrar") { openWindow(id: "login-api"); NSApp.activate(ignoringOtherApps: true) }.controlSize(.small)
            }
            Button("Atualizar") { Task { await model.updateApi(force: true) } }.controlSize(.small).disabled(!model.apiEnabled)
        }
    }

    @ViewBuilder private func balanceBlock(now: Date) -> some View {
        let r = model.apiReport
        HStack(alignment: .firstTextBaseline) {
            Text("Saldo").font(.subheadline)
            Spacer()
            if let b = r.balance, let c = r.currency {
                Text(ApiFormat.money(b, code: c)).font(.largeTitle.monospacedDigit().weight(.semibold))
                    .foregroundColor(model.toneColor(model.apiTone))
            } else {
                Text("indisponível").foregroundColor(.secondary)
            }
        }
        if model.apiStale, let t = model.apiState.lastSuccess {
            Text("Saldo desatualizado desde \(Fmt.time(t, now: now)) (último valor conhecido).").font(.caption).foregroundColor(.orange)
        }
        if model.apiAlertActive {
            Text("Alerta: previsão ou saldo abaixo do limite configurado; a barra de menu fica na visão da API.").font(.caption).foregroundColor(.red)
        }
    }
}

enum ApiPanelText {
    /// (text, color) of the state line: ok / sessão expirada / endpoint mudou / dados insuficientes / sem consumo.
    @MainActor static func state(_ m: AppModel) -> (String, Color) {
        guard m.apiEnabled else { return ("desligada", .secondary) }
        switch m.apiState.failure {
        case .sessionExpired?: return ("sessão expirada: Entrar", .red)
        case .endpointChanged(let why)?: return ("o endpoint mudou (\(why))", .red)
        case .offline?: return ("sem conexão com platform.claude.com", .orange)
        case .message(let t)?: return (t, .orange)
        case .http(let n)?: return ("consulta falhou (HTTP \(n))", .orange)
        case .some: return ("consulta falhou", .orange)
        case nil:
            if m.demoMode { return ("demonstração · dados fictícios", .purple) }
            switch m.apiReport.condition {
            case .ok: return ("ok", .green)
            case .insufficient: return ("dados insuficientes", .secondary)
            case .noConsumption: return ("sem consumo", .secondary)
            case .noData: return ("aguardando a primeira leitura", .secondary)
            }
        }
    }
}

/// Spend, pace, forecast, last reading, expiry and recharges.
struct ApiBalanceDetails: View {
    @ObservedObject var model: AppModel
    let now: Date

    var body: some View {
        let r = model.apiReport
        let cur = r.currency ?? "USD"
        VStack(alignment: .leading, spacing: 6) {
            row("Gasto em 24 h", spentText(r.spent(.hours24), cur))
            row("Gasto em 7 dias", spentText(r.spent(.days7), cur))
            row("Ritmo", r.ratePerDay.map { "\(ApiFormat.money($0, code: cur))/dia" + (r.basis == .days7 ? " (média de 7 dias)" : " (média de 24 h)") } ?? "—")
            row("Previsão", forecastText(r), color: r.daysLeft != nil ? model.toneColor(model.apiTone) : .secondary)
            if r.expiresBeforeDepletion, let e = r.nextExpiresAt {
                Text("Os créditos expiram em \(Fmt.date(e)), antes de acabarem.").font(.caption).foregroundColor(.orange)
            }
            row("Última leitura", model.apiState.lastSuccess.map { Fmt.time($0, now: now) } ?? "—")
            row("Validade dos créditos", r.nextExpiresAt.map { Fmt.date($0) } ?? "—")
            row("Recargas detectadas", rechargeText(r))
            Text("Gasto e ritmo valem para o trecho atual, desde a última recarga detectada. O ritmo vem dos próprios snapshots do saldo; o endpoint é não documentado e pode mudar.")
                .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func spentText(_ v: Double?, _ cur: String) -> String { v.map { ApiFormat.money($0, code: cur) } ?? "dados insuficientes" }

    private func forecastText(_ r: ApiReport) -> String {
        if let d = r.daysLeft, let e = r.depletionDate {
            let days = d >= 1 ? "~\(Int(d.rounded())) dias" : "menos de 1 dia"
            return "\(days) · \(Fmt.date(e))"
        }
        switch r.condition {
        case .noConsumption: return "sem consumo"
        case .noData: return "—"
        default: return "dados insuficientes"
        }
    }

    private func rechargeText(_ r: ApiReport) -> String {
        guard let last = r.recharges.last else { return "nenhuma" }
        return "\(r.recharges.count) · última \(Fmt.date(last.at))"
    }

    private func row(_ k: String, _ v: String, color: Color = .secondary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.subheadline); Spacer()
            Text(v).font(.subheadline.monospacedDigit()).foregroundColor(color).multilineTextAlignment(.trailing)
        }
    }
}
