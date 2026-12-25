import AVFoundation
import CryptoKit
import Foundation

/// The test sounds the speakers download and play. Generated locally: nothing here goes to a cloud
/// service, and the file names are the ones the panel already asks for.
enum MediaKit {
    static let sampleRate: Double = 44_100
    private static let sayPath = "/usr/bin/say"

    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("OpenBeosound/media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var speechAvailable: Bool { FileManager.default.isExecutableFile(atPath: sayPath) }

    /// Only a plain "<name>.wav" inside the media directory is servable; anything else is a path trick.
    /// It is the only check between a request from any device on the network and the disk.
    static func fileURL(_ name: String, in folder: URL = directory) -> URL? {
        guard name.hasSuffix(".wav"), !name.contains("/"), !name.contains(".."),
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // — the standard set ————————————————————————————————————————————

    private static let spoken: [(name: String, text: String, channel: Channel)] = [
        ("word-left.wav",       "Left. Left speaker.",   .left),
        ("word-right.wav",      "Right. Right speaker.", .right),
        ("word-left-mono.wav",  "Left. Left speaker.",   .mono),
        ("word-right-mono.wav", "Right. Right speaker.", .mono),
        ("speaker-a.wav",       "This is speaker A.",    .mono),
        ("speaker-b.wav",       "This is speaker B.",    .mono),
        ("speaker-c.wav",       "This is speaker C.",    .mono),
    ]

    private enum Channel { case mono, left, right }

    /// Serialises ensureFiles(): the launch task and Regenerate call it with no coordination between
    /// them, and two overlapping calls would each run `say` for the same missing file.
    private static let generationLock = NSLock()

    /// Creates whatever is missing and returns the file names, excluding the on-demand say-* cache.
    @discardableResult
    static func ensureFiles(force: Bool = false) -> [String] {
        generationLock.lock()
        defer { generationLock.unlock() }
        let fm = FileManager.default
        pruneSpeechCache()

        func path(_ name: String) -> URL { directory.appendingPathComponent(name) }
        func needed(_ name: String) -> Bool { force || !fm.fileExists(atPath: path(name).path) }

        let beep = tone(880, seconds: 0.25)
        let gap = silence(0.2)
        if needed("beep-a.wav") { writeWAV(path("beep-a.wav"), left: beep + gap + silence(0.6), right: nil) }
        if needed("beep-b.wav") { writeWAV(path("beep-b.wav"), left: beep + gap + beep + silence(0.4), right: nil) }
        if needed("beep-c.wav") { writeWAV(path("beep-c.wav"), left: beep + gap + beep + gap + beep + silence(0.2), right: nil) }
        if needed("left-only.wav") {
            let t = tone(660, seconds: 0.6) + silence(0.4)
            writeWAV(path("left-only.wav"), left: t, right: [Float](repeating: 0, count: t.count))
        }
        if needed("right-only.wav") {
            let t = tone(660, seconds: 0.6) + silence(0.4)
            writeWAV(path("right-only.wav"), left: [Float](repeating: 0, count: t.count), right: t)
        }
        if needed("sweep.wav") {
            let n = Int(sampleRate * 2)
            let s = (0..<n).map { i -> Float in
                let t = Double(i) / sampleRate
                return Float(0.4 * sin(2 * .pi * (100 + t / 2 * 900) * t))
            }
            writeWAV(path("sweep.wav"), left: s, right: nil)
        }

        // Speech is rendered once per distinct sentence and then panned, so "Left…" is synthesised once.
        var rendered: [String: [Float]] = [:]
        var loggedSpeechFailure = false
        func voiced(_ text: String) -> [Float]? {
            if let cached = rendered[text] { return cached }
            switch synthesise(text: text, voice: Prefs.speechVoice) {
            case .failure(let error):
                // Logged once per call, not once per sentence: a missing/renamed voice would otherwise
                // repeat the same line up to nine times for one Regenerate.
                if !loggedSpeechFailure {
                    loggedSpeechFailure = true
                    let message = error.errorDescription ?? "unknown error"
                    AppLog.shared.add("speech synthesis with voice “\(Prefs.speechVoice)” failed: \(message) — keeping any existing clips; where none exist, the full panel plays beeps in their place and the speaker tests in the popover and the Control window fail", .warn)
                }
                return nil
            case .success(let pcm):
                let padded = silence(0.15) + normalise(pcm) + silence(0.3)
                rendered[text] = padded
                return padded
            }
        }

        for item in spoken where needed(item.name) {
            guard let mono = voiced(item.text) else {
                // No speech on this machine: the panel falls back to beeps, and the app says so.
                continue
            }
            switch item.channel {
            case .mono:  writeWAV(path(item.name), left: mono, right: nil)
            case .left:  writeWAV(path(item.name), left: mono, right: [Float](repeating: 0, count: mono.count))
            case .right: writeWAV(path(item.name), left: [Float](repeating: 0, count: mono.count), right: mono)
            }
        }

        // One stereo track that says "Left" on the left, then "Right" on the right. Unlike an overlay,
        // a normal playback source is routed by the pair, so this is what proves the channels end to end.
        if needed("stereo-test.wav") {
            let spokenLeft = voiced("Left. Left speaker."), spokenRight = voiced("Right. Right speaker.")
            // Tones stand in when there is no speech, but never replace a track that already exists:
            // like the spoken clips above, it is kept when the voice fails.
            if (spokenLeft != nil && spokenRight != nil) || !fm.fileExists(atPath: path("stereo-test.wav").path) {
                let l = spokenLeft ?? (tone(660, seconds: 0.6) + silence(0.6))
                let r = spokenRight ?? (tone(880, seconds: 0.6) + silence(0.6))
                let left = l + [Float](repeating: 0, count: r.count)
                let right = [Float](repeating: 0, count: l.count) + r
                writeWAV(path("stereo-test.wav"), left: left, right: right)
            }
        }

        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".wav") && !$0.hasPrefix("say-") }.sorted()
    }

