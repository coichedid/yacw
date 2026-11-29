import Foundation
import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import YACWCore

@MainActor
final class AppModel: ObservableObject {
    @Published var state = MeterState()
    @Published var dashboard = Dashboard()
    @Published var loginItemEnabled = false
    @Published var notice: String?
    @Published var refreshMessage: String?
    @Published var refreshing = false
    @Published var sourceCEnabled: Bool { didSet { applySourceC() } }
    /// Text of the menu bar prefix: "Claude" (default) or "YACW".
    @Published var prefixName: String { didSet { UserDefaults.standard.set(prefixName, forKey: "prefixName") } }
    @Published var showPrefix: Bool { didSet { UserDefaults.standard.set(showPrefix, forKey: "showPrefix") } }
    /// Origin filter of the extended panel (nil = all).
    @Published var originFilter: SessionOrigin? {
        didSet { UserDefaults.standard.set(originFilter?.rawValue, forKey: "originFilter"); recomputeDashboard() }
    }
    @Published var credits = CreditsState()
    /// Account endpoint URLs pasted by the user (UserDefaults only). Empty credits URL = derived from the usage URL.
    @Published var usageURLText: String { didSet { UserDefaults.standard.set(usageURLText, forKey: "usageURL") } }
    @Published var creditsURLText: String { didSet { UserDefaults.standard.set(creditsURLText, forKey: "creditsURL") } }
    /// Synthetic data only (no ~/.claude, no network): `--demo` launch argument or the Settings switch.
    @Published var demoMode: Bool { didSet { UserDefaults.standard.set(demoMode, forKey: "demoMode"); applyDemo() } }
    @Published var showBalanceInBar: Bool { didSet { UserDefaults.standard.set(showBalanceInBar, forKey: "showBalanceInBar") } }
    /// Balance colors: yellow below `creditsYellow`, red below `creditsRed` (account currency units).
    @Published var creditsYellow: Double { didSet { UserDefaults.standard.set(creditsYellow, forKey: "creditsYellow") } }
    @Published var creditsRed: Double { didSet { UserDefaults.standard.set(creditsRed, forKey: "creditsRed") } }
    @Published var period: DashboardPeriod { didSet { UserDefaults.standard.set(period.rawValue, forKey: "period"); recomputeDashboard() } }

