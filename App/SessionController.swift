import ActionModels
import AgentLoop
import AVFoundation
import Combine
import Foundation
import RunnerClient
import SonioxSpeech
import StardiveProtocol
import UIKit

/// One voice session: microphone and speech in, actions on the phone, Dynamic Island out.
@MainActor
final class SessionController: ObservableObject {
    typealias Phase = StardiveActivityAttributes.Phase

    enum Failure: LocalizedError {
        case microphoneDenied, unknownModel, pairingNotSaved

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: "Allow microphone access in Settings to start listening."
            case .unknownModel: "Your saved model is unavailable. Choose a model in Setup."
            case .pairingNotSaved: "Couldn’t save the runner pairing in Keychain. Try again."
            }
        }
    }

    static let shared = SessionController()

    let lifecycle = SessionLifecycle()
    let runner = RunnerLifecycle(credentials: { SecretStore.runnerCredentials }, open: { url in
        await UIApplication.shared.open(url)
    })
    var isRunning: Bool { lifecycle.state == .running }
    @Published private(set) var modelChoice = ModelChoice.saved()
    @Published private(set) var keys = SecretStore.present
    @Published private(set) var phase: Phase = .listening
    @Published private(set) var label = "Idle"
    @Published private(set) var heard = ""
    @Published private(set) var countdown: Int?
    @Published private(set) var utterances: [String] = []
    @Published private(set) var problem = ""
    @Published private(set) var level: Float = 0

    private var mic: MicCapture?
    private var appleSpeech: SpeechPipeline?
    /// A test session takes instructions from the debug server and recognises no speech.
    private var ignoresSpeech = false
    private let island = IslandController()
    private var recognizer: SonioxSpeechRecognizer?
    private var loop: AgentLoop?
    private var phone: RunnerClient?
    private var work: [Task<Void, Never>] = []
    private var startedAt: Date?
    private var modelName = ""
    private var lastTask: TaskMetrics?
    private let log = SessionLog()

    private init() {
        NotificationCenter.default.addObserver(forName: .stardiveStopRequested, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? String else { return }
            Task { @MainActor in
                guard self?.lifecycle.id?.uuidString == id else { return }
                await self?.stop()
            }
        }
        NotificationCenter.default.addObserver(forName: .stardiveCancelRequested, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? String else { return }
            Task { @MainActor in
                guard self?.lifecycle.id?.uuidString == id else { return }
                await self?.cancelConfirmation()
            }
        }
    }

    // MARK: - Setup

    func refreshSetup() {
        keys = SecretStore.present
    }

    func select(_ choice: ModelChoice) {
        guard lifecycle.state == .idle else { return }
        choice.save()
        modelChoice = choice
        problem = ""
        refreshSetup()
    }

    func hasKeys(for choice: ModelChoice) -> Bool {
        choice.providers.allSatisfy { keys[$0.rawValue] == true }
    }

    // MARK: - Lifecycle

    func refreshRunner() async {
        let id = lifecycle.id
        await runner.refresh()
        guard !Task.isCancelled, !runner.isChecking, runner.state == .unreachable,
              isRunning, lifecycle.id == id else { return }
        problem = "The runner is no longer reachable. Listening has ended."
        await stop()
    }

    func startRunner() async {
        guard lifecycle.state == .idle else { return }
        await runner.start()
    }

    /// Only the confirmed Stop Runner action ends the service for other clients.
    func stopRunner() async {
        await runner.stop { await self.stop() }
    }

    /// The app, shortcut and debug server all come through this gate. A scripted session
    /// keeps the microphone open for background execution but never sends audio anywhere.
    func start(listening: Bool = true) async {
        guard !runner.isBusy else { return }
        await lifecycle.start { id in
            try await self.prepare(listening: listening, id: id)
        } failed: { error in
            self.problem = self.describe(error)
        } cleanup: { [weak self] in
            await self?.teardown()
        }
    }

    func stop() async {
        await lifecycle.stop()
    }

    private func prepare(listening: Bool, id: UUID) async throws {
        problem = ""
        label = "Starting"
        phase = .thinking
        refreshSetup()
        guard let modelChoice else { throw Failure.unknownModel }
        let model = try modelChoice.makeModel(key: SecretStore.modelKey) { LoggedActionModel(model: $0, log: log) }

        await island.start(.init(phase: .thinking, label: label, heard: "Preparing the microphone…"), sessionID: id)
        try Task.checkCancellation()
        let granted = await AVAudioApplication.requestRecordPermission()
        try Task.checkCancellation()
        guard granted else { throw Failure.microphoneDenied }

        show(.thinking, "Connecting", heard: "Connecting to the iCTRL runner…")
        let client: RunnerClient
        do {
            client = try await connectRunner()
        } catch {
            try Task.checkCancellation()
            await runner.refresh()
            throw error
        }
        try Task.checkCancellation()
        runner.connected()
        phone = client
        let loop = AgentLoop(phone: LoggedPhone(phone: client, log: log), model: model)
        self.loop = loop
        modelName = model.name
        ignoresSpeech = !listening
        let mic = MicCapture()
        self.mic = mic
        if listening {
            show(.thinking, "Starting", heard: "Starting speech recognition…")
            try await startListening(id: id, mic: mic)
            try Task.checkCancellation()
        } else {
            try mic.start(.meterOnly)
        }
        startedAt = .now
        log.add(listening ? "session started" : "test session: speech is not recognised")
        if !island.lastError.isEmpty { problem = island.lastError }
        follow(loop, id: id)
    }

    private func teardown() async {
        label = "Ending session"
        countdown = nil
        work.forEach { $0.cancel() }
        work = []
        let loop = self.loop
        let recognizer = self.recognizer
        async let endLoop: Void = loop?.shutdown() ?? ()
        async let endSpeech: Void = recognizer?.cancel() ?? ()
        mic?.stop()
        mic = nil
        appleSpeech?.stop()
        appleSpeech = nil
        ignoresSpeech = false
        self.loop = nil
        self.recognizer = nil
        phone = nil
        startedAt = nil
        level = 0
        heard = ""
        utterances = []
        lastTask = nil
        modelName = ""
        await island.end()
        _ = await (endLoop, endSpeech)
        phase = .listening
        label = "Idle"
        log.add("session ended")
    }

    // MARK: - Parts

    private func connectRunner() async throws -> RunnerClient {
        if let credentials = SecretStore.runnerCredentials {
            let client = RunnerClient(credentials: credentials)
            do {
                _ = try await client.call("device_info")
                return client
            } catch RunnerError.unauthorized(code: "auth_failed", message: _) {
                // Replace the old key only after an approved re-pairing.
                try Task.checkCancellation()
            }
        }
        show(.confirming, "Pairing", heard: "Long-press the runner’s pairing notification. Approve only your own request.")
        let client = RunnerClient(credentials: nil)
        let credentials = try await client.pair(clientName: "Stardive")
        try Task.checkCancellation()
        let record = String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self)
        guard SecretStore.set(record, for: .runner) else { throw Failure.pairingNotSaved }
        refreshSetup()
        return client
    }

    private func startListening(id: UUID, mic: MicCapture) async throws {
        guard let key = SecretStore.get(.soniox)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            try await SpeechPipeline.requestSpeechPermission()
            try Task.checkCancellation()
            let speech = SpeechPipeline()
            appleSpeech = speech
            speech.onPartial = { [weak self] text in
                Task { @MainActor in await self?.receive(.partial(text), id: id) }
            }
            speech.onUtterance = { [weak self] text in
                Task { @MainActor in await self?.receive(.utterance(text), id: id) }
            }
            try speech.start()
            try mic.start(.apple(speech))
            return
        }
        let recognizer = SonioxSpeechRecognizer(apiKey: key)
        self.recognizer = recognizer
        try await recognizer.start(sampleRate: MicCapture.outputSampleRate)
        try Task.checkCancellation()
        try mic.start(.soniox(recognizer))
        work.append(Task { [weak self] in
            for await event in recognizer.events {
                guard !Task.isCancelled else { return }
                await self?.receive(event, id: id)
            }
        })
    }

    private func follow(_ loop: AgentLoop, id: UUID) {
        work.append(Task { [weak self] in
            while !Task.isCancelled, self?.lifecycle.id == id {
                self?.level = self?.audioStats.level ?? 0
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        })
        work.append(Task { [weak self] in
            for await status in loop.statuses {
                guard !Task.isCancelled, self?.lifecycle.id == id else { return }
                self?.apply(status)
            }
        })
        work.append(Task { [weak self] in
            for await metrics in loop.metrics {
                guard !Task.isCancelled, self?.lifecycle.id == id else { return }
                self?.lastTask = metrics
                let early = metrics.startedEarlyBy > 0
                    ? String(format: ", started %.2f s before the sentence ended (%d early calls)", metrics.startedEarlyBy, metrics.earlyModelCalls)
                    : ""
                self?.log.add("task \(metrics.outcome): \(metrics.actions) actions, \(metrics.modelCalls) model calls, \(String(format: "%.2f", metrics.totalTime)) s after the sentence\(early)")
            }
        })
    }

    // MARK: - Events

    private func receive(_ event: SpeechEvent, id: UUID) async {
        guard lifecycle.id == id, let loop else { return }
        switch event {
        case .partial(let text):
            if phase == .listening { show(.listening, "Listening", heard: text) }
            await loop.handle(partial: text)
        case .utterance(let text):
            utterances.append(text)
            log.add("heard: \(text)")
            await loop.handle(utterance: text)
        case .failed(let reason):
            log.add("speech failed: \(reason)")
            problem = reason
            await stop()
        }
    }

    /// Sends text through the loop as if it had been spoken. For tests.
    func inject(utterance text: String) async {
        guard isRunning, let loop, !text.isEmpty else { return }
        utterances.append(text)
        log.add("injected: \(text)")
        await loop.handle(utterance: text)
    }

    /// Sends an unfinished transcript through the loop as if the user were still speaking. For tests.
    func inject(partial text: String) async {
        guard isRunning, let loop, !text.isEmpty else { return }
        if phase == .listening { show(.listening, "Listening", heard: text) }
        await loop.handle(partial: text)
    }

    /// What the session sees on the phone right now: the numbered element list the model would
    /// get, and how long the read took. For tests.
    func look() async -> [String: Any] {
        guard isRunning, let phone else { return ["error": "no session is running"] }
        let began = Date()
        do {
            let seen = try await phone.observe(includeImage: true)
            guard isRunning, self.phone === phone else { return ["error": "session ended"] }
            return [
                "took_ms": Int(Date().timeIntervalSince(began) * 1000),
                "app": seen.appBundleID,
                "size": [seen.width, seen.height],
                "image_bytes": seen.jpeg?.count ?? 0,
                "elements": seen.elements.map { "\($0.index) \($0.kind) \"\($0.label)\" at \(Int($0.x + $0.width / 2)),\(Int($0.y + $0.height / 2))" },
            ]
        } catch {
            return ["error": String(describing: error)]
        }
    }

    func cancelConfirmation() async {
        await loop?.cancelPendingConfirmation()
    }

    private func apply(_ status: AgentStatus) {
        let phase = Phase(rawValue: status.phase.rawValue) ?? .listening
        if phase == .error {
            problem = "\(status.label) · \(status.detail)"
        } else if phase == .thinking || phase == .acting {
            problem = island.lastError
        }
        let title = switch (phase, status.label) {
        case (.listening, _) where ignoresSpeech: "Test session"
        case (.done, "Stopped"): "Task stopped"
        default: status.label
        }
        show(phase, title, heard: status.detail, countdown: status.countdown.map { Int($0.rounded(.up)) })
    }

    private func show(_ phase: Phase, _ label: String, heard: String, countdown: Int? = nil) {
        self.phase = phase
        self.label = label
        self.heard = heard
        self.countdown = countdown
        island.set(.init(phase: phase, label: label, heard: heard, countdown: countdown))
    }

    private func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    // MARK: - Status

    private var audioStats: (buffers: Int, level: Float) {
        guard isRunning else { return (0, 0) }
        return mic?.stats ?? (0, 0)
    }

    /// A snapshot for the debug server and for tests.
    func status() -> [String: Any] {
        let audio = audioStats
        var result: [String: Any] = [
            "running": isRunning,
            "session_state": lifecycle.state.rawValue,
            "runner_state": runner.state.rawValue,
            "phase": isRunning ? phase.rawValue : lifecycle.state.rawValue,
            "label": label,
            "heard": heard,
            "utterances": utterances,
            "problem": problem,
            "audio_buffers": audio.buffers,
            "audio_level": audio.level,
            "model": modelName,
            "model_choice": modelChoice?.rawValue ?? "unavailable",
            "speech": !isRunning || ignoresSpeech ? "off" : appleSpeech != nil ? "apple" : "soniox",
            "island_showing": island.isShowing,
            "island_updates": island.updatesSent,
            "island_error": island.lastError,
            "uptime_s": startedAt.map { Date.now.timeIntervalSince($0) } ?? 0,
            "app_state": AppState.current,
            "secrets": SecretStore.present,
            "log": log.recent,
        ]
        if let task = lastTask {
            result["last_task"] = [
                "instruction": task.instruction,
                "outcome": "\(task.outcome)",
                "first_action_emitted_s": task.firstActionEmittedAfter ?? -1,
                "first_action_performed_s": task.firstActionPerformedAfter ?? -1,
                "model_calls": task.modelCalls,
                "early_model_calls": task.earlyModelCalls,
                "started_early_by_s": task.startedEarlyBy,
                "actions": task.actions,
                "total_s": task.totalTime,
                "model_first_action_ms": task.modelTimings.map(\.firstActionMs),
                "model_first_token_ms": task.modelTimings.map(\.firstTokenMs),
            ] as [String: Any]
        }
        return result
    }
}
