import Foundation
import HeadroomCore

/// Minute history and the Ask box.
extension AppModel {
    /// Collects a minute of samples and writes one condensed row when the minute turns.
    func recordMinute(_ snapshot: Snapshot) {
        guard recordsHistory, let history else { return }
        let minute = Self.minuteStart(snapshot.system.timestamp)
        if let first = minuteSnapshots.first, Self.minuteStart(first.system.timestamp) != minute {
            let row = MinuteRow(minute: Self.minuteStart(first.system.timestamp), snapshots: minuteSnapshots)
            minuteSnapshots.removeAll()
            let prune = Date().timeIntervalSince(lastPrune) > 3_600
            if prune { lastPrune = Date() }
            let today = Calendar.current.startOfDay(for: Date())
            Task.detached(priority: .utility) { [self] in
                if let row { history.record(row) }
                if prune { history.prune() }
                let moments = history.moments(since: today)
                await MainActor.run { self.moments = moments }
            }
        }
        minuteSnapshots.append(snapshot)
    }

    static func minuteStart(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    public func ask(_ text: String) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAsking else { return }
        askDraft = ""
        guard let backend = DiagnosisService.backend() else {
            askTurns.append(AskTurn(question: question, error: DiagnosisError.noBackend.localizedDescription))
            return
        }
        let earlier = askTurns
        let turn = AskTurn(question: question)
        askTurns.append(turn)
        isAsking = true
        defer { isAsking = false }
        var result = turn
        do {
            result.answer = try await DiagnosisService.ask(
                question: question, conversation: earlier, history: history, snapshot: snapshot, disk: diskReport,
                effort: DiagnosisSettings().askEffort, backend: backend)
        } catch {
            result.error = error.localizedDescription
        }
        if let index = askTurns.firstIndex(where: { $0.id == turn.id }) { askTurns[index] = result }
        // A short memory keeps the prompt small; older turns rarely matter for "why is it slow".
        if askTurns.count > 6 { askTurns.removeFirst(askTurns.count - 6) }
    }

    public func clearConversation() {
        askTurns.removeAll()
        page = .overview
    }

    /// Opens the conversation on a question about one slow moment.
    public func ask(about moment: SlowMoment) {
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        page = .ask
        Task { await ask("Why was it slow at \(time.string(from: moment.start))?") }
    }
}
