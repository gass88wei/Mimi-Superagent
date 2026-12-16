#if MIMI_REALTIME
import AVFoundation
import Foundation

@available(macOS 14.0, *)
@main struct VoiceTests {
    @MainActor static func main() async throws {
        for model in ["vip5", "v5-live-A-2000", "other"] {
            let data = Data(#"{"type":"ready","language":"yue","protocol":"mimi-asr/1","model":"\#(model)"}"#.utf8)
            precondition(((try? RTVoiceEvent.ready(data, language: "yue")) != nil) == (model != "other"))
            precondition((try? RTVoiceEvent.ready(data, language: "zh")) == nil)
        }
        for kind in ["partial","final","error"] {
            let data = Data(#"{"type":"\#(kind)","seq":1,"text":"x"}"#.utf8)
            for next in [1,2] {
                for finishing in [false,true] {
                    let parsed = try? RTVoiceEvent.parse(data, next: next, finishing: finishing)
                    precondition((parsed != nil) == (next == 1 && (kind == "partial" || (kind == "final" && finishing))))
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 2)!
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let out = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            buffer.frameLength = 1600
            for i in 0..<1600 {
                buffer.floatChannelData![0][i] = 0.5
                buffer.floatChannelData![1][i] = 0
            }
            try out.write(from: buffer)
        }
        var audio = try RTVoiceAudio(format)
        let (stream, sink) = AsyncThrowingStream<[Float], Error>.makeStream()
        let start = ContinuousClock.now
        let task = RTVoice.play(try AVAudioFile(forReading: url), sink)
        for try await samples in stream {
            let (data, end) = audio.packet(samples)
            precondition(!end && data.count == 1280 && data.prefix(4) == Data([0,0,128,62]))
        }
        await task.value
        precondition(audio.count == 1600 && start.duration(to: .now) >= .milliseconds(95))
        for i in 1...40 { precondition(audio.packet(Array(repeating: 0, count: 320)).1 == (i == 40)) }
        var silence = try RTVoiceAudio(format)
        for _ in 0..<3 {
            while !silence.atBoundary {
                let end = silence.packet(Array(repeating: 0, count: min(silence.capacity, 1024))).1
                precondition(!end)
            }
            silence.nextSegment()
        }
        var speech = try RTVoiceAudio(format)
        while !speech.atBoundary {
            let end = speech.packet(Array(repeating: 0.25, count: min(speech.capacity, 1024))).1
            precondition(!end)
        }
        speech.nextSegment()
        precondition(speech.packet(Array(repeating: 0, count: 12800)).1)
        let (slow, limited) = AsyncThrowingStream<[Float], Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        await RTVoice.play(try AVAudioFile(forReading: url), limited).value
        do {
            for try await _ in slow {}
            fatalError("Expected overflow")
        } catch URLError.dataLengthExceedsMaximum {}
        let voice = RTVoice(port: 0, language: "zh", update: { _,_ in fatalError() }, failed: { fatalError() })
        do { try await voice.startWAV(url); fatalError() } catch URLError.badURL {}
        voice.stop()
        voice.stop()
        print("Voice offline PASS")
    }
}
#endif
