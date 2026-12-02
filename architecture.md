# Superflow architecture

Superflow records and streams audio locally. `AudioCppRecognizer` provides live ASR. `SessionEngine` owns dictation and streams completed text into cleanup. For dictation, the cleanup pipeline can begin processing sentences while ASR keeps streaming. The engine reuses a cleaned prefix only when its raw words match the final recognizer segment. The remaining tail goes through the normal cleanup queue. Confirmed checkpoints are compacted into one reusable prefix so long sessions keep offering cleanup work; corrections at the live tail and fallback results withhold their text for stop-time cleanup. Domain contracts are in Kernel and Ports. See [the engine plan](plan.md) and [module dependencies](docs/architecture/module-dependencies.mmd).

At stop, the engine drains cleanup within the configured bounded deadline before insertion. It prefers verified cleaned text rather than prematurely inserting raw words after a 200 ms wait. A genuine inference failure or deadline still preserves durable raw ASR text and reports the failure; latency must be measured against the previous implementation.

The app builds the text pipeline with `CleanupService` and `LlamaCleaner`. In production the cleaner reaches llama.cpp through the InferenceHelper XPC service. Cleanup uses the pinned S1-mini model, protects exact literals and numbers, validates model output, and reports why it falls back. The app keeps the original text when a guarded model attempt cannot be used.

Production uses a single owner for S1 chunk planning, with a 550-token target and a conservative 590-token input ceiling to reserve room for up to 800 output tokens. Raw ASR precedes model cleanup, with normalization, ordered-list restoration and dictionary processing afterward. An 8 GB machine admits one concurrent S1 inference. The XPC runtime shares preparation and reconnects without automatically replaying failed inference.

Meeting cleanup limits active work, retains incomplete journals, and exposes evidence-backed notes and questions on demand. Cloud meeting intelligence requires the user's inclusion toggle; recovery stays local. Full crash-injection, streaming memory and native performance validation remain open.

Dashboard and History resolve saved audio through the same archive as the recorder. The launch sweep reconciles missing audio metadata in a single SQLite transaction and publishes one refresh. Dashboard totals and the calendar are published before the independent usage and transcript queries.
