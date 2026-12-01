import Foundation
import SuperflowKernel
import SuperflowPorts
import SuperflowTextCleanup
import SuperflowTextDisfluency
import SuperflowTextCodeAware
import SuperflowTextCodeSpeak
import SuperflowTextCommands
import SuperflowTextGrammarGate
import SuperflowTextLexicon
import SuperflowTextLineFormat
import SuperflowTextNumbers
import SuperflowTextShortcuts
import SuperflowTechDictionary

public struct TextPipelineDependencies: Sendable {
    public var lexiconEntries: [LexiconEntry]
    public var shortcuts: [ShortcutEntry]
    public var cleaner: CleanupService?
    public var grammarChecker: (any GrammarChecker)?
    public var grammarPolicy: GrammarGatePolicy
    /// The explicitly injected project scope. Nil means filename-only cleanup:
    /// no path is resolved and no directory is walked.
    public var project: ProjectContext?

    public init(lexiconEntries: [LexiconEntry] = [], shortcuts: [ShortcutEntry] = [],
                cleaner: CleanupService? = nil, grammarChecker: (any GrammarChecker)? = nil,
                grammarPolicy: GrammarGatePolicy = .loadBundled(),
                project: ProjectContext? = nil) {
        self.lexiconEntries = lexiconEntries
        self.shortcuts = shortcuts
        self.cleaner = cleaner
        self.grammarChecker = grammarChecker
        self.grammarPolicy = grammarPolicy
        self.project = project
    }
}

/// S1-mini receives raw ASR; deterministic repairs and normalization run afterwards.
public enum TextPipelineBuilder {
    public static func make(settings: AppSettings,
                            dependencies: TextPipelineDependencies = TextPipelineDependencies()) -> TextPipeline {
        var stages: [any SuperflowPorts.TextStage] = []
        if settings.cleanupEnabled, let cleaner = dependencies.cleaner {
            stages.append(CleanupStage(service: cleaner))
        }
        stages.append(SelfCorrectionStage())
        stages.append(TranscriptionRepairStage(id: "earlyPostCleanupRepair"))
        stages.append(AIEraResolverStage(id: "aiEraEarlyPostCleanup"))
        stages.append(PreCleanupModelNameStage())
        let preGate = TechDictionaryGate(userEntries: dependencies.lexiconEntries,
                                         project: dependencies.project)
        stages.append(LexiconStage(entries: TechDictionary.lexiconEntries(),
                                   id: "techDictionaryEarlyPostCleanup",
                                   includeCanonical: false,
                                   filter: { trigger, canonical, line, context in
                                       return preGate.accepts(trigger: trigger, canonical: canonical,
                                                                line: line, context: context)
                                   }))
        if settings.disfluency.enabled {
            stages.append(DisfluencyStage(settings: settings.disfluency))
        }
        // Apply dictated layout and numbers only after the model has seen raw ASR.
        if settings.commandsEnabled {
            stages.append(DictatedLayoutStage())
        }
        stages.append(NumbersAdapter())
        stages.append(TranscriptionRepairStage(id: "postCleanupRepair"))
        stages.append(AIEraResolverStage(id: "aiEraPostCleanup"))
        stages.append(PostDedupeStage())
        stages.append(FormattingStage())
        if settings.commandsEnabled {
            stages.append(CommandsStage())
        }
        if !dependencies.shortcuts.isEmpty {
            stages.append(ShortcutsStage(entries: dependencies.shortcuts))
        }
        stages.append(SpokenCodeStage())
        stages.append(CodingLanguageStage())
        if settings.codeSpeakEnabled {
            stages.append(CodeSpeakStage())
        }
        stages.append(LexiconStage(entries: dependencies.lexiconEntries, id: "lexicon"))
        if settings.codeAware.enabled {
            stages.append(CodeAwareStage(settings: settings.codeAware,
                                         project: dependencies.project))
        }
        // plan.md §12 stage 10: the tier-2 grammar gate runs after S1 and the
        // deterministic post-cleanup stages, but before final line formatting.
        // Harper is opt-in: a checker must be injected and harper enabled.
        if settings.harperEnabled, dependencies.grammarPolicy.enabled,
           let checker = dependencies.grammarChecker {
            stages.append(GrammarGateStage(checker: checker, policy: dependencies.grammarPolicy))
        }
        // S1-mini owns casing and final punctuation per its Styling axis.
        // Casual and semi-casual keep lowercase sentence starts with no final
        // period; the deterministic formatter must not re-impose formal
        // casing on top of the model output.
        var effectiveLineFormat = settings.lineFormat
        let styling = settings.cleanupStyling.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if styling == "casual" || styling == "semi-casual" {
            effectiveLineFormat.capitalize = false
            effectiveLineFormat.finalPeriod = false
        }
        stages.append(LineFormatStage(settings: effectiveLineFormat))
        stages.append(NormalizeAdapter())
        stages.append(ModelNameStage())
        // Final deterministic layer. The dictionary is loaded once and is never
        // exposed to ASR or the cleanup model. Tier B aliases are context-gated.
        let gate = TechDictionaryGate(userEntries: dependencies.lexiconEntries,
                                      project: dependencies.project)
        stages.append(LexiconStage(entries: TechDictionary.lexiconEntries(),
                                   id: "techDictionary",
                                   includeCanonical: false,
                                   filter: { trigger, canonical, line, context in
                                       gate.accepts(trigger: trigger, canonical: canonical,
                                                    line: line, context: context)
                                   }))

        let seed = Set(dependencies.lexiconEntries.filter(\.enabled).map(\.canonical).filter { !$0.isEmpty })
        let tokenCounter: (@Sendable (String) async -> Int)?
        if let cleaner = dependencies.cleaner {
            tokenCounter = { text in await cleaner.countTokens(text) }
        } else {
            tokenCounter = nil
        }
        return TextPipeline(stages: stages, seedProtected: seed, tokenCounter: tokenCounter)
    }
}
