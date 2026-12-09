import HeadroomCore
import SwiftUI

/// The field at the bottom of the menu. Asking opens the conversation on its own page,
/// so answers never push the overview down.
struct AskField: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    private let placeholder = "Ask Claude about your Mac"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Lun.eyebrow)
            if rendering {
                Text(placeholder).foregroundStyle(Lun.muted)
            } else {
                TextField("", text: $model.askDraft, prompt: Text(placeholder).foregroundStyle(Lun.muted))
                    .textFieldStyle(.plain)
                    .disabled(model.isAsking)
                    .onSubmit(submit)
            }
            Spacer(minLength: 0)
            if model.isAsking {
                ProgressView().controlSize(.mini)
            } else if model.page == .overview && !model.askTurns.isEmpty {
                Button { model.page = .ask } label: {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 12))
                }
                .buttonStyle(QuietButtonStyle())
                .help("Show the conversation")
            }
        }
        .font(Lun.body)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Lun.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func submit() {
        let question = model.askDraft
        guard !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.page = .ask
        Task { await model.ask(question) }
    }
}

struct AskView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                BackButton { model.page = .overview }
                Text("Ask Claude")
                    .font(Lun.smallLabel)
                    .foregroundStyle(Lun.eyebrow)
                Spacer()
                if !model.askTurns.isEmpty && !model.isAsking {
                    Button("Clear") { model.clearConversation() }
                        .buttonStyle(QuietButtonStyle())
                }
            }
            if model.askTurns.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What do you want to know?")
                        .lunHeadline()
                    Text("Claude reads the last two weeks of history to answer.")
                        .font(Lun.body)
                        .foregroundStyle(Lun.muted)
                }
            } else {
                BoundedScroll(maxHeight: 420, anchor: .bottom) { turns }
            }
            if !model.isAsking, let followUps = model.askTurns.last?.answer?.followUps, !followUps.isEmpty {
                Flow(spacing: 6) {
                    ForEach(followUps, id: \.self) { question in
                        Button(question) { Task { await model.ask(question) } }
                            .buttonStyle(PillButtonStyle())
                    }
                }
            }
            AskField(model: model)
        }
    }

    private var turns: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(model.askTurns) { turn in
                VStack(alignment: .leading, spacing: 6) {
                    Text(turn.question)
                        .font(Lun.label)
                        .fixedSize(horizontal: false, vertical: true)
                    if let answer = turn.answer {
                        Text(answer.answer)
                            .font(Lun.body)
                            .foregroundStyle(Lun.muted)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let error = turn.error {
                        Text(error)
                            .font(Lun.small)
                            .foregroundStyle(Lun.danger)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Reading the history…")
                        }
                        .font(Lun.small)
                        .foregroundStyle(Lun.muted)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
