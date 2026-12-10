import HeadroomCore
import SwiftUI

/// The field at the foot of the menu. Asking opens the conversation on its own page,
/// so answers never push the overview down.
struct AskField: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    private let placeholder = "Ask about your Mac"

    var body: some View {
        HStack(spacing: Lun.space2) {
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
                IconButton(symbol: "text.bubble", help: "Show the Conversation", small: true) { model.page = .ask }
            }
        }
        .font(Lun.body)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: Lun.rowHeight)
        .background(Lun.field, in: RoundedRectangle(cornerRadius: Lun.radius, style: .continuous))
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
        VStack(alignment: .leading, spacing: Lun.space4) {
            HStack {
                IconButton(symbol: "chevron.left", help: "Back") { model.page = .overview }
                Spacer()
                if !model.askTurns.isEmpty && !model.isAsking {
                    Button("Clear") { model.clearConversation() }
                        .buttonStyle(LunLinkStyle())
                        .padding(.trailing, Lun.space2)
                }
            }
            .padding(.horizontal, Lun.space2)
            .padding(.top, Lun.space1)
            BoundedScroll(maxHeight: 400, anchor: .bottom) { turns }
            if !model.isAsking, let followUps = model.askTurns.last?.answer?.followUps, !followUps.isEmpty {
                Flow {
                    ForEach(followUps, id: \.self) { question in
                        Button(question) { Task { await model.ask(question) } }
                            .buttonStyle(LunButtonStyle())
                    }
                }
                .padding(.horizontal, Lun.space4)
            }
            AskField(model: model)
        }
    }

    private var turns: some View {
        VStack(alignment: .leading, spacing: Lun.space6) {
            ForEach(model.askTurns) { turn in
                VStack(alignment: .leading, spacing: Lun.space15) {
                    Text(turn.question)
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let answer = turn.answer {
                        Text(answer.answer)
                            .font(Lun.body)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let error = turn.error {
                        Text(error)
                            .font(Lun.body)
                            .foregroundStyle(Lun.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: Lun.space15) {
                            ProgressView().controlSize(.mini)
                            Text("Reading the history")
                        }
                        .font(Lun.callout)
                        .foregroundStyle(Lun.muted)
                    }
                }
            }
        }
        .padding(.horizontal, Lun.space4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
