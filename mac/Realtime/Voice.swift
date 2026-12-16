#if MIMI_REALTIME
import AVFoundation
import Foundation

@available(macOS 14.0, *)
private final class RTLocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@available(macOS 14.0, *)
struct RTVoiceAudio {
    let rate: Int
    private(set) var count = 0
    private var heard = false
    private var quiet = 0

    init(_ format: AVAudioFormat) throws {
        guard (8000...192000).contains(format.sampleRate),
              format.sampleRate.rounded() == format.sampleRate,
              format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else { throw URLError(.cannotDecodeRawData) }
        rate = Int(format.sampleRate)
    }

    static func mono(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        guard n > 0, n <= 65536, let input = buffer.floatChannelData,
              !buffer.format.isInterleaved else { throw URLError(.cannotDecodeRawData) }
        var samples = [Float](repeating: 0, count: n)
        for c in 0..<channels {
            for i in 0..<n { samples[i] += input[c][i] / Float(channels) }
        }
        guard samples.allSatisfy({ $0.isFinite }) else { throw URLError(.cannotDecodeRawData) }
        return samples
    }

    // mimi-asr/1 accepts 30 seconds per websocket. A segment boundary
    // never ends an utterance. The caller sends the remainder on the next socket.
    var capacity: Int { rate * 30 - count }
    var atBoundary: Bool { capacity == 0 }

    mutating func nextSegment() { count = 0 }

    mutating func packet(_ samples: [Float]) -> (Data, Bool) {
        precondition(samples.count <= capacity)
        count += samples.count
        if samples.reduce(Float.zero, { $0 + $1 * $1 }) > Float(samples.count) * 0.0001 {
            heard = true
            quiet = 0
        } else if heard {
            quiet += samples.count
        }
        return (samples.withUnsafeBytes { Data($0) }, heard && quiet >= rate * 4 / 5)
    }
}

@available(macOS 14.0, *)
struct RTVoiceEvent: Decodable {
    let type: String
    let seq: Int
    let text: String

    static func ready(_ data: Data, language: String) throws {
        let info = try JSONDecoder().decode([String:String].self, from: data)
        guard info.count == 4, info["type"] == "ready", info["language"] == language,
              info["protocol"] == "mimi-asr/1",
              info["model"] == "vip5" || info["model"] == "v5-live-A-2000"
        else { throw URLError(.badServerResponse) }
    }

    static func parse(_ data: Data, next: Int, finishing: Bool) throws -> Self {
        let event = try JSONDecoder().decode(Self.self, from: data)
        guard event.seq == next,
              event.type == "partial" || (finishing && event.type == "final")
        else { throw URLError(.badServerResponse) }
        return event
    }
}

@available(macOS 14.0, *)
@MainActor final class RTVoice {
    private let port: Int
    private let language: String
    private let update: (String, Bool) -> Void
    private let failed: () -> Void
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var engine: AVAudioEngine?
    private var writer, reader, replay, timer: Task<Void, Never>?
    private var finishing = false
    private var segmentText: String?
    private var prefix = ""

    private typealias Stream = AsyncThrowingStream<[Float], Error>
    private var sink: Stream.Continuation?

    init(port: Int, language: String, update: @escaping (String, Bool) -> Void,
         failed: @escaping () -> Void) {
        self.port = port
        self.language = language
        self.update = update
        self.failed = failed
    }

    func start() async throws { try await begin(nil) }
    func startWAV(_ url: URL) async throws { try await begin(url) }

