import AVFoundation
import Speech

/// Turns buffers from MicCapture into utterances using Apple Speech.
///
/// One audio engine runs for the whole session. Recognition is restarted after each utterance:
/// an utterance ends when the transcript has not changed for `endpointSilence` seconds.
final class SpeechPipeline {
    enum Failure: Error, CustomStringConvertible {
        case speechDenied, recognizerUnavailable

        var description: String {
            switch self {
            case .speechDenied: "Speech recognition access was denied."
            case .recognizerUnavailable: "Speech recognition is not available for this language."
            }
        }
    }

    /// Called on the main queue with the transcript so far of the utterance in progress.
    var onPartial: ((String) -> Void)?
    /// Called on the main queue once per finished utterance.
    var onUtterance: ((String) -> Void)?

    /// Seconds without a transcript change that end an utterance.
    var endpointSilence: TimeInterval = 0.7

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    // Main queue only.
    private var task: SFSpeechRecognitionTask?
    private var current = ""
    private var endpoint: DispatchWorkItem?
    private var running = false
    private(set) var onDevice = false
    private(set) var restarts = 0
    private(set) var lastError = ""

    static func requestSpeechPermission() async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw Failure.speechDenied }
    }

    func start() throws {
        guard !running else { return }
        guard let recognizer, recognizer.isAvailable else { throw Failure.recognizerUnavailable }

        running = true
        beginRecognition()
    }

    func stop() {
        guard running else { return }
        running = false
        endpoint?.cancel()
        endpoint = nil
        endRecognition()
        current = ""
    }

    // MARK: - Audio thread

    func receive(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { request }?.append(buffer)
    }

    // MARK: - Recognition (main queue)

    private func beginRecognition() {
        guard running, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        onDevice = recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = onDevice

        lock.lock()
        self.request = request
        lock.unlock()

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                self?.handle(result: result, error: error, for: request)
            }
        }
    }

    private func endRecognition() {
        lock.lock()
        let old = request
        request = nil
        lock.unlock()
        old?.endAudio()
        task?.cancel()
        task = nil
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, for request: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        let isCurrent = request === self.request
        lock.unlock()
        guard running, isCurrent else { return }

        if let result {
            let text = result.bestTranscription.formattedString
            if text != current {
                current = text
                onPartial?(text)
                scheduleEndpoint()
            }
            if result.isFinal {
                finishUtterance()
                return
            }
        }
        if let error {
            // Long silences end a task with an error; start a fresh one.
            lastError = (error as NSError).localizedDescription
            finishUtterance(restartAfter: 0.3)
        }
    }

    private func scheduleEndpoint() {
        endpoint?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.finishUtterance() }
        endpoint = item
        DispatchQueue.main.asyncAfter(deadline: .now() + endpointSilence, execute: item)
    }

    private func finishUtterance(restartAfter delay: TimeInterval = 0) {
        endpoint?.cancel()
        endpoint = nil
        let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
        current = ""
        endRecognition()
        if !text.isEmpty {
            onUtterance?(text)
        }
        restarts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.task == nil else { return }
            self.beginRecognition()
        }
    }
}
