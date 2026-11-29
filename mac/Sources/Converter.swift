import Foundation

struct ConvertError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { return message }
}

struct ConvertResult {
    let output: URL
    let note: String?
}

/// Runs the bundled ffmpeg: WAV -> MP4 with a single AAC 512k stream. Same logic as the Windows build.
final class AudioConverter {
    static let maxChannels = 8
    private static let bitrate = "512k"
    private static let aacRates: Set<Int> = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    private static let layoutChannels: [String: Int] = [
        "mono": 1, "stereo": 2, "downmix": 2, "binaural": 2,
        "2.1": 3, "3.0": 3, "3.0(back)": 3,
        "4.0": 4, "quad": 4, "quad(side)": 4, "3.1": 4,
        "5.0": 5, "5.0(side)": 5, "4.1": 5,
        "5.1": 6, "5.1(side)": 6, "6.0": 6, "6.0(front)": 6, "hexagonal": 6, "3.1.2": 6,
        "6.1": 7, "6.1(back)": 7, "6.1(front)": 7, "7.0": 7, "7.0(front)": 7,
        "7.1": 8, "7.1(wide)": 8, "7.1(wide-side)": 8, "5.1.2": 8, "octagonal": 8, "cube": 8,
        "5.1.4": 10, "7.1.2": 10, "7.1.4": 12, "7.2.3": 12, "9.1.4": 14, "9.1.6": 16,
        "hexadecagonal": 16, "22.2": 24,
    ]

    // Same speakers, different naming: relabel so players see a standard layout.
    private static let equivalent: [String: String] = ["5.1(side)": "5.1", "5.0(side)": "5.0"]
    private static let defaultByCount: [Int: String] = [1: "mono", 2: "stereo", 3: "3.0", 4: "4.0", 5: "5.0", 6: "5.1", 7: "6.1", 8: "7.1"]

    private let ffmpeg: URL
    private let lock = NSLock()
    private var current: Process?
    private var currentPart: URL?
    private var cancelled = false

