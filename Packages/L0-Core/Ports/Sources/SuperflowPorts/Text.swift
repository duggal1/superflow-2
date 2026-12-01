import Foundation
import SuperflowKernel

/// A stage never throws into the pipeline: on failure it returns its input plus a diagnostic.
public protocol TextStage: Sendable {
    var id: String { get }
    func apply(_ draft: TranscriptDraft, context: TextContext) async -> TranscriptDraft
}

public struct CleanOptions: Sendable, Equatable {
    public var styling: String
    public var structure: String
    public var context: String
    public var deadlineMs: Int
    public var maxNewTokens: Int
    /// True when the upstream token planner already owns this span.
    public var preplanned: Bool
    public init(styling: String = "semi-formal", structure: String = "lists", context: String = "general",
                deadlineMs: Int = 1_500, maxNewTokens: Int = 1_024, preplanned: Bool = false) {
        self.styling = styling
        self.structure = structure
        self.context = context
        self.deadlineMs = deadlineMs
        self.maxNewTokens = maxNewTokens
        self.preplanned = preplanned
    }
}

public struct CleanResult: Sendable, Equatable {
    public var text: String
    public var tokensIn: Int
    public var tokensOut: Int
    public var hitTokenCap: Bool
    public var latencyMs: Int
    public var prefillMs: Int?
    public var generationMs: Int?
    public init(text: String, tokensIn: Int, tokensOut: Int, hitTokenCap: Bool, latencyMs: Int,
                prefillMs: Int? = nil, generationMs: Int? = nil) {
        self.text = text
        self.tokensIn = tokensIn
        self.tokensOut = tokensOut
        self.hitTokenCap = hitTokenCap
        self.latencyMs = latencyMs
        self.prefillMs = prefillMs
        self.generationMs = generationMs
    }
}

public protocol TextCleaner: Sendable {
    var isReady: Bool { get async }
    func countTokens(_ text: String) async -> Int
    func clean(_ text: String, options: CleanOptions) async throws -> CleanResult
}

public struct GrammarLint: Sendable, Equatable {
    public var utf16Start: Int
    public var utf16Length: Int
    public var kind: String
    public var suggestion: String?
    public init(utf16Start: Int, utf16Length: Int, kind: String, suggestion: String?) {
        self.utf16Start = utf16Start
        self.utf16Length = utf16Length
        self.kind = kind
        self.suggestion = suggestion
    }
}

/// A resident cleaner can wait for an existing warm-up before admitting work.
public protocol PreparingTextCleaner: TextCleaner {
    func ensureReady() async throws
}

public protocol GrammarChecker: Sendable {
    func lint(_ text: String, customWords: [String]) async -> [GrammarLint]
}

public enum InsertionStrategy: String, Sendable, CaseIterable {
    case auto, pasteboard, accessibility, clipboardOnly
}

public enum InsertionOutcome: Sendable, Equatable {
    case pasted
    case accessibility
    case clipboardOnly(reason: String)
    /// The OS refused synthetic input because Accessibility is not granted.
    /// Kept separate from `clipboardOnly` so the app can prompt once, then
    /// retry the same text the moment the grant lands instead of asking the
    /// owner to dictate again.
    case permissionRequired(reason: String)
    case blockedSecureField
}

public protocol TextInserter: Sendable {
    func insert(_ text: String, strategy: InsertionStrategy) async throws -> InsertionOutcome
    func frontmostBundleID() async -> String?
    func openVoiceShortcut(_ shortcut: VoiceOpeningShortcut) async -> Bool
    func insertAndSubmit(_ text: String, expectedBundleID: String?) async throws -> VoiceSubmission
    /// Called when recording starts, before model warm-up, so an adapter can ask
    /// the target app to build its Accessibility tree while the user speaks.
    func prepareForInsertion() async
}

public extension TextInserter {
    func prepareForInsertion() async {}
    func openVoiceShortcut(_ shortcut: VoiceOpeningShortcut) async -> Bool { false }
    func insertAndSubmit(_ text: String, expectedBundleID: String?) async throws -> VoiceSubmission {
        VoiceSubmission(insertion: try await insert(text, strategy: .auto), submitted: false)
    }
}

public struct VoiceSubmission: Sendable {
    public let insertion: InsertionOutcome
    public let submitted: Bool
    public init(insertion: InsertionOutcome, submitted: Bool) {
        self.insertion = insertion
        self.submitted = submitted
    }
}
