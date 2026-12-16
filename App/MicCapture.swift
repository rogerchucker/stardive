import AVFoundation
import SonioxSpeech
import Synchronization

/// One audio engine per session. Each tap belongs to a single destination, so a late buffer
/// from an earlier session can never be delivered to a new recognizer.
final class MicCapture {
    enum Destination {
        case soniox(SonioxSpeechRecognizer)
        case apple(SpeechPipeline)
        case meterOnly
    }

    enum Failure: LocalizedError {
        case noInput
        var errorDescription: String? { "No microphone input is available. Check your audio device and try again." }
    }

    static let outputSampleRate: Double = 16_000
    private let engine = AVAudioEngine()
    private let meter = Mutex((buffers: 0, level: Float.zero))
    private var running = false

    var stats: (buffers: Int, level: Float) { meter.withLock { $0 } }

    func start(_ destination: Destination) throws {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
        do {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else { throw Failure.noInput }
            let converter = Mutex(PCM16Converter(inputSampleRate: format.sampleRate, outputSampleRate: Self.outputSampleRate))
            let size: AVAudioFrameCount = if case .apple = destination { 1024 } else { 2048 }
            try input.installAudioTap(onBus: 0, bufferSize: size, format: format) { [weak self] buffer, _ in
                guard let self, buffer.frameLength > 0 else { return }
                if case .apple(let speech) = destination {
                    speech.receive(AVAudioPCMBuffer(copying: buffer))
                }
                guard case .float(let channel) = buffer.channelData(0) else { return }
                channel.withUnsafeBufferPointer { samples in
                    var sum: Float = 0
                    for sample in samples { sum += sample * sample }
                    self.meter.withLock {
                        $0.buffers += 1
                        $0.level = min(1, (sum / Float(samples.count)).squareRoot() * 8)
                    }
                    if case .soniox(let recognizer) = destination {
                        recognizer.append(pcm16: converter.withLock { $0.convert(samples) })
                    }
                }
            }
            engine.prepare()
            try engine.start()
            running = true
        } catch {
            releaseInput()
            throw error
        }
    }

    func stop() {
        guard running else { return }
        running = false
        releaseInput()
    }

    private func releaseInput() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
