import Foundation
import HeadroomCore
import UserNotifications

/// The disk janitor: scan, ask Claude, pick, confirm, clean. Nothing is removed without the confirm step,
/// except by the daily clean, which the person switches on with a confirm of its own.
extension AppModel {
    public var isScanning: Bool { scanProgress != nil }

    public var selectedItems: [CleanupItem] {
        diskReport?.items.filter { selection.contains($0.id) && $0.safety != .keep } ?? []
    }

    public var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    public var advicePicks: [String: String] {
        guard let cleanupAdvice, let diskReport else { return [:] }
        return Dictionary(cleanupAdvice.validated(against: diskReport).map { ($0.id, $0.why) }, uniquingKeysWith: { first, _ in first })
    }

    public func scanDisk() {
        guard scanProgress == nil, cleaning == nil else { return }
        scanProgress = ScanProgress(done: 0, total: 1, current: "")
        cleanResult = nil
        let settings = self.settings
        // The model lives as long as the app, so holding it here is fine.
        Task.detached(priority: .utility) { [self] in
            let report = Janitor.scan(settings: settings) { progress in
                Task { @MainActor in
                    // Ignore updates that arrive after the scan finished.
                    guard let current = self.scanProgress, progress.done >= current.done else { return }
                    self.scanProgress = progress
                }
            }
            report.save()
            await finishScan(report)
        }
    }

    /// Keeps the numbers fresh while space is low: at most once a day, at low disk priority. Only after the
    /// user scanned once, so macOS's prompt for access to Documents never appears out of nowhere.
    func considerDiskScan(_ snapshot: Snapshot) {
        guard isBundled, snapshot.system.diskFreeFraction < 0.15, scanProgress == nil, cleaning == nil,
              let report = diskReport, Date().timeIntervalSince(report.scannedAt) > 86_400 else { return }
        scanDisk()
    }

    func finishScan(_ report: DiskReport) {
        diskReport = report
        scanProgress = nil
        selection = selection.filter { report.item($0).map { $0.safety != .keep } ?? false }
        if let advice = cleanupAdvice, advice.validated(against: report).isEmpty { cleanupAdvice = nil }
    }

    public func adviseCleanup() async {
        guard let diskReport, !isAdvising else { return }
        guard let backend = DiagnosisService.backend() else {
            adviceError = DiagnosisError.noBackend.localizedDescription
            return
        }
        isAdvising = true
        adviceError = nil
        defer { isAdvising = false }
        do {
            cleanupAdvice = try await DiagnosisService.adviseCleanup(report: diskReport, effort: DiagnosisSettings().manualEffort,
                                                                     backend: backend)
        } catch {
            adviceError = error.localizedDescription
        }
    }

    public func selectAdvice() {
        selection = Set(advicePicks.keys)
        confirmingClean = false
    }

    public func selectAll(_ safety: CleanupSafety) {
        selection.formUnion(diskReport?.items(safety).map(\.id) ?? [])
        confirmingClean = false
    }

    public func deselectAll(_ safety: CleanupSafety) {
        selection.subtract(diskReport?.items(safety).map(\.id) ?? [])
        confirmingClean = false
    }

    public func toggle(_ item: CleanupItem) {
        guard item.safety != .keep else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
        confirmingClean = false
    }

    /// Runs after the user confirmed in the UI.
    public func cleanSelected() {
        clean(selectedItems, automatic: false)
    }

    private func clean(_ items: [CleanupItem], automatic: Bool) {
        guard !items.isEmpty, cleaning == nil, scanProgress == nil else { return }
        cleaning = (0, items.count)
        cleanResult = nil
        Task.detached(priority: automatic ? .utility : .userInitiated) { [self] in
            let result = Janitor.clean(items) { done, total in
                Task { @MainActor in
                    guard self.cleaning != nil else { return }
                    self.cleaning = (done, total)
                }
            }
            await finishClean(result, of: items, automatic: automatic)
        }
    }

    // MARK: The daily clean

    /// What the daily clean would take from the scan at hand.
    public var autoCleanPicks: [CleanupItem] {
        diskReport.map { AutoClean.picks($0, now: Date()) } ?? []
    }

    /// The person's yes: from now on what is safe goes once a day, starting now.
    public func turnOnAutoClean() {
        confirmingAutoClean = false
        settings.autoClean = true
        lastAutoClean = nil
    }

    public func turnOffAutoClean() {
        confirmingAutoClean = false
        settings.autoClean = false
    }

    /// Once a day: scan, then remove what `AutoClean` picks from that scan. Only the installed app does this.
    func considerAutoClean() {
        guard actsOnProcesses else { return }
        let busy = scanProgress != nil || cleaning != nil || confirmingClean || slowSince != nil || !holds.isEmpty
        switch AutoClean.next(enabled: settings.cleansUp, lastRun: lastAutoClean, report: diskReport, busy: busy, now: Date()) {
        case .wait:
            break
        case .scan:
            scanDisk()
        case .clean(let items):
            lastAutoClean = Date()
            lastAutoCleanBytes = 0
            clean(items, automatic: true)
        }
    }

    /// Says once what the daily clean freed, if it was worth saying.
    private func notifyCleaned(_ items: [CleanupItem], bytes: UInt64) {
        guard isBundled, bytes >= 1_073_741_824 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Freed \(Format.bytes(bytes))"
        content.body = "Removed \(AutoClean.describe(items)). Branches and commits stay."
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            try? await center.add(UNNotificationRequest(identifier: "cleaned", content: content, trigger: nil))
        }
    }

    func finishClean(_ result: CleanResult, of items: [CleanupItem] = [], automatic: Bool = false) {
        cleaning = nil
        confirmingClean = false
        cleanResult = result
        let removed = Set(result.outcomes.filter(\.succeeded).map(\.id))
        // The sizes the scan measured, not the volume's free space, which other apps move meanwhile.
        let gone = items.filter { removed.contains($0.id) }
        let bytes = gone.reduce(0) { $0 + $1.bytes }
        if bytes > 0, recordsHistory, let history {
            let event = HistoryEvent(at: Date(), kind: .freed, subject: AutoClean.describe(gone), bytes: bytes)
            Task.detached(priority: .utility) { history.record(event) }
        }
        if automatic {
            lastAutoCleanBytes = bytes
            notifyCleaned(gone, bytes: bytes)
        }
        if var report = diskReport {
            report.items.removeAll { removed.contains($0.id) }
            report.freeBytes = UInt64(max(0, Int64(report.freeBytes) + result.freedBytes))
            report.save()
            diskReport = report
        }
        selection.subtract(removed)
        if result.freedBytes > 0 { show(toast: "Freed \(Format.bytes(UInt64(result.freedBytes)))") }
        Task { await refresh() }
    }

    /// For screenshots and previews.
    func setDemoDisk(_ report: DiskReport, advice: CleanupAdvice?, selection: Set<String>) {
        diskReport = report
        cleanupAdvice = advice
        self.selection = selection
    }
}