    // MARK: API Anthropic source (credit balance from platform.claude.com; off by default)
    @Published var apiEnabled: Bool { didSet { UserDefaults.standard.set(apiEnabled, forKey: "apiEnabled"); applyApi() } }
    /// Organization id typed by the user (UserDefaults only; never logged or written to the snapshot file).
    @Published var apiOrgId: String { didSet { UserDefaults.standard.set(apiOrgId, forKey: "apiOrgId") } }
    /// Read interval in minutes (default 5, minimum 1).
    @Published var apiIntervalMin: Int {
        didSet {
            let c = max(1, apiIntervalMin); if c != apiIntervalMin { apiIntervalMin = c; return }
            UserDefaults.standard.set(c, forKey: "apiIntervalMin")
            Task { await apiServiceIfNeeded()?.setInterval(Double(c) * 60) }
        }
    }
    /// Seconds each view stays in the menu bar while alternating (default 6).
    @Published var barRotationSeconds: Int {
        didSet { UserDefaults.standard.set(barRotationSeconds, forKey: "barRotationSeconds"); updateBarView() }
    }
    @Published var barPin: BarPin { didSet { UserDefaults.standard.set(barPin.rawValue, forKey: "barPin"); restartRotation(); updateBarView() } }
    @Published var apiAlertEnabled: Bool { didSet { UserDefaults.standard.set(apiAlertEnabled, forKey: "apiAlertEnabled"); updateBarView() } }
    @Published var apiAlertDays: Double { didSet { UserDefaults.standard.set(apiAlertDays, forKey: "apiAlertDays"); updateBarView() } }
    @Published var apiAlertBalance: Double { didSet { UserDefaults.standard.set(apiAlertBalance, forKey: "apiAlertBalance"); updateBarView() } }
    /// Yellow ("atenção") limits of the API figures; independent of the Claude balance thresholds. 0 disables a rule.
    @Published var apiYellowDays: Double { didSet { UserDefaults.standard.set(apiYellowDays, forKey: "apiYellowDays") } }
    @Published var apiYellowBalance: Double { didSet { UserDefaults.standard.set(apiYellowBalance, forKey: "apiYellowBalance") } }
    /// Hours after 00:00 UTC without a file of the current UTC day before the panel warns (default 3).
    @Published var consumptionMissingHours: Double { didSet { UserDefaults.standard.set(consumptionMissingHours, forKey: "consumptionMissingHours") } }
    @Published var apiState = ApiServiceState()
    @Published var apiReport = ApiReport()
    @Published var barView: BarView = .claude
    // MARK: Consumption files (read-only local folder; Phase B)
    /// Folder chosen by the user (no default) and the file-name pattern; the app only reads from there.
    @Published var consumptionDir: String { didSet { UserDefaults.standard.set(consumptionDir, forKey: "consumptionDir"); reconfigureConsumption(); exportSettingsChanged() } }
    @Published var consumptionPattern: String { didSet { UserDefaults.standard.set(consumptionPattern, forKey: "consumptionPattern"); reconfigureConsumption(); exportSettingsChanged() } }
    // MARK: Balance export (OUTPUT: the only place the app writes outside its own support folder)
    /// Folder chosen by the user; empty = export off (default). Never created by the app.
    @Published var apiExportDir: String { didSet { UserDefaults.standard.set(apiExportDir, forKey: "apiExportDir"); exportSettingsChanged() } }
    @Published var apiExportName: String { didSet { UserDefaults.standard.set(apiExportName, forKey: "apiExportName"); exportSettingsChanged() } }
    /// Validation or write error, shown in the settings group (never contains a path).
    @Published var apiExportError: String?
    private var exportTracker = ApiExportTracker()
    private var exportSettingsPending = false
    private var exportDebounce: Task<Void, Never>?
    /// Hours after which a file that can still change (partial / current UTC day) is flagged "desatualizado".
    @Published var consumptionStaleHours: Double { didSet { UserDefaults.standard.set(consumptionStaleHours, forKey: "consumptionStaleHours") } }
    /// Off by default: multiplies the estimated costs by the latest balance-calibration factor.
    @Published var calibrateByBalance: Bool { didSet { UserDefaults.standard.set(calibrateByBalance, forKey: "calibrateByBalance") } }
    @Published var consumptionState = ConsumptionState()
    let apiPricing: ApiPricing
    private let consumptionService = ConsumptionService()
    private var lastConsumptionRead: Date?

    private var apiService: ApiBalanceService?
    private var rotationTask: Task<Void, Never>?

    private let coordinator: UpdateCoordinator
    private let endpoint: UsageEndpointProvider
    private let creditsService: CreditsService
    private let history: HistoryStore?
    private let pricing: PricingTable
    private var messageTask: Task<Void, Never>?