    init(ffmpeg: URL) { self.ffmpeg = ffmpeg }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Kills the running ffmpeg and removes the partial output. Safe to call from any thread.
    func cancel() {
        lock.lock()
        cancelled = true
        let p = current
        let part = currentPart
        lock.unlock()
        if let p = p, p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline { usleep(50_000) }
        }
        if let part = part { try? FileManager.default.removeItem(at: part) }
    }

    private struct ProbeInfo {
        var duration: Double = 0
        var sampleRate = 0
        var layout = ""
        var channels = 0
    }

    private struct RunResult {
        let code: Int32
        let stderr: String
    }

    func convert(_ input: URL, progress: @escaping (Double) -> Void) throws -> ConvertResult {
        let info = try probe(input)
        if info.channels > AudioConverter.maxChannels {
            throw ConvertError("\(info.channels) каналов, а AAC поддерживает максимум \(AudioConverter.maxChannels).")
        }

        var output = AudioConverter.uniqueOutput(for: input)
        let part = output.appendingPathExtension("part")
        lock.lock(); currentPart = part; lock.unlock()
        defer { lock.lock(); currentPart = nil; lock.unlock() }

        var relabel = AudioConverter.equivalent[info.layout.lowercased()]
        var note: String? = nil
        var r = try encode(input, part, info, relabel, progress)
        if r.code != 0, !isCancelled,
           r.stderr.range(of: "Unsupported channel layout", options: .caseInsensitive) != nil,
           let fallback = AudioConverter.defaultByCount[info.channels] {
            relabel = fallback
            note = "нестандартная раскладка «\(info.layout)» размечена как \(fallback), без сведения"
            r = try encode(input, part, info, relabel, progress)
        }

        if isCancelled {
            try? FileManager.default.removeItem(at: part)
            throw ConvertError("Отменено.")
        }
        if r.code != 0 || AudioConverter.fileSize(part) == 0 {
            try? FileManager.default.removeItem(at: part)
            throw ConvertError(AudioConverter.lastError(r.stderr))
        }

        var attempt = 0
        while true {
            do {
                try FileManager.default.moveItem(at: part, to: output) // never overwrites
                break
            } catch {
                attempt += 1
                if attempt > 20 || !FileManager.default.fileExists(atPath: part.path) { throw error }
                output = AudioConverter.uniqueOutput(for: input)
            }
        }
        return ConvertResult(output: output, note: note)
    }

    private func probe(_ input: URL) throws -> ProbeInfo {
        let r = try run(["-hide_banner", "-nostdin", "-i", input.path], onLine: nil)
        let err = r.stderr
        guard let m = AudioConverter.match(#"Stream #\d+:\d+.*?: Audio: .*?, (\d+) Hz, ([^,\r\n]+)"#, err) else {
            if AudioConverter.match(#"Stream #\d+:\d+"#, err) != nil { throw ConvertError("В файле нет аудиопотока.") }
            throw ConvertError("Не удалось прочитать файл: " + AudioConverter.lastError(err))
        }
        var info = ProbeInfo()
        info.sampleRate = Int(m[1]) ?? 0
        info.layout = m[2].trimmingCharacters(in: .whitespaces)
        if let n = AudioConverter.match(#"^(\d+) channels"#, info.layout) {
            info.channels = Int(n[1]) ?? 0
        } else {
            info.channels = AudioConverter.layoutChannels[info.layout.lowercased()] ?? 0
        }
        if let d = AudioConverter.match(#"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)"#, err) {
            info.duration = (Double(d[1]) ?? 0) * 3600 + (Double(d[2]) ?? 0) * 60 + (Double(d[3]) ?? 0)
        }
        return info
    }

    private func encode(_ input: URL, _ part: URL, _ info: ProbeInfo, _ relabel: String?,
                        _ progress: @escaping (Double) -> Void) throws -> RunResult {
        var a = ["-hide_banner", "-nostdin", "-y", "-i", input.path, "-map", "0:a:0"]
        if let target = relabel, info.channels > 0 {
            let map = (0..<info.channels).map { String($0) }.joined(separator: "|")
            a += ["-af", "channelmap=map=\(map):channel_layout=\(target)"]
        }
        a += ["-c:a", "aac", "-b:a", AudioConverter.bitrate]
        var outRate = info.sampleRate
        if !AudioConverter.aacRates.contains(outRate) {
            outRate = 48000
            a += ["-ar", "48000"]
        }
        // Full 20 kHz band: without it the native encoder undershoots 512k noticeably on stereo.
        if outRate >= 44100 { a += ["-cutoff", "20000"] }
        a += ["-movflags", "+faststart", "-f", "mp4", "-progress", "pipe:1", "-nostats", part.path]

        let duration = info.duration
        return try run(a) { line in
            guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
            progress(max(0, min(1, us / 1e6 / duration)))
        }
    }

    private func run(_ args: [String], onLine: ((String) -> Void)?) throws -> RunResult {
        if isCancelled { throw ConvertError("Отменено.") }

        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        let group = DispatchGroup()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let h = outPipe.fileHandleForReading
            var buf = Data()
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let lineData = buf.subdata(in: buf.startIndex..<nl)
                    buf.removeSubrange(buf.startIndex...nl)
                    if let line = String(data: lineData, encoding: .utf8) {
                        onLine?(line.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }
            group.leave()
        }

        do {
            try p.run()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            group.wait()
            throw ConvertError("Не удалось запустить FFmpeg: \(error.localizedDescription)")
        }

        lock.lock(); current = p; lock.unlock()
        if isCancelled { p.terminate() }
        p.waitUntilExit()
        group.wait()
        lock.lock(); current = nil; lock.unlock()

        return RunResult(code: p.terminationStatus, stderr: String(decoding: errData, as: UTF8.self))
    }

    static func uniqueOutput(for input: URL) -> URL {
        let dir = input.deletingLastPathComponent()
        let name = input.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name + ".mp4")
        var i = 1
        while fm.fileExists(atPath: candidate.path) || fm.fileExists(atPath: candidate.path + ".part") {
            candidate = dir.appendingPathComponent("\(name) (\(i)).mp4")
            i += 1
        }
        return candidate
    }

    private static func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return 0 }
        return n.int64Value
    }

    private static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i -> String in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    static func lastError(_ s: String) -> String {
        let lines = s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let re = try? NSRegularExpression(pattern: "error|unsupported|invalid|could not|cannot|denied|no such",
                                          options: [.caseInsensitive])
        for l in lines.reversed() {
            let ns = l as NSString
            if let re = re, re.firstMatch(in: l, options: [], range: NSRange(location: 0, length: ns.length)) != nil {
                return l.replacingOccurrences(of: #"^\[[^\]]+\]\s*"#, with: "", options: .regularExpression)
            }
        }
        return lines.last ?? "неизвестная ошибка FFmpeg"
    }
}
