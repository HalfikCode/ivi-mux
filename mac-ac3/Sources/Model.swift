import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LogEntry: Identifiable {
    let id = UUID()
    let ok: Bool
    let text: String
    let url: URL?
}

/// UI state + conversion queue. All members are used on the main thread only.
final class Model: ObservableObject {
    enum StatusKind { case idle, working, ok, failed }

    static let audioExtensions: Set<String> = ["wav", "wave", "bwf", "rf64", "w64", "aif", "aiff", "aifc", "flac"]
    static let autoCloseDelay: TimeInterval = 1.2
    private static let bitrateKey = "bitrateKbps"

    @Published var status = "AC3 сохраняется рядом с исходным файлом."
    @Published var statusKind = StatusKind.idle
    @Published var progress: Double = 0
    @Published var log: [LogEntry] = []
    @Published private(set) var busy = false

    /// AC3 bitrate in kbit/s; remembered between launches (also used for Dock/Finder drops).
    @Published var bitrate: Int = Model.savedBitrate() {
        didSet { UserDefaults.standard.set(bitrate, forKey: Model.bitrateKey) }
    }

    /// Called after a batch where every file succeeded (the app quits).
    var onBatchSucceeded: (() -> Void)?

    private var queue: [URL] = []
    private var total = 0
    private var finished = 0
    private var okCount = 0
    private var converter: AudioConverter?
    private var autoCloseWork: DispatchWorkItem?

    private static func savedBitrate() -> Int {
        let v = UserDefaults.standard.integer(forKey: bitrateKey)
        return AudioConverter.bitrates.contains(v) ? v : AudioConverter.defaultBitrate
    }

    static func isAudio(_ url: URL) -> Bool {
        return audioExtensions.contains(url.pathExtension.lowercased())
    }

    func enqueue(_ urls: [URL]) {
        var accepted: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles])) ?? []
                accepted += items.filter { Model.isAudio($0) }.sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
            } else if Model.isAudio(url) {
                accepted.append(url)
            } else {
                addLog(false, "\(url.lastPathComponent): не аудиофайл (нужен WAV)", nil)
            }
        }
        guard !accepted.isEmpty else { return }

        autoCloseWork?.cancel()
        autoCloseWork = nil
        queue += accepted
        total += accepted.count
        pump()
    }

    private func pump() {
        guard !busy else { return }
        guard !queue.isEmpty else { finishBatch(); return }

        if converter == nil {
            guard let ff = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg"),
                  FileManager.default.isExecutableFile(atPath: ff.path) else {
                addLog(false, "FFmpeg не найден внутри приложения.", nil)
                queue.removeAll()
                total = 0; finished = 0; okCount = 0
                status = "Не удалось запустить FFmpeg."
                statusKind = .failed
                return
            }
            converter = AudioConverter(ffmpeg: ff)
        }

        busy = true
        let file = queue.removeFirst()
        let prefix = total > 1 ? "\(finished + 1) из \(total): " : ""
        let name = file.lastPathComponent
        let kbps = bitrate
        status = prefix + name
        statusKind = .working
        progress = 0

        let conv = converter!
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var lastPct = -1
            let outcome = Result<ConvertResult, Error> {
                try conv.convert(file, bitrate: kbps) { p in
                    let pct = Int(p * 100)
                    if pct == lastPct { return }
                    lastPct = pct
                    DispatchQueue.main.async {
                        self?.progress = p
                        self?.status = prefix + name + " — \(pct)%"
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch outcome {
                case .success(let r):
                    self.okCount += 1
                    var text = r.output.lastPathComponent + " · \(kbps) кбит/с"
                    if let note = r.note { text += " (\(note))" }
                    self.addLog(true, text, r.output)
                case .failure(let e):
                    self.addLog(false, "\(name): \(e.localizedDescription)", nil)
                }
                self.finished += 1
                self.busy = false
                self.pump()
            }
        }
    }

    private func finishBatch() {
        guard total > 0 else { return }
        let ok = okCount
        let all = total
        total = 0; finished = 0; okCount = 0
        progress = 1

        if ok == all {
            status = (all == 1 ? "Готово." : "Готово: \(all) файлов.") + " Окно закроется…"
            statusKind = .ok
            let work = DispatchWorkItem { [weak self] in self?.onBatchSucceeded?() }
            autoCloseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Model.autoCloseDelay, execute: work)
        } else {
            status = "Готово \(ok) из \(all), есть ошибки (см. ниже)."
            statusKind = .failed
        }
    }

    func addLog(_ ok: Bool, _ text: String, _ url: URL?) {
        log.append(LogEntry(ok: ok, text: text, url: url))
    }

    func cancelAll() {
        queue.removeAll()
        autoCloseWork?.cancel()
        converter?.cancel()
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.title = "Выберите аудиофайлы"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { enqueue(panel.urls) }
    }

    func reveal(_ entry: LogEntry) {
        guard let url = entry.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Drop onto the window: resolve file URLs (keeping the dropped order), then enqueue.
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let type = UTType.fileURL.identifier
        let relevant = providers.filter { $0.hasItemConformingToTypeIdentifier(type) }
        guard !relevant.isEmpty else { return false }

        var resolved = [URL?](repeating: nil, count: relevant.count)
        let lock = NSLock()
        let group = DispatchGroup()
        for (i, provider) in relevant.enumerated() {
            group.enter()
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                var url: URL? = nil
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let u = item as? URL {
                    url = u
                }
                lock.lock(); resolved[i] = url; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.enqueue(resolved.compactMap { $0 })
        }
        return true
    }
}