    private func closeInput() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        replay?.cancel()
        sink?.finish()
        sink = nil
    }

    func stop() {
        let old = socket
        socket = nil
        timer?.cancel()
        reader?.cancel()
        writer?.cancel()
        closeInput()
        if !finishing { old?.send(.string(#"{"op":"cancel"}"#)) { _ in } }
        old?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        session = nil
        finishing = false
        segmentText = nil
        prefix = ""
    }

    private func fail(_ ws: URLSessionWebSocketTask) {
        guard socket === ws else { return }
        stop()
        failed()
    }

    private func timeout(_ ws: URLSessionWebSocketTask, seconds: Int, startup: Bool = false) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.socket === ws else { return }
            if startup { ws.cancel() } else { self?.fail(ws) }
        }
    }

    private static func receive(_ ws: URLSessionWebSocketTask) async throws -> Data {
        guard case .string(let string) = try await ws.receive() else { throw URLError(.badServerResponse) }
        return Data(string.utf8)
    }

    private func connect(_ client: URLSession, endpoint: URL, rate: Int) async throws {
        try Task.checkCancellation()
        guard session === client else { throw CancellationError() }
        let ws = client.webSocketTask(with: endpoint)
        socket = ws
        finishing = false
        segmentText = nil
        ws.resume()
        timeout(ws, seconds: 5, startup: true)
        try await ws.send(.string(#"{"op":"start","rate":\#(rate),"format":"f32le","language":"\#(language)"}"#))
        try RTVoiceEvent.ready(await Self.receive(ws), language: language)
        try Task.checkCancellation()
        guard socket === ws else { throw CancellationError() }
        timer?.cancel()
        reader = Task { [weak self] in
            do {
                var next = 1
                while !Task.isCancelled {
                    let data = try await Self.receive(ws)
                    guard let self, self.socket === ws else { return }
                    let event = try RTVoiceEvent.parse(data, next: next, finishing: self.finishing)
                    next += 1
                    if event.type == "final" {
                        self.segmentText = event.text
                        return
                    }
                    if event.text.contains(where: { !$0.isWhitespace }) {
                        self.update(self.prefix + event.text, false)
                    }
                }
            } catch { self?.fail(ws) }
        }
    }

    private func closeSegment(final: Bool) async throws {
        if let ws = socket {
            finishing = true
            timeout(ws, seconds: 18)
            try await ws.send(.string(#"{"op":"end"}"#))
            await reader?.value
            try Task.checkCancellation()
            guard socket === ws, let text = segmentText else { throw URLError(.badServerResponse) }
            timer?.cancel()
            reader = nil
            socket = nil
            ws.cancel(with: .normalClosure, reason: nil)
            if text.contains(where: { !$0.isWhitespace }) { prefix += text }
        }
        if !prefix.isEmpty { update(prefix, final) }
        if final { prefix = "" }
    }

    private func begin(_ url: URL?) async throws {
        stop()
        guard (1...65535).contains(port), ["zh","en","ja","ko","yue"].contains(language),
              url?.isFileURL != false,
              let endpoint = URL(string: "ws://127.0.0.1:\(port)/v1/asr")
        else { throw URLError(.badURL) }
        let file = try url.map { try AVAudioFile(forReading: $0, commonFormat: .pcmFormatFloat32, interleaved: false) }
        let mic = file == nil ? AVAudioEngine() : nil
        guard let format = file?.processingFormat ?? mic?.inputNode.outputFormat(forBus: 0),
              file?.length != 0 else { throw URLError(.cannotDecodeRawData) }
        var audio = try RTVoiceAudio(format)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        let client = URLSession(configuration: config, delegate: RTLocalOnly(), delegateQueue: nil)
        session = client
        do {
            try await connect(client, endpoint: endpoint, rate: audio.rate)
            // Keep capturing across segment finalization and reconnects.
            let (stream, continuation) = Stream.makeStream()
            sink = continuation
            if let file {
                replay = Self.play(file, continuation)
            } else if let mic {
                engine = mic
                mic.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                    do {
                        continuation.yield(try RTVoiceAudio.mono(buffer))
                    } catch { continuation.finish(throwing: error) }
                }
                try mic.start()
            }
            writer = Task { [weak self] in
                do {
                    for try await samples in stream {
                        guard let self, self.session === client else { return }
                        var remainder = samples[...]
                        while !remainder.isEmpty {
                            try Task.checkCancellation()
                            if self.socket == nil {
                                try await self.connect(client, endpoint: endpoint, rate: audio.rate)
                            }
                            guard let ws = self.socket else { throw CancellationError() }
                            // The service accepts binary frames smaller than 64 KiB.
                            let chunk = remainder.prefix(min(audio.capacity, (65536 - 1) / MemoryLayout<Float>.stride))
                            let (data, end) = audio.packet(Array(chunk))
                            remainder = remainder.dropFirst(chunk.count)
                            try await ws.send(.data(data))
                            if end || audio.atBoundary {
                                try await self.closeSegment(final: end)
                                if end { audio = try RTVoiceAudio(format) }
                                else { audio.nextSegment() }
                            }
                        }
                    }
                    guard let self, self.session === client, !Task.isCancelled else { return }
                    try await self.closeSegment(final: true)
                    if self.session === client { self.stop() }
                } catch {
                    guard let self, self.session === client, !Task.isCancelled else { return }
                    self.stop()
                    self.failed()
                }
            }
        } catch {
            guard session === client else { throw CancellationError() }
            stop()
            throw error
        }
    }

    static func play(_ file: AVAudioFile, _ sink: AsyncThrowingStream<[Float], Error>.Continuation) -> Task<Void, Never> {
        Task.detached {
            do {
                let format = file.processingFormat
                let frames = AVAudioFrameCount(format.sampleRate / 50)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
                else { throw URLError(.cannotDecodeRawData) }
                let clock = ContinuousClock()
                var deadline = clock.now
                while file.framePosition < file.length {
                    try file.read(into: buffer, frameCount: frames)
                    let samples = try RTVoiceAudio.mono(buffer)
                    deadline += .seconds(Double(samples.count) / format.sampleRate)
                    try await clock.sleep(until: deadline)
                    switch sink.yield(samples) {
                    case .enqueued: continue
                    case .terminated: return
                    default: throw URLError(.dataLengthExceedsMaximum)
                    }
                }
                sink.finish()
            } catch { sink.finish(throwing: error) }
        }
    }
}
#endif