    // — speech on demand ————————————————————————————————————————————

    enum SpeechError: LocalizedError {
        case unavailable, empty, failed(String)
        var errorDescription: String? {
            switch self {
            case .unavailable:    return "speech synthesis is not available on this Mac"
            case .empty:          return "the text is empty"
            case .failed(let m):  return "could not render the speech: \(m)"
            }
        }
    }

    /// Renders arbitrary text to a cached WAV and returns its file name.
    static func say(text raw: String, voice: String) throws -> String {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(400).description
        guard !text.isEmpty else { throw SpeechError.empty }
        guard speechAvailable else { throw SpeechError.unavailable }

        let digest = SHA256.hash(data: Data("\(voice)|\(text)".utf8))
        let name = "say-" + digest.map { String(format: "%02x", $0) }.joined().prefix(12) + ".wav"
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return name
        }
        switch synthesise(text: text, voice: voice) {
        case .failure(let error):
            throw error
        case .success(let pcm):
            guard writeWAV(url, left: silence(0.15) + normalise(pcm) + silence(0.3), right: nil) else {
                throw SpeechError.failed("could not write the audio file")
            }
            capSpeechCache()
            return name
        }
    }

    /// Installed voices of every language, by the name `say -v` accepts, sorted. Cached for the
    /// process's lifetime: this spawns `say -v ?`, and without a cache every /info and every /say request
    /// would spawn it again — the installed voice list does not change while the app is running.
    private static var cachedVoices: [String]?
    private static let voicesLock = NSLock()
    static func voices() -> [String] {
        voicesLock.lock()
        defer { voicesLock.unlock() }
        if let cachedVoices { return cachedVoices }
        guard speechAvailable else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sayPath)
        p.arguments = ["-v", "?"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let out = String(data: data, encoding: .utf8) else { return [] }

        // Each line is "<name><padding><locale>  # sample sentence". The padding is not reliably two
        // spaces for long names, so the locale is identified as the last token before the comment and
        // removed, leaving names like "Eddy (English (US))" that `say -v` actually accepts.
        var names: Set<String> = []
        for line in out.split(separator: "\n") {
            guard let hash = line.firstIndex(of: "#") else { continue }
            var name = line[line.startIndex..<hash].trimmingCharacters(in: .whitespaces)
            if let space = name.lastIndex(of: " ") {
                let tail = name[name.index(after: space)...]
                let looksLikeLocale = tail.count <= 12 && (tail.contains("_") || tail.contains("-"))
                    && tail.allSatisfy { $0.isLetter || $0 == "_" || $0 == "-" || $0.isNumber }
                if looksLikeLocale { name = String(name[..<space]).trimmingCharacters(in: .whitespaces) }
            }
            guard !name.isEmpty else { continue }
            names.insert(name)
        }
        let sorted = names.sorted()
        cachedVoices = sorted
        return sorted
    }

    /// macOS's own synthesiser, asked for 16-bit 44.1 kHz so no resampling is needed afterwards.
    /// Returns the real failure reason (stderr, or the decode error) rather than a bare nil, so a
    /// missing voice or bad text is diagnosable instead of always reading as "produced no audio".
    private static func synthesise(text: String, voice: String) -> Result<[Float], SpeechError> {
        guard speechAvailable else { return .failure(.failed("speech synthesis is not available on this Mac")) }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("obs-say-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: sayPath)
        // "--" ends option parsing: without it, text starting with "-" (for example "-5 dB", "--left") is
        // parsed by say's getopt-style argument handling as an option instead of the text to speak.
        p.arguments = ["-v", voice, "--data-format=LEI16@44100", "-o", tmp.path, "--", text]
        p.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        p.standardError = errPipe
        guard (try? p.run()) != nil else { return .failure(.failed("could not launch /usr/bin/say")) }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(.failed(stderr.isEmpty ? "say exited with status \(p.terminationStatus)" : stderr))
        }
        guard let samples = loadSamples(tmp) else { return .failure(.failed("could not decode the rendered audio")) }
        return .success(samples)
    }

    /// Reads any audio file the system can decode into mono 44.1 kHz float samples.
    private static func loadSamples(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        guard (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData else { return nil }

        let count = Int(buffer.frameLength)
        var mono = [Float](repeating: 0, count: count)
        let channelCount = Int(format.channelCount)
        for i in 0..<count {
            var sum: Float = 0
            for c in 0..<channelCount { sum += channels[c][i] }
            mono[i] = sum / Float(channelCount)
        }
        guard abs(format.sampleRate - sampleRate) > 1 else { return mono }

        // 'say' honoured a different rate than asked: resample linearly rather than fail.
        let ratio = format.sampleRate / sampleRate
        let outCount = Int(Double(count) / ratio)
        return (0..<outCount).map { i in
            let position = Double(i) * ratio
            let low = Int(position), high = min(low + 1, count - 1)
            let t = Float(position - Double(low))
            return mono[low] * (1 - t) + mono[high] * t
        }
    }

    /// The clips the speakers can fetch right now, without generating anything.
    static func availableFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".wav") && !$0.hasPrefix("say-") }.sorted()
    }

    /// Keeps the newest `limit` rendered sentences, so typing new text again and again cannot fill the disk.
    private static func capSpeechCache(limit: Int = 100) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let clips = names.filter { $0.hasPrefix("say-") }.map { name -> (URL, Date) in
            let url = directory.appendingPathComponent(name)
            return (url, (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in clips.dropFirst(limit) { try? fm.removeItem(at: url) }
    }

    private static func pruneSpeechCache() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("say-") {
            let url = directory.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? nil
            if let modified, modified < cutoff { try? fm.removeItem(at: url) }
        }
    }

    // — sample helpers ————————————————————————————————————————————

    private static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(sampleRate * seconds))
    }

    private static func tone(_ frequency: Double, seconds: Double, amplitude: Float = 0.5) -> [Float] {
        let n = Int(sampleRate * seconds)
        return (0..<n).map { i in
            // Short fades stop the click a hard edge would make on a speaker this size.
            let envelope = Float(min(1.0, Double(i) / (sampleRate * 0.01), Double(n - i) / (sampleRate * 0.02)))
            return amplitude * envelope * Float(sin(2 * .pi * frequency * Double(i) / sampleRate))
        }
    }

    /// Peak-normalises to 0.95: these clips play at a fixed overlay volume, so a quiet render is a
    /// usability problem rather than a cosmetic one.
    private static func normalise(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0.0001 else { return samples }
        let gain = 0.95 / peak
        return samples.map { max(-1, min(1, $0 * gain)) }
    }

    /// Canonical 16-bit PCM RIFF/WAVE. Written by hand so there is no dependency and no surprise chunk.
    @discardableResult
    private static func writeWAV(_ url: URL, left: [Float], right: [Float]?) -> Bool {
        let channels = right == nil ? 1 : 2
        let frames = right == nil ? left.count : min(left.count, right!.count)
        let bytesPerSample = 2
        let dataBytes = frames * channels * bytesPerSample

        var out = Data(capacity: 44 + dataBytes)
        func ascii(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }

        ascii("RIFF"); u32(UInt32(36 + dataBytes)); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate))
        u32(UInt32(Int(sampleRate) * channels * bytesPerSample))
        u16(UInt16(channels * bytesPerSample)); u16(16)
        ascii("data"); u32(UInt32(dataBytes))

        var pcm = [Int16]()
        pcm.reserveCapacity(frames * channels)
        for i in 0..<frames {
            pcm.append(Int16(max(-1, min(1, left[i])) * 32_767))
            if let right { pcm.append(Int16(max(-1, min(1, right[i])) * 32_767)) }
        }
        pcm.withUnsafeBufferPointer { out.append(Data(buffer: $0)) }
        do {
            // The uninstaller may have removed the folder while the app went on running.
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.write(to: url, options: .atomic)
            return true
        } catch {
            // Logged, or a speaker's 404 for this clip would have no visible cause.
            AppLog.shared.add("could not write \(url.lastPathComponent): \(error.localizedDescription)", .error)
            return false
        }
    }
}