    init() {
        AppPaths.migrateLegacy()      // moves the pre-rename support folder (state.json, history…) once
        let loaded = try? PricingTable.load()
        pricing = loaded ?? PricingTable(source: "", fetchedOn: "", models: [:])
        if loaded == nil { notice = "Tabela de preços não encontrada no app: custos indisponíveis. Reinstale o YACW." }
        history = try? SQLiteHistoryStore()
        sourceCEnabled = UserDefaults.standard.bool(forKey: "sourceCEnabled")          // off by default
        prefixName = UserDefaults.standard.string(forKey: "prefixName") == "YACW" ? "YACW" : "Claude"
        showPrefix = UserDefaults.standard.object(forKey: "showPrefix") as? Bool ?? true     // on by default
        originFilter = UserDefaults.standard.string(forKey: "originFilter").flatMap(SessionOrigin.init(rawValue:))
        usageURLText = UserDefaults.standard.string(forKey: "usageURL") ?? ""
        creditsURLText = UserDefaults.standard.string(forKey: "creditsURL") ?? ""
        demoMode = CommandLine.arguments.contains("--demo") || UserDefaults.standard.bool(forKey: "demoMode")
        showBalanceInBar = UserDefaults.standard.bool(forKey: "showBalanceInBar")          // off by default
        creditsYellow = UserDefaults.standard.object(forKey: "creditsYellow") as? Double ?? 25
        creditsRed = UserDefaults.standard.object(forKey: "creditsRed") as? Double ?? 10
        // Last known balance survives restarts so the popover is never blank (an amount, no credential).
        let ud = UserDefaults.standard
        let lastBalance = ud.string(forKey: "creditsCurrency").map {
            CreditBalance(currency: $0, amount: ud.double(forKey: "creditsAmount"), fetchedAt: Date(timeIntervalSince1970: ud.double(forKey: "creditsAt")))
        }
        creditsService = CreditsService(initial: lastBalance) {
            guard let url = ClaudeWebSession.configuredURL(credits: true) else {
                throw ProviderError.message("URL de créditos não configurada (Configurações)")
            }
            return try await ClaudeWebSession.shared.fetchUsage(url: url, label: "credits")
        }
        credits = CreditsState(balance: lastBalance)
        period = DashboardPeriod(rawValue: UserDefaults.standard.string(forKey: "period") ?? "") ?? .days30
        let u = UserDefaults.standard
        apiEnabled = u.bool(forKey: "apiEnabled")                                         // off by default
        apiOrgId = u.string(forKey: "apiOrgId") ?? ""
        apiIntervalMin = max(1, u.object(forKey: "apiIntervalMin") as? Int ?? 5)
        barRotationSeconds = max(2, u.object(forKey: "barRotationSeconds") as? Int ?? 6)
        barPin = u.string(forKey: "barPin").flatMap(BarPin.init(rawValue:)) ?? .auto
        apiAlertEnabled = u.object(forKey: "apiAlertEnabled") as? Bool ?? true
        apiAlertDays = u.object(forKey: "apiAlertDays") as? Double ?? 3
        apiAlertBalance = u.object(forKey: "apiAlertBalance") as? Double ?? 5
        apiYellowDays = u.object(forKey: "apiYellowDays") as? Double ?? 7
        apiYellowBalance = u.object(forKey: "apiYellowBalance") as? Double ?? 10
        consumptionMissingHours = u.object(forKey: "consumptionMissingHours") as? Double ?? 3
        consumptionDir = u.string(forKey: "consumptionDir") ?? ""
        consumptionPattern = u.string(forKey: "consumptionPattern") ?? "consumption_*.md"
        apiExportDir = u.string(forKey: "apiExportDir") ?? ""
        apiExportName = u.string(forKey: "apiExportName") ?? ApiExport.defaultFileName
        consumptionStaleHours = u.object(forKey: "consumptionStaleHours") as? Double ?? 2
        calibrateByBalance = u.bool(forKey: "calibrateByBalance")
        apiPricing = (try? ApiPricing.load()) ?? ApiPricing()

        // Source C: opt-in. The transport runs a same-origin fetch inside the app's WKWebView (see WebSession).
        endpoint = UsageEndpointProvider(isEnabled: false) {
            guard let url = ClaudeWebSession.configuredURL(credits: false) else {
                throw ProviderError.message("URL da fonte C não configurada (Configurações)")
            }
            return try await ClaudeWebSession.shared.fetchUsage(url: url)
        }
        coordinator = UpdateCoordinator(
            entries: [.init(endpoint, minInterval: UpdateCoordinator.remoteMinGap, isRemote: true), .init(StatuslineProvider())],
            history: history, pricing: pricing)
        coordinator.onAlerts = { alerts in Notifier.send(alerts) }
        coordinator.onCompare = { CompareLog.append($0) }
        endpoint.isEnabled = sourceCEnabled
        loginItemEnabled = SMAppService.mainApp.status == .enabled
        Notifier.requestAuthorization()
        if demoMode { loadDemo() } else { startPolling() }
        applyApi()
        reconfigureConsumption()
        // No export here: the first one runs after the first fetch attempt, when the stored snapshots are loaded
        // (an empty state must never overwrite a good file after a restart).
    }

