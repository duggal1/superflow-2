import Foundation
import OSLog
import SuperflowFeatureSettings
import SuperflowKernel

/// Launch is split in two: `launch()` publishes the window state immediately,
/// and this file owns everything that may take longer than a frame.
@MainActor
extension AppCoordinator {
    func startModelPreparation(environment: AppEnvironment, log: Logger) {
        // Keep the UI responsive, then warm ASR and one resident S1 context
        // sequentially. Avoid simultaneous Metal compilation on 8 GB machines.
        Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            let started = DispatchTime.now().uptimeNanoseconds
            let asr = await environment.sessionEngine.prewarm()
            guard let self, !Task.isCancelled else { return }
            let cleanup = self.settings.cleanupEnabled
                ? await environment.prepareInstalledCleanupModel(compute: self.settings.cleanupCompute)
                : false
            let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            log.info("Model preparation: \(elapsed) ms; ASR ready: \(asr); S1 ready: \(cleanup)")
        }
    }

    func finishLaunch(environment: AppEnvironment, launchStarted: UInt64, log: Logger) async {
        islandBridge?.setStoresTranscripts(!settings.noTranscriptStorage)
        applyIslandPrefs(settings)
        islandBridge?.start(events: sessionEventRelay.subscribe())
        islandBridge?.startMeetingEvents(meetingEventRelay.subscribe(), engine: environment.meetingEngine)
        startEventRelays()
        menuBarController.observe()
        islandController?.start()
        observePermissionChanges(environment.permissionGate)

        await tryStartHotkeys()
        menuBarController.setRecoveryReady(false)

        Task { [weak self] in
            guard let self else { return }
            let pending = (try? await environment.database.unfinishedSessions()) ?? []
            guard !pending.isEmpty else {
                self.menuBarController.setRecoveryReady(true)
                log.info("Recovery gate opened after \((DispatchTime.now().uptimeNanoseconds - launchStarted) / 1_000_000) ms; nothing to recover")
                if self.settings.onboardingComplete { self.startModelPreparation(environment: environment, log: log) }
                return
            }
            let modelReady = self.settings.onboardingComplete
                ? await environment.sessionEngine.prewarm() : false
            await self.recoverInterruptedSessions(environment: environment)
            self.menuBarController.setRecoveryReady(true)
            if self.settings.onboardingComplete, self.settings.cleanupEnabled {
                _ = await environment.prepareInstalledCleanupModel(compute: self.settings.cleanupCompute)
            }
            log.info("Recovery gate opened after \((DispatchTime.now().uptimeNanoseconds - launchStarted) / 1_000_000) ms; model ready: \(modelReady)")
        }

        Task { [weak self] in
            guard let self else { return }
            await self.performLaunchMaintenance(environment: environment)
        }

        if settings.onboardingComplete {
            Task { await self.requestAccessibilityForPaste() }
        }
    }

    func performLaunchMaintenance(environment: AppEnvironment) async {
        await environment.transcripts.setNoTranscriptStorage(settings.noTranscriptStorage)
        await environment.practiceRunner.update(profile: settings.asrProfile)
        await refreshPipeline()
        await purgeExpiredTranscripts()
        await sweepAudioArchive()
        scheduleRetentionPurge()
        await islandBridge?.refreshLastTranscript()
    }
}
