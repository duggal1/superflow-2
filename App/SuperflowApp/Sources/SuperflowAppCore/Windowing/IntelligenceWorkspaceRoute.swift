import Foundation
import SuperflowDesignSystem
import SuperflowFeatureMeetings
import SuperflowFeatureSettings
import SuperflowMeetingIntelligence
import SuperflowUIComponents
import SwiftUI

/// Reuses the current meeting engine, history and Reflection configuration.
/// No legacy Intelligence package or duplicate recording pipeline.
@MainActor
struct IntelligenceWorkspaceRoute: View {
    let coordinator: AppCoordinator
    @ObservedObject var menu: MenuBarController
    @State private var section: Section = .ask
    @State private var question = ""
    @State private var includeMeeting = false
    @State private var assistant: MeetingIntelligence?
    @State private var preparation: Task<Void, Never>?
    @State private var error: String?

    private enum Section: String, CaseIterable {
        case ask = "Ask", meetings = "Meetings", configure = "Configure"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                ForEach(Section.allCases, id: \.self) { item in
                    AppButton(item.rawValue, kind: section == item ? .secondary : .quiet) {
                        section = item
                    }
                }
                Spacer(minLength: 0)
                if section == .meetings {
                    AppButton(menu.meetingState.isActive ? "Stop meeting" : "Record meeting",
                              kind: .primary, enabled: coordinator.environment != nil) {
                        Task { await menu.toggleMeeting() }
                    }
                }
            }
            .padding(.horizontal, Layout.pad)
            .padding(.top, Space.md)
            .padding(.bottom, Space.sm)

            switch section {
            case .ask:
                Page(title: "Intelligence", subtitle: "Ask questions about your conversations.") {
                    VStack(alignment: .leading, spacing: Space.md) {
                        TextField("Ask a question", text: $question)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(submit)
                        Toggle("Include the active or selected meeting", isOn: $includeMeeting)
                        Text("Meeting text is sent to Reflection only when selected and you submit a question.")
                            .appType(.caption)
                            .foregroundStyle(Tok.text2)
                        HStack {
                            AppButton("Ask", kind: .primary,
                                      enabled: !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        && preparation == nil) { submit() }
                            if preparation != nil {
                                ProgressView().controlSize(.small)
                                AppButton("Cancel", kind: .quiet) { cancelPreparation() }
                            }
                        }
                        if let error {
                            Text(error).appType(.body).foregroundStyle(Tok.text2)
                        }
                        if let assistant {
                            IntelligenceWorkspaceAnswer(assistant: assistant)
                        }
                    }
                }
            case .meetings:
                if let model = coordinator.meetingsModel {
                    MeetingsView(model: model)
                } else {
                    Text("Meeting capture is unavailable.").foregroundStyle(Tok.text2)
                }
            case .configure:
                IntelligenceView()
            }
        }
        .onDisappear {
            cancelPreparation()
            assistant?.cancel()
        }
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    private func submit() {
        let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, preparation == nil,
              let environment = coordinator.environment else { return }
        let useMeeting = includeMeeting
        assistant?.cancel()
        assistant = nil
        error = nil
        preparation = Task { @MainActor in
            defer { if !Task.isCancelled { preparation = nil } }
            let key = await Task.detached(priority: .userInitiated) {
                [credentials = environment.assistantCredentials] in
                try? credentials.load()
            }.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled else { return }
            guard let key, !key.isEmpty,
                  let url = URL(string: "https://api.reflection.ai/openai/v1") else {
                error = "Save your Reflection API key in Configure."
                return
            }

            let buffer = TranscriptBuffer()
            let session = MeetingIntelligence(client: ReflectionClient(apiKey: key, baseURL: url),
                                              transcript: buffer)
            let defaults = UserDefaults.standard
            session.effort = ReasoningEffort(rawValue: defaults.string(forKey: "intelligence.effort") ?? "low") ?? .low
            session.mode = MeetingMode(rawValue: defaults.string(forKey: "intelligence.mode") ?? "normal") ?? .normal
            session.customInstructions = defaults.string(forKey: "intelligence.customInstructions") ?? ""
            session.screenAware = defaults.bool(forKey: "intelligence.screenAware")

            if useMeeting {
                let active = await environment.meetingEngine.currentDocument
                let selected = coordinator.meetingsModel?.past.selectedDocument
                guard let document = active ?? selected else {
                    error = "Start a meeting or select one in Meetings first."
                    return
                }
                // Preserve the full document for this explicit request; the
                // engine's rolling transcript buffer is deliberately bounded.
                session.background = document.turns.map { "\($0.speakerName): \($0.text)" }
                    .joined(separator: "\n")
            }
            guard !Task.isCancelled else { return }
            assistant = session
            session.ask(prompt)
        }
    }
}

@MainActor
private struct IntelligenceWorkspaceAnswer: View {
    @ObservedObject var assistant: MeetingIntelligence

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            switch assistant.phase {
            case .idle:
                EmptyView()
            case .thinking:
                ProgressView().controlSize(.small)
            case .streaming, .done, .truncated:
                Text((try? AttributedString(markdown: assistant.answer,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    ?? AttributedString(assistant.answer))
                    .appType(.reading)
                    .foregroundStyle(Tok.text)
                    .textSelection(.enabled)
                if assistant.phase == .truncated {
                    Text("The answer reached its output limit.").appType(.caption).foregroundStyle(Tok.text2)
                }
            case .failed(let message):
                Text(message).appType(.body).foregroundStyle(Tok.text2)
            }
            HStack {
                switch assistant.phase {
                case .thinking, .streaming:
                    AppButton("Cancel", kind: .quiet) { assistant.cancel() }
                case .failed, .truncated:
                    AppButton("Retry", kind: .secondary) { assistant.retry() }
                case .done:
                    if assistant.canGoDeeper {
                        AppButton("Go deeper", kind: .secondary) { assistant.goDeeper() }
                    }
                case .idle:
                    EmptyView()
                }
            }
        }
    }
}
