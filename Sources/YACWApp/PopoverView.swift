import SwiftUI
import YACWCore

struct PopoverView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showSettings = false
    @State private var showApiSettings = false
    @State private var contentHeight: CGFloat = 0

    /// Visible screen area minus room for the header, the fixed bottom buttons and a margin.
    private var maxScrollHeight: CGFloat {
        max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 260)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 12) {
                header
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 12) {
                endpointBlock(now: ctx.date)
                if let s = model.state.snapshot, s.fiveHour != nil || s.sevenDay != nil || !s.notStarted.isEmpty {
                    if let w = s.fiveHour { meter("Limite de 5h", w, projection: model.state.projection5h, now: ctx.date) }
                    else if s.notStarted.contains(.fiveHour) { notStartedMeter("Limite de 5h") }
                    if let w = s.sevenDay { meter("Limite semanal (7 dias)", w, projection: model.state.projection7d, now: ctx.date) }
                    else if s.notStarted.contains(.sevenDay) { notStartedMeter("Limite semanal (7 dias)") }
                    degradedNote
                    if !s.breakdown.isEmpty {
                        Text("Semana por produto: " + s.breakdown.sorted { $0.percent > $1.percent }.filter { $0.percent >= 1 }
                            .map { "\($0.name) \(Fmt.percent($0.percent))" }.joined(separator: " · "))
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    estimateBlock(now: ctx.date)
                }
                creditsBlock(now: ctx.date)
                if model.apiEnabled { apiSummary }
                if let h = model.dashboard.cacheHitRate { row("Acerto de cache (logs locais)", Fmt.percent(h * 100)) }
                row("Fora deste Mac (24h)", offMacText)
                    .help("Heurística: salto de % maior que o custo local explica. Só com a fonte C, que vê o uso da conta toda.")
                Divider()
                settingsBlock
                    }
                    .background(GeometryReader { g in Color.clear.preference(key: PopoverHeightKey.self, value: g.size.height) })
                }
                // Natural height when the content fits; otherwise capped by the screen, and the content scrolls.
                .frame(height: contentHeight > 0 ? min(contentHeight, maxScrollHeight) : maxScrollHeight)
                .onPreferenceChange(PopoverHeightKey.self) { contentHeight = $0 }
                Divider()
                bottomBar(now: ctx.date)
            }
            .padding(14)
            .frame(width: 350)
        }
        .onAppear { model.setPopoverOpen(true); showApiSettings = model.apiOrgId.trimmingCharacters(in: .whitespaces).isEmpty }
        .onDisappear { model.setPopoverOpen(false) }
    }

    /// Balance first and large; spend as secondary text; the last known balance stays visible when a query fails.
    @ViewBuilder private func creditsBlock(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Saldo Claude").font(.subheadline)
                Spacer()
                if let b = model.credits.balance {
                    Text(Fmt.money(b.amount, code: b.currency)).font(.title2.monospacedDigit().weight(.semibold))
                        .foregroundColor(model.creditsColor(b.amount))
                } else {
                    Text("indisponível").font(.subheadline).foregroundColor(.secondary)
                }
            }
            if let x = model.state.snapshot?.extraUsage {
                Text("\(Fmt.money(x.used, code: x.currency)) usados").font(.caption).foregroundColor(.secondary)
            }
            if !model.sourceCEnabled {
                Text(model.credits.balance == nil ? "Fonte C desligada: sem saldo." : "Fonte C desligada: saldo de \(Fmt.time(model.credits.balance!.fetchedAt, now: now)).")
                    .font(.caption).foregroundColor(.secondary)
            } else if let f = model.credits.failure {
                let since = model.credits.balance.map { " · desatualizado desde \(Fmt.time($0.fetchedAt, now: now))" } ?? ""
                Text(creditsFailureText(f) + since).font(.caption).foregroundColor(.orange)
            }
        }
    }

    /// Compact API line; the full panel is its own window.
    private var apiSummary: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("API Anthropic").font(.subheadline)
                Spacer()
                if let b = model.apiReport.balance, let c = model.apiReport.currency {
                    Text(ApiBar.text(model.apiReport, stale: model.apiStale)).font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundColor(model.toneColor(model.apiTone)).help(ApiFormat.money(b, code: c))
                } else {
                    Text("indisponível").font(.subheadline).foregroundColor(.secondary)
                }
            }
            let (t, c) = ApiPanelText.state(model)
            HStack {
                Text(t).font(.caption).foregroundColor(c)
                Spacer()
                Button("Abrir painel da API") { openWindow(id: "api"); NSApp.activate(ignoringOtherApps: true) }.controlSize(.small)
            }
        }
    }

    private func creditsFailureText(_ f: ProviderError) -> String {
        switch f {
        case .sessionExpired: return "Saldo: sessão expirada"
        case .endpointChanged(let m): return "Saldo: o endpoint de créditos mudou (\(m))"
        case .offline: return "Saldo: sem conexão"
        case .message(let m): return m
        default: return "Saldo: consulta falhou"
        }
    }

    private var offMacText: String {
        switch model.dashboard.offMac.status {
        case .unavailableWithoutEndpoint: return "Indisponível sem a fonte C"
        case .insufficient(let h, let n): return "calibrando (\(h)/\(n))"
        case .ok: return "+\(Int((model.dashboard.offMacPoints24h ?? 0).rounded())) pts (estimado)"
        }
    }

    private var header: some View {
        HStack {
            Text("YACW").font(.headline)
            Spacer()
            statusChip
        }
    }

    private var statusChip: some View {
        let (text, color): (String, Color) = {
            if model.demoMode { return ("demonstração · dados fictícios", .purple) }
            switch model.state.status {
            case .ok(let k): return ("ok · \(k == .statusLine ? "Claude Code (B)" : "conta (C)")", .green)
            case .stale(_, let age): return ("desatualizado · \(Fmt.duration(age))", .orange)
            case .estimated: return ("estimado", .orange)
            case .error(let m): return ("erro · \(m)", .red)
            }
        }()
        return Text(text).font(.caption).foregroundColor(color).lineLimit(1)
    }

    /// Every state of source C is spelled out; none is silent.
    @ViewBuilder private func endpointBlock(now: Date) -> some View {
        switch model.state.endpoint {
        case .off:
            EmptyView()
        case .active(let t):
            Text("Fonte C ativa · consultada \(Fmt.time(t, now: now))").font(.caption).foregroundColor(.green)
        case .sessionExpired(let m):
            VStack(alignment: .leading, spacing: 4) {
                Text("Fonte C: sessão expirada ou sem login (\(m)). Usando a fonte B.").font(.caption).foregroundColor(.red)
                Button("Entrar de novo") { openLogin() }.controlSize(.small)
            }
        case .endpointChanged(let m):
            Text("Fonte C: o endpoint mudou (\(m)). Dados da C ignorados; usando a fonte B.").font(.caption).foregroundColor(.red)
        case .offline:
            Text("Fonte C: sem conexão com claude.ai. Usando a fonte B.").font(.caption).foregroundColor(.orange)
        case .error(let m):
            Text("Fonte C: erro (\(m)). Usando a fonte B.").font(.caption).foregroundColor(.red)
        }
    }

    private func meter(_ title: String, _ w: LimitWindow, projection: ProjectionState, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(Fmt.percent(w.usedPercent)).font(.title3.monospacedDigit()).foregroundColor(levelColor(w.usedPercent))
            }
            ProgressView(value: min(w.usedPercent, 100), total: 100).tint(levelColor(w.usedPercent))
            Text("Renova \(Fmt.time(w.resetsAt, now: now)) · em \(Fmt.countdown(to: w.resetsAt, now: now))")
                .font(.caption).foregroundColor(.secondary)
            projectionLine(projection, weekly: w.kind == .sevenDay, now: now)
        }
    }

    /// `resets_at: null` from source C: legitimate, the window has not started.
    private func notStartedMeter(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("0%").font(.title3.monospacedDigit()).foregroundColor(levelColor(0))
            }
            ProgressView(value: 0, total: 100).tint(levelColor(0))
            Text("Começa na sua primeira mensagem").font(.caption).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var degradedNote: some View {
        ForEach(model.state.degraded.keys.sorted { $0.rawValue < $1.rawValue }, id: \.rawValue) { k in
            let name = k == .fiveHour ? "5h" : "semanal"
            Text("Fonte C: janela \(name) inválida (\(model.state.degraded[k] ?? "")). "
                 + (model.state.filledFromB.contains(k) ? "Usando a fonte B para ela." : "Sem dado para ela."))
                .font(.caption).foregroundColor(.orange)
        }
    }

    private func rate(_ r: Double) -> String { String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",") + "%/h" }

    @ViewBuilder private func projectionLine(_ p: ProjectionState, weekly: Bool, now: Date) -> some View {
        projectionText(p, weekly: weekly, now: now).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func projectionText(_ p: ProjectionState, weekly: Bool, now: Date) -> some View {
        switch p {
        case .ready(let pr):
            if pr.warn, let eta = pr.exhaustsAt {
                Text("Ritmo \(rate(pr.ratePerHour)) · esgota ~\(Fmt.time(eta, now: now))").font(.caption).foregroundColor(.orange)
            } else {
                Text(pr.ratePerHour <= 0 ? "Sem consumo recente"
                     : (pr.exhaustsAt == nil ? "Ritmo \(rate(pr.ratePerHour)) · dura até a renovação" : "Ritmo \(rate(pr.ratePerHour))"))
                    .font(.caption).foregroundColor(.secondary)
            }
        case .collecting(let n):
            Text("Projeção: \(n) amostra(s) nos últimos 30 min, preciso de 2 com 5 min de intervalo. A fonte B só amostra quando o Claude Code responde.")
                .font(.caption).foregroundColor(.secondary)
        case .staleSource:
            Text("Projeção indisponível: fonte desatualizada.").font(.caption).foregroundColor(.secondary)
        case .tooEarly(let elapsed, let need):
            Text((weekly ? "Projeção semanal em " : "Projeção em ") + Fmt.duration(need - elapsed)).font(.caption).foregroundColor(.secondary)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder private func estimateBlock(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sem porcentagem real").font(.subheadline)
            if let e = model.state.estimatedWindow {
                Text("Janela de 5h estimada (só uso deste Mac): renova ~\(Fmt.time(e.end, now: now)), em \(Fmt.countdown(to: e.end, now: now)).")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Text("Nenhuma janela de 5h ativa nos logs locais. Abra o Claude Code para o statusLine gravar os limites.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).font(.subheadline); Spacer(); Text(v).font(.subheadline.monospacedDigit()).foregroundColor(.secondary).multilineTextAlignment(.trailing) }
    }

    /// Yellow after 15 min, red after 60 min without a new reading.
    private func updatedColor(_ updated: Date?, now: Date) -> Color {
        guard let updated else { return .secondary }
        let age = now.timeIntervalSince(updated)
        return age > 3600 ? .red : (age > 900 ? Color(nsColor: .systemYellow) : .secondary)
    }

    /// Text field that flags a URL that would be rejected (wrong host or path) instead of failing silently later.
    private func urlField(_ title: String, _ text: Binding<String>, required: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(title, text: text).textFieldStyle(.roundedBorder).font(.caption)
            if !text.wrappedValue.isEmpty && EndpointURL.validate(text.wrappedValue) == nil {
                Text("URL inválida: precisa ser https://claude.ai/api/organizations/…").font(.caption2).foregroundColor(.red)
            } else if required && text.wrappedValue.isEmpty {
                Text("Cole a URL da chamada de uso (veja o README).").font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    /// Settings of the API source and of the menu bar alternation.
    @ViewBuilder private var apiSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("ID da organização (Console)", text: $model.apiOrgId).textFieldStyle(.roundedBorder).font(.caption)
            if !model.apiOrgId.isEmpty && !ApiEndpoint.isValidOrgId(model.apiOrgId) {
                Text("ID inválido: só letras, números, - e _.").font(.caption2).foregroundColor(.red)
            }
            Button("Entrar no Console (platform.claude.com)") { openWindow(id: "login-api"); NSApp.activate(ignoringOtherApps: true) }.controlSize(.small)
            Stepper("Ler o saldo a cada \(model.apiIntervalMin) min", value: $model.apiIntervalMin, in: 1...120).font(.caption)
            Picker("Barra de menu", selection: $model.barPin) {
                Text("Alternar").tag(BarPin.auto); Text("Claude").tag(BarPin.claude); Text("API").tag(BarPin.api)
            }.pickerStyle(.segmented).font(.caption)
            if model.barPin == .auto {
                Stepper("Alternar a cada \(model.barRotationSeconds) s", value: $model.barRotationSeconds, in: 2...60).font(.caption)
            }
            Toggle("API: alerta fixa a barra na API", isOn: $model.apiAlertEnabled).font(.caption)
            Stepper("API: crítico (vermelho) se a previsão < \(Int(model.apiAlertDays)) dias", value: $model.apiAlertDays, in: 0...60).font(.caption)
            Stepper("API: crítico (vermelho) se o saldo < \(Int(model.apiAlertBalance))", value: $model.apiAlertBalance, in: 0...1000, step: 1).font(.caption)
            Stepper("API: previsão amarela abaixo de \(Int(model.apiYellowDays)) dias", value: $model.apiYellowDays, in: 0...60).font(.caption)
            Stepper("API: saldo amarelo abaixo de \(Int(model.apiYellowBalance))", value: $model.apiYellowBalance, in: 0...1000).font(.caption)
            Text("0 desliga a regra correspondente.").font(.caption2).foregroundColor(.secondary)
        }
        .padding(.leading, 12)
    }

    /// Folder of the daily consumption files (read-only) and how they are read.
    @ViewBuilder private var consumptionSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Consumo por agente (arquivos locais, somente leitura)").font(.caption.weight(.semibold))
            HStack {
                TextField("Pasta com os arquivos de consumo", text: $model.consumptionDir).textFieldStyle(.roundedBorder).font(.caption)
                Button("Escolher…") { model.chooseConsumptionFolder() }.controlSize(.small)
            }
            TextField("Padrão do nome (ex.: consumption_*.md)", text: $model.consumptionPattern).textFieldStyle(.roundedBorder).font(.caption)
            Stepper("Desatualizado após \(Int(model.consumptionStaleHours)) h", value: $model.consumptionStaleHours, in: 1...48).font(.caption)
            Toggle("Calibrar custos pelo saldo", isOn: $model.calibrateByBalance).font(.caption)
            Stepper("Avisar sem arquivo do dia UTC após \(Int(model.consumptionMissingHours)) h", value: $model.consumptionMissingHours, in: 1...23).font(.caption)
        }
        .padding(.top, 2)
    }

    /// OUTPUT: the only file the app writes outside its own folder. Same look as the consumption group.
    @ViewBuilder private var exportSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SAÍDA · Exportar saldo da API (o YACW escreve um arquivo)").font(.caption.weight(.semibold))
            HStack {
                TextField("Pasta de exportação (vazio = desligada)", text: $model.apiExportDir).textFieldStyle(.roundedBorder).font(.caption)
                Button("Escolher…") { model.chooseExportFolder() }.controlSize(.small)
            }
            TextField("Nome do arquivo (padrão yacw_balance.md)", text: $model.apiExportName).textFieldStyle(.roundedBorder).font(.caption)
            Text("JSON em arquivo .md, só saldo e previsão. Fica na sua pasta e pode ser sincronizado por ferramentas de terceiros (ex.: Obsidian Sync). O app não cria pastas e só grava com a fonte API ligada.")
                .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = model.apiExportError { Text(e).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.top, 2)
    }

    private func openLogin() { openWindow(id: "login"); NSApp.activate(ignoringOtherApps: true) }

    /// Always visible: last update, refresh, extended panel, quit.
    private func bottomBar(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.state.updatedAt.map { "Atualizado \(Fmt.time($0, now: now))" } ?? "Sem atualização")
                    .font(.caption).foregroundColor(updatedColor(model.state.updatedAt, now: now))
                Spacer()
                if model.refreshing { ProgressView().controlSize(.small) }
                Button("Atualizar") { model.refreshNow(manual: true) }.controlSize(.small).disabled(model.refreshing)
            }
            if let m = model.refreshMessage { Text(m).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Abrir painel estendido") { openWindow(id: "extended"); NSApp.activate(ignoringOtherApps: true) }
                Spacer()
                Button("Sair") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
    }

    /// Scrolls with the rest of the content.
    private var settingsBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            DisclosureGroup("Configurações", isExpanded: $showSettings) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Fonte C: conta claude.ai (login neste app)", isOn: $model.sourceCEnabled).font(.caption).disabled(model.demoMode)
                    if model.sourceCEnabled && !model.demoMode {
                        urlField("URL de uso (https://claude.ai/api/organizations/…/usage)", $model.usageURLText, required: true)
                        urlField("URL de créditos (vazia = derivada da URL de uso)", $model.creditsURLText, required: false)
                        Button("Entrar / entrar de novo no claude.ai") { openLogin() }.controlSize(.small)
                    }
                    DisclosureGroup("API Anthropic", isExpanded: $showApiSettings) {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Fonte API Anthropic (créditos, login no Console)", isOn: $model.apiEnabled).font(.caption)
                            if model.apiEnabled { apiSettings }
                            consumptionSettings
                            exportSettings
                        }
                        .padding(.top, 4)
                    }
                    Toggle("Modo demonstração (dados fictícios, sem rede)", isOn: $model.demoMode).font(.caption)
                    Toggle("Mostrar prefixo na barra de menu", isOn: $model.showPrefix).font(.caption)
                    if model.showPrefix {
                        Picker("Prefixo", selection: $model.prefixName) {
                            Text("Claude").tag("Claude"); Text("YACW").tag("YACW")
                        }.pickerStyle(.segmented).font(.caption).frame(width: 200)
                    }
                    Toggle("Mostrar saldo na barra", isOn: $model.showBalanceInBar).font(.caption)
                    Stepper("Saldo Claude amarelo abaixo de \(Int(model.creditsYellow))", value: $model.creditsYellow, in: 1...1000, step: 5)
                        .font(.caption).onChange(of: model.creditsYellow) { _, v in if model.creditsRed > v { model.creditsRed = v } }
                    Stepper("Saldo Claude vermelho abaixo de \(Int(model.creditsRed))", value: $model.creditsRed, in: 0...1000, step: 5)
                        .font(.caption).onChange(of: model.creditsRed) { _, v in if model.creditsYellow < v { model.creditsYellow = v } }
                    Toggle("Iniciar no login", isOn: Binding(get: { model.loginItemEnabled }, set: { model.toggleLoginItem($0) }))
                        .toggleStyle(.checkbox).font(.caption)
                    Button("Exportar CSV…") { model.exportCSV() }.controlSize(.small)
                }
                .padding(.top, 4)
            }
            .font(.caption)
            if let n = model.notice { Text(n).font(.caption).foregroundColor(.red) }
            if let w = model.state.pricingWarning { Text(w).font(.caption).foregroundColor(.orange) }
        }
    }
}

private struct PopoverHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