    private func startPolling() {
        let hist = history, pr = pricing
        coordinator.start { [model = self] st in
            Task { @MainActor in
                let p = model.period, o = model.originFilter
                let dash = await Task.detached { Dashboard.make(state: st, history: hist, pricing: pr, period: p, origin: o) }.value
                model.state = st; model.dashboard = dash
                await model.updateCredits(force: false)
                await model.updateApi(force: false)
                await model.updateConsumption(force: false)
            }
        }
    }

    private var demoMeta: [String: SessionMeta] = [:]

    private func loadDemo() {
        let d = DemoData.make(pricing: pricing)
        demoMeta = d.meta
        state = d.state; credits = d.credits
        if apiEnabled { loadApiDemo() }
        dashboard = Dashboard.make(state: d.state, history: nil, pricing: pricing, period: period, origin: originFilter, meta: d.meta)
    }

    /// Switching demo on stops all polling (no reads of local logs, no network); switching it off resumes normal operation.
    private func applyDemo() {
        if demoMode {
            coordinator.stop(); loadDemo()
        } else {
            state = MeterState(); dashboard = Dashboard(); demoMeta = [:]
            credits = CreditsState(balance: storedBalance())
            startPolling()
        }
        applyApi()
    }

    // MARK: API source
    /// Created only when the source is on and not in demo mode: nothing touches the support folder otherwise.
    private func apiServiceIfNeeded() -> ApiBalanceService? {
        guard apiEnabled, !demoMode else { return nil }
        if apiService == nil {
            apiService = ApiBalanceService(store: ApiSnapshotStore(), interval: Double(apiIntervalMin) * 60) {
                guard let url = ApiEndpoint.creditsURL(orgId: UserDefaults.standard.string(forKey: "apiOrgId") ?? "") else {
                    throw ProviderError.message("ID da organização não configurado (Configurações)")
                }
                return try await ClaudeWebSession.platform.fetchUsage(url: url, label: "api-credits")
            }
        }
        return apiService
    }

    private func loadApiDemo() {
        let st = ApiServiceState(snapshots: DemoData.apiSnapshots())
        apiState = st; apiReport = ApiAnalysis.report(st.snapshots, now: Date()); updateBarView()
        var c = ConsumptionState(); c.availability = .ok; c.scannedAt = Date(); c.days = DemoData.consumptionDays()
        consumptionState = c
    }

    // MARK: Consumption files
    var consumptionConfigured: Bool { !consumptionDir.trimmingCharacters(in: .whitespaces).isEmpty }

    private func reconfigureConsumption() {
        guard !demoMode else { return }
        let d = consumptionDir, p = consumptionPattern
        Task {
            await consumptionService.configure(dir: d, pattern: p)
            await updateConsumption(force: true)
        }
    }

    /// Re-reads the folder at most once a minute (modification times keep unchanged files from being parsed again).
    func updateConsumption(force: Bool) async {
        guard !demoMode, consumptionConfigured else {
            if !demoMode, !consumptionState.days.isEmpty || consumptionState.availability != .notConfigured { consumptionState = ConsumptionState() }
            return
        }
        if !force, let t = lastConsumptionRead, Date().timeIntervalSince(t) < 60 { return }
        lastConsumptionRead = Date()
        consumptionState = await consumptionService.refresh()
    }

