import Foundation
import SuperflowKernel
import SuperflowPorts
import SuperflowTextPipeline

/// Two-source meeting capture on one sample clock. The mic is always labeled as self; only the
/// system channel is diarized. System audio failure degrades to microphone-only with a gap marker.
///
/// Memory is bounded while recording: the engine keeps only the most recent turns for the live
/// view and echo dedupe. The final document is rebuilt from the repository, so a three hour
/// meeting does not retain every turn in memory.
public actor MeetingEngine {
    /// Turns kept for live rendering and overlap-based echo detection. Older turns stay in the
    /// repository and are restored when the meeting is finalized.
    static let residentTurnLimit = 512
    static let noticeLimit = 50
    static let droppedIndexLimit = 512
    /// Bound around the model warm-up. A Core ML call cannot be cancelled, so the deadline
    /// abandons it instead of holding the meeting in `warming` forever.
    static let modelDeadline: Duration = .seconds(120)

    let mic: any AudioSource
    let system: (any AudioSource)?
    let enhancer: (any SpeechEnhancer)?
    let recognizer: any SpeechRecognizer
    let diarizer: (any SpeakerDiarizer)?
    var pipeline: TextPipeline
    let repository: any TranscriptRepository
    let journals: any JournalStore
    var settings: AppSettings
    /// Explicit project scope shared with every turn's cleanup context.
    var project: ProjectContext?
    let clock: TimeSource

    public nonisolated let events: AsyncStream<MeetingEvent>
    private let continuation: AsyncStream<MeetingEvent>.Continuation

    var state: MeetingState = .idle
    var record: SessionRecord?
    var recognitionStreams: [AudioSourceKind: any RecognitionStream] = [:]
    var writers: [AudioSourceKind: any AudioJournalWriter] = [:]
    var sampleTasks: [AudioSourceKind: Task<Void, Never>] = [:]
    var recognitionTasks: [AudioSourceKind: Task<Void, Never>] = [:]
    var eventTasks: [AudioSourceKind: Task<Void, Never>] = [:]
    var pipelineTasks: [Int: Task<Void, Never>] = [:]
    var cleanupQueue: [MeetingCleanupJob] = []
    static let cleanupConcurrency = ProcessInfo.processInfo.physicalMemory <= 8 * 1_073_741_824 ? 1 : 2
    var residentTurns: [MeetingTurn] = []
    var droppedIndexes: Set<Int> = []
    var nextIndex = 0
    var lastEndMs = 0
    var notices: [String] = []
    /// Sources that stopped producing usable speech (input loss or recognition failure). Each
    /// gets one explicit marker; the other lane keeps its own journal and raw transcript.
    var lostStreams: Set<AudioSourceKind> = []
    var speakerNames: [String: String] = [:]
    var systemOffsetSamples: Int64 = 0
    var systemAvailable = false
    var persistenceFailed = false
    var lastDocument: MeetingDocument?
    var micOriginNs: UInt64?

    public init(mic: any AudioSource, system: (any AudioSource)?, recognizer: any SpeechRecognizer,
                diarizer: (any SpeakerDiarizer)? = nil, pipeline: TextPipeline,
                repository: any TranscriptRepository, journals: any JournalStore,
                settings: AppSettings = .default, enhancer: (any SpeechEnhancer)? = nil, project: ProjectContext? = nil,
                clock: TimeSource = SystemTimeSource()) {
        self.mic = mic
        self.system = system
        self.recognizer = recognizer
        self.enhancer = enhancer
        self.diarizer = diarizer
        self.pipeline = pipeline
        self.repository = repository
        self.journals = journals
        self.settings = settings
        self.project = project
        self.clock = clock
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    public var currentState: MeetingState { state }

    /// Live document for the current meeting. After `stop()` this is the repository-backed final
    /// document. While recording it contains the bounded resident window, not the whole meeting.
    public var currentDocument: MeetingDocument? {
        if let lastDocument, !state.isActive { return lastDocument }
        guard let record else { return nil }
        return liveDocument(record: record)
    }

    /// Read the complete durable transcript on an explicit intelligence request.
    /// The ordinary live UI continues to use only its bounded resident window.
    public func evidenceDocument() async throws -> MeetingDocument? {
        guard state.isActive else { return lastDocument }
        guard let record else { return nil }
        let segments = try await repository.segments(session: record.id)
        let speakers = try await repository.speakers(session: record.id)
        guard self.record?.id == record.id else { return nil }
        return MeetingDocumentProjection.make(record: record, segments: segments,
            speakers: speakers, notices: notices, durationMs: lastEndMs)
    }

    /// Settings and pipeline changes apply to the next committed segment. An
    /// active meeting keeps recording while the new stages take effect.
    public func update(pipeline: TextPipeline, settings: AppSettings) {
        self.pipeline = pipeline
        self.settings = settings
    }

    public func update(project: ProjectContext?) {
        self.project = project
    }

    public func start() async throws -> SessionID {
        guard !state.isActive else {
            throw SuperflowError.invalidState("meeting already active")
        }
        var newRecord = SessionRecord(kind: .meeting, status: .recording,
                                      modelProfile: settings.asrProfile)
        try await repository.createSession(newRecord)
        record = newRecord
        lastDocument = nil
        reset()
        transition(.warming)
        do {
            // Warm the exact profile this meeting will use. `isReady` only reports that *some*
            // profile is resident, so gating on it let the start pass and then fail later with
            // `invalidState` when the stream asked for a profile that was never prepared.
            let recognizer = self.recognizer
            let profile = newRecord.modelProfile
            try await withDeadline(Self.modelDeadline, label: "model warm-up") {
                try await recognizer.warmUp(profile: profile)
            }
            if let diarizer, await !diarizer.isReady() {
                if await diarizer.isInstalled() {
                    do {
                        try await withDeadline(Self.modelDeadline, label: "speaker model warm-up") {
                            try await diarizer.prepare { _ in }
                        }
                    } catch {
                        emit(.notice("Speaker separation could not be loaded: \(error.localizedDescription). Recording will use one remote speaker label."))
                    }
                } else {
                    emit(.notice("Speaker separation is not installed. Download the meeting model in Settings; recording can continue with one remote speaker label."))
                }
            }
            try Task.checkCancellation()
            await diarizer?.beginSession()
            micOriginNs = clock.monotonicNs()
            try await startSource(.mic, audio: mic, session: newRecord.id)
            if let system {
                let origin = clock.monotonicNs()
                systemOffsetSamples = Self.offsetSamples(from: micOriginNs, to: origin)
                do {
                    try await startSource(.system, audio: system, session: newRecord.id)
                    systemAvailable = true
                } catch SuperflowError.diskFull {
                    // A full disk is global, not a per-source glitch: fail the whole meeting start
                    // instead of recording the microphone with no durable journal.
                    throw SuperflowError.diskFull
                } catch {
                    await systemUnavailable(error.localizedDescription, session: newRecord.id)
                }
            } else {
                await systemUnavailable("System audio was not enabled.", session: newRecord.id)
            }
            try Task.checkCancellation()
            transition(.recording)
            newRecord.status = .recording
            return newRecord.id
        } catch {
            // Tear down any lane that did start (for example the microphone when the system lane
            // hits a full disk) before reporting the failure, or capture would keep running.
            await finishCapture()
            transition(.failed(error.localizedDescription))
            try? await repository.finalizeSession(newRecord.id, endedAt: clock.now(), status: .failed,
                                                  durationMs: lastEndMs, wordCount: 0,
                                                  cleanupState: .skipped)
            throw error
        }
    }

    public func stop() async -> MeetingDocument? {
        guard state == .recording, let record else { return nil }
        transition(.finalizing)
        await finishCapture()
        let endedAt = clock.now()
        do {
            guard !persistenceFailed else { throw SuperflowError.invalidState("meeting capture or persistence failed") }
            let document = try await repositoryDocument(endedAt: endedAt)
            let words = document.turns.reduce(0) { $0 + wordCount($1.text) }
            let cleanup = try await cleanupStateFromRepository()
            try await repository.finalizeSession(record.id, endedAt: endedAt, status: .complete,
                                                 durationMs: document.durationMs, wordCount: words,
                                                 cleanupState: cleanup)
            // A partially recognized meeting retains its original audio for recovery.
            if !settings.keepJournals, lostStreams.isEmpty,
               cleanup != .fallback, cleanup != .pending {
                await journals.delete(session: record.id)
            }
            lastDocument = document
            transition(.complete(record.id))
            emit(.finished(record.id, document))
            return document
        } catch {
            addNotice("Meeting could not be completed. Available audio was retained.")
            transition(.failed("Meeting could not be completed; available audio retained."))
            return nil
        }
    }

    public func cancel() async {
        guard state.isActive || state == .idle else { return }
        let id = record?.id
        transition(.cancelled(id))
        for task in sampleTasks.values { task.cancel() }
        for task in recognitionTasks.values { task.cancel() }
        for task in eventTasks.values { task.cancel() }
        cleanupQueue.removeAll()
        let cancelledCleanup = Array(pipelineTasks.values)
        for task in cancelledCleanup { task.cancel() }
        for source in [mic, system].compactMap({ $0 }) { await source.stop() }
        for task in sampleTasks.values { await task.value }
        for stream in recognitionStreams.values { await stream.finish() }
        for task in recognitionTasks.values { await task.value }
        for writer in writers.values { _ = await writer.close() }
        for task in cancelledCleanup { await task.value }
        if let id {
            await journals.delete(session: id)
            try? await repository.deleteSession(id)
        }
        sampleTasks.removeAll()
        recognitionTasks.removeAll()
        eventTasks.removeAll()
        pipelineTasks.removeAll()
        recognitionStreams.removeAll()
        writers.removeAll()
        record = nil
        lastDocument = nil
        reset()
    }

    public func renameSpeaker(id: String, label: String) async {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        speakerNames[id] = name
        for index in residentTurns.indices where residentTurns[index].speakerID == id {
            residentTurns[index].speakerName = name
        }
        if var document = lastDocument {
            for index in document.speakers.indices where document.speakers[index].id == id {
                document.speakers[index].name = name
            }
            for index in document.turns.indices where document.turns[index].speakerID == id {
                document.turns[index].speakerName = name
            }
            lastDocument = document
        }
        if let record {
            try? await repository.renameSpeaker(session: record.id, id: id, label: name)
        }
    }

    // MARK: - State helpers

    func transition(_ next: MeetingState) {
        state = next
        emit(.state(next))
    }

    func emit(_ event: MeetingEvent) {
        continuation.yield(event)
    }

    func addNotice(_ message: String) {
        if notices.count >= Self.noticeLimit { notices.removeFirst(notices.count - Self.noticeLimit + 1) }
        notices.append(message)
        emit(.notice(message))
    }

    func reset() {
        recognitionStreams.removeAll()
        writers.removeAll()
        sampleTasks.removeAll()
        recognitionTasks.removeAll()
        eventTasks.removeAll()
        pipelineTasks.removeAll()
        cleanupQueue.removeAll()
        residentTurns.removeAll()
        droppedIndexes.removeAll()
        nextIndex = 0
        lastEndMs = 0
        notices.removeAll()
        lostStreams.removeAll()
        speakerNames.removeAll()
        systemOffsetSamples = 0
        systemAvailable = false
        persistenceFailed = false
        micOriginNs = nil
    }

    static func offsetSamples(from micOrigin: UInt64?, to systemOrigin: UInt64) -> Int64 {
        guard let micOrigin, systemOrigin > micOrigin else { return 0 }
        let deltaNs = systemOrigin - micOrigin
        return Int64((Double(deltaNs) / 1_000_000_000 * Double(sampleRate)).rounded())
    }

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return min(1, (sum / Float(samples.count)).squareRoot() * 6)
    }
}
