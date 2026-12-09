import HeadroomCore
import SwiftUI

/// Free-form questions to Claude, answered from the recorded history. Lives at the bottom of the Claude card.
struct AskBox: View {
    @Bindable var model: AppModel
    @Environment(\.isSnapshotRender) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.askTurns.suffix(2)) { turn in
                VStack(alignment: .leading, spacing: 3) {
                    Text(turn.question)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let answer = turn.answer {
                        Text(answer.answer)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let error = turn.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Reading the history…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !model.isAsking, let followUps = model.askTurns.last?.answer?.followUps, !followUps.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { suggestions(followUps) }
                    VStack(alignment: .leading, spacing: 6) { suggestions(followUps) }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .foregroundStyle(.secondary)
                if rendering {
                    Text("Ask about your Mac, like “why was it slow at two?”")
                        .foregroundStyle(.tertiary)
                } else {
                    TextField("Ask about your Mac, like “why was it slow at two?”", text: $model.askDraft)
                        .textFieldStyle(.plain)
                        .disabled(model.isAsking)
                        .onSubmit { Task { await model.ask(model.askDraft) } }
                }
                Spacer(minLength: 0)
                if !model.askTurns.isEmpty && !model.isAsking {
                    Button("Clear") { model.clearConversation() }
                        .buttonStyle(LinkButtonStyle())
                }
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func suggestions(_ questions: [String]) -> some View {
        ForEach(questions, id: \.self) { question in
            Button(question) { Task { await model.ask(question) } }
                .buttonStyle(PillButtonStyle())
        }
    }
}