    // MARK: Balance export
    /// Any export setting (or the consumption folder / pattern) changed: re-validate and write at once. Debounced so a folder
    /// typed character by character never writes into half-typed paths.
    private func exportSettingsChanged() {
        exportSettingsPending = true
        exportDebounce?.cancel()
        exportDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { self?.exportBalance() }
        }
    }

    /// Evaluated after every fetch attempt and after a settings change. Never throws, never logs a path: errors go to
    /// `apiExportError`. Does nothing with the API source off or in demo mode (synthetic data never leaves the app).
    func exportBalance() {
        guard apiEnabled, !demoMode else { apiExportError = nil; return }
        let dir = apiExportDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else { apiExportError = nil; return }                      // empty folder = export off
        if let issue = ApiExport.validate(fileName: apiExportName, exportDir: dir, consumptionDir: consumptionDir, consumptionPattern: consumptionPattern) {
            apiExportError = issue.message; return
        }
        let now = Date()
        let doc = ApiExportDocument.make(state: apiState, report: ApiAnalysis.report(apiState.snapshots, now: now),
                                         staleAfter: Double(apiIntervalMin) * 60 * 3, now: now)
        guard exportTracker.shouldWrite(doc, settingsChanged: exportSettingsPending, now: now) else { return }
        if let err = ApiExport.write(doc.jsonData(), dir: dir, fileName: apiExportName) { apiExportError = err.message; return }
        exportTracker.recordWrite(doc, at: now); exportSettingsPending = false; apiExportError = nil
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.canCreateDirectories = false
        panel.prompt = "Escolher"; panel.message = "Pasta onde o YACW ESCREVE o arquivo do saldo (saída)."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let u = panel.url { apiExportDir = u.path }
    }

    func chooseConsumptionFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Escolher"; panel.message = "Pasta com os arquivos de consumo (o YACW só lê)."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let u = panel.url { consumptionDir = u.path }
    }

    /// Balance calibration points (informative); the newest factor is applied to the costs only when the preference is on.
    var calibrationPoints: [CalibrationPoint] {
        ConsumptionReport.calibration(days: consumptionState.days, pricing: apiPricing, snapshots: apiState.snapshots, now: Date())
    }
    /// A single factor only makes sense without a price range; with a range the costs are left as estimated.
    var costScale: Double {
        guard calibrateByBalance, let p = calibrationPoints.first, !p.hasRange else { return 1 }
        return p.factor
    }

    /// Source switched on/off (or demo toggled): start or stop everything that belongs to it.
    private func applyApi() {
        restartRotation()
        guard apiEnabled else {
            apiState = ApiServiceState(); apiReport = ApiReport(); updateBarView(); apiExportError = nil
            if demoMode { consumptionState = ConsumptionState() }
            return
        }
        if demoMode { loadApiDemo(); return }
        guard let svc = apiServiceIfNeeded() else { return }
        Task { publishApi(await svc.state); await svc.reset(); await updateApi(force: true) }
    }

    /// After the Console login window closes.
    func apiSourceChanged() {
        guard apiEnabled, !demoMode, let svc = apiServiceIfNeeded() else { return }
        Task { await svc.reset(); await updateApi(force: true) }
    }

    func updateApi(force: Bool) async {
        guard let svc = apiServiceIfNeeded() else { return }
        publishApi(await svc.refresh(force: force))
        exportBalance()
    }

    private func publishApi(_ st: ApiServiceState) {
        apiState = st
        apiReport = ApiAnalysis.report(st.snapshots, now: Date())
        updateBarView()
    }

    /// The last known balance is kept after a failed read but flagged as stale.
    var apiStale: Bool {
        if demoMode { return false }
        if apiState.failure != nil { return true }
        guard let t = apiState.lastSuccess else { return false }
        return Date().timeIntervalSince(t) > Double(apiIntervalMin) * 60 * 3
    }

    /// Tone of the API figures (pure `ApiBar.tone`); the colors are the ones the Claude view already uses.
    var apiTone: ApiTone {
        ApiBar.tone(apiReport, stale: apiStale,
                    limits: ApiToneLimits(criticalDays: apiAlertDays, criticalBalance: apiAlertBalance, attentionDays: apiYellowDays, attentionBalance: apiYellowBalance))
    }

    /// green = `levelColor` ok, yellow = `creditsColor` yellow (system yellow), red; neutral = default text color (never green).
    func toneColor(_ t: ApiTone) -> Color {
        switch t {
        case .ok: return .green
        case .attention: return Color(nsColor: .systemYellow)
        case .critical: return .red
        case .neutral: return .primary
        }
    }

    var apiAlertActive: Bool { apiEnabled && apiAlertEnabled && ApiBar.alert(apiReport, days: apiAlertDays, balance: apiAlertBalance) }

    func updateBarView() {
        let v = ApiBar.view(now: Date(), interval: Double(barRotationSeconds), pin: barPin,
                            apiAvailable: apiEnabled && apiReport.balance != nil, alertActive: apiAlertActive)
        if v != barView { barView = v }
    }

    /// One-second wake-ups, only while the API source is on and the bar alternates; nothing runs otherwise.
    private func restartRotation() {
        rotationTask?.cancel(); rotationTask = nil
        guard apiEnabled, barPin == .auto else { return }
        rotationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.updateBarView()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func storedBalance() -> CreditBalance? {
        let ud = UserDefaults.standard
        return ud.string(forKey: "creditsCurrency").map {
            CreditBalance(currency: $0, amount: ud.double(forKey: "creditsAmount"), fetchedAt: Date(timeIntervalSince1970: ud.double(forKey: "creditsAt")))
        }
    }

    /// Credits are a second call to claude.ai through the same WebView: every 5 min, or at once on a manual refresh.
    /// Only while source C is on. The last known balance is kept on failure.
    func updateCredits(force: Bool) async {
        guard sourceCEnabled, !demoMode else { return }
        let st = await creditsService.refresh(force: force)
        guard st != credits else { return }
        credits = st
        if let b = st.balance {
            let ud = UserDefaults.standard
            ud.set(b.currency, forKey: "creditsCurrency"); ud.set(b.amount, forKey: "creditsAmount"); ud.set(b.fetchedAt.timeIntervalSince1970, forKey: "creditsAt")
        }
    }

    /// Flipping the switch takes effect immediately, in both directions: the provider is (de)activated, the remote
    /// backoff is cleared and a refresh runs now (C becomes the active source, or B takes over again).
    private func applySourceC() {
        UserDefaults.standard.set(sourceCEnabled, forKey: "sourceCEnabled")
        endpoint.isEnabled = sourceCEnabled
        sourceChanged()
    }

    /// After login ("Concluir") or after the switch changes: query source C now instead of waiting for the next cycle.
    func sourceChanged() {
        guard !demoMode else { return }
        coordinator.resetRemote()
        Task { await creditsService.reset(); await updateCredits(force: true) }
        refreshNow(manual: sourceCEnabled)
    }

    private func recomputeDashboard() {
        if demoMode { dashboard = Dashboard.make(state: state, history: nil, pricing: pricing, period: period, origin: originFilter, meta: demoMeta); return }
        let st = state, hist = history, pr = pricing, p = period, o = originFilter
        Task.detached { [model = self] in
            let dash = Dashboard.make(state: st, history: hist, pricing: pr, period: p, origin: o)
            await MainActor.run { model.dashboard = dash }
        }
    }

    /// Manual refresh gives feedback; with source C on it forces a new query (still >= 30s apart).
    func refreshNow(manual: Bool = false) {
        if demoMode { loadDemo(); return }
        let prevUpdated = state.updatedAt
        if manual { refreshing = true }
        Task.detached { [coordinator, history, pricing, model = self] in
            let p = await model.period, o = await model.originFilter
            let st = await coordinator.refresh(force: manual)
            if manual { await model.updateCredits(force: true); await model.updateApi(force: true); await model.updateConsumption(force: true) }
            let dash = Dashboard.make(state: st, history: history, pricing: pricing, period: p, origin: o)
            await MainActor.run {
                model.state = st; model.dashboard = dash
                if manual { model.refreshing = false; model.showRefreshResult(st, previous: prevUpdated) }
                // A throttled forced refresh retries by itself once the 30s minimum has passed.
                if manual, let wait = st.throttleRetryAfter {
                    Task { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)); model.refreshNow(manual: true) }
                }
            }
        }
    }

    private func showRefreshResult(_ st: MeterState, previous: Date?) {
        var msg = "Atualizado."
        if let n = st.throttleNote { msg = n }
        else if case .active(let t) = st.endpoint { msg = "Fonte C consultada às \(Fmt.time(t))." }
        else if st.snapshot?.source == .statusLine, let u = st.updatedAt, u == previous {
            msg = "Sem dados novos desde \(Fmt.time(u)) — a fonte B só atualiza quando o Claude Code responde neste Mac."
        }
        refreshMessage = msg
        messageTask?.cancel()
        messageTask = Task { try? await Task.sleep(nanoseconds: 10_000_000_000); if !Task.isCancelled { refreshMessage = nil } }
    }

    func setPopoverOpen(_ open: Bool) { coordinator.popoverOpen = open; if open { refreshNow() } }

    func toggleLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            notice = nil
        } catch { notice = "Início no login indisponível: \(error.localizedDescription)" }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "yacw-sessoes.csv"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Insights.csv(state.sessions).write(to: url, atomically: true, encoding: .utf8); notice = nil }
        catch { notice = "Falha ao exportar: \(error.localizedDescription)" }
    }

    /// Primary text color above the yellow threshold; yellow below `creditsYellow`, red below `creditsRed`.
    func creditsColor(_ amount: Double) -> Color {
        amount < creditsRed ? .red : (amount < creditsYellow ? Color(nsColor: .systemYellow) : .primary)
    }

    /// Label for the menu bar: "S 42% · W 18%", or an estimate when no percentage exists.
    var labelParts: [(String, Color)] {
        if apiEnabled, barView == .api, apiReport.balance != nil {
            // The label is rendered to an image, so it takes color (same as the Claude view).
            let gray = Color(white: 0.62)
            return ApiBar.apiParts(apiReport, stale: apiStale, tone: apiTone, showPrefix: showPrefix).map { ($0.text, $0.tone.map(toneColor) ?? gray) }
        }
        let ns = state.snapshot?.notStarted ?? []
        let s = state.snapshot?.fiveHour ?? (ns.contains(.fiveHour) ? LimitWindow(kind: .fiveHour, usedPercent: 0, resetsAt: .distantFuture) : nil)
        let w = state.snapshot?.sevenDay ?? (ns.contains(.sevenDay) ? LimitWindow(kind: .sevenDay, usedPercent: 0, resetsAt: .distantFuture) : nil)
        // Mid-gray reads on both light and dark menu bars (the label is rendered to a fixed, non-template image).
        let gray = Color(white: 0.62)
        let pfx = ApiBar.prefix(view: .claude, showPrefix: showPrefix, claudeName: prefixName)
        let prefix: [(String, Color)] = pfx.isEmpty ? [] : [(pfx, gray)]
        if s == nil && w == nil {
            if let e = state.estimatedWindow { return prefix + [("S ~\(Fmt.time(e.end))", gray)] }
            return prefix + [("S: — W: —", gray)]
        }
        var parts = prefix + [("S: " + (s.map { Fmt.percent($0.usedPercent) } ?? "—"), levelColor(s?.usedPercent)),
                              (" ", gray),
                              ("W: " + (w.map { Fmt.percent($0.usedPercent) } ?? "—"), levelColor(w?.usedPercent))]
        if showBalanceInBar, let b = credits.balance {
            parts += [(" ", gray), (Fmt.moneyWhole(b.amount, code: b.currency), creditsColor(b.amount))]
        }
        return parts
    }
}

/// Side-by-side percentages from source C and the statusLine file (only fresh pairs). No credentials involved.
enum CompareLog {
    static let url = AppPaths.file("compare.log")
    static func append(_ r: CompareRecord) {
        var lines = ""
        for w in r.windows {
            lines += "\(ISO8601DateFormatter().string(from: r.at)) \(w.kind == .fiveHour ? "5h" : "7d") C=\(w.c) B=\(w.b) delta=\(w.c - w.b) bAge=\(Int(r.bAge))s\n"
        }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(lines.utf8)); try? h.close() }
        else { try? lines.write(to: url, atomically: true, encoding: .utf8) }
    }
}

enum Notifier {
    static var available: Bool { Bundle.main.bundleIdentifier != nil }  // notifications need a bundle

    static func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    static func send(_ alerts: [MeterAlert]) {
        guard available else { return }
        for a in alerts {
            let c = UNMutableNotificationContent(); c.title = a.title; c.body = a.body; c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.id, content: c, trigger: nil))
        }
    }
}
