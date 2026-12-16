import Foundation

// Used only by tools.realtime.voice_probe. No microphone or provider credentials.
@main @MainActor
struct VoiceProbe {
    static func main() async throws {
        guard #available(macOS 14, *) else { exit(2) }
        var finals = [String]()
        var rejected = false
        let client = RTVoice(port: Int(CommandLine.arguments[1])!, language: "zh",
            update: { text, final in
                if text.isEmpty { rejected = true }
                if final { finals.append(text) }
            }, failed: {
                print("ASR loopback failed")
                exit(1)
            })
        try await client.startWAV(URL(fileURLWithPath: CommandLine.arguments[2]))
        for _ in 0..<420 {
            try await Task.sleep(for: .milliseconds(100))
            if finals.count == 2 { break }
        }
        client.stop()
        guard !rejected, finals == ["第一段第二段", "新指令"] else {
            print("Unexpected segmentation", finals)
            exit(1)
        }
        print("VoiceProbe PASS: continuous socket rollover and new intent, synthetic decoder")
    }
}
