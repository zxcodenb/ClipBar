import AppKit
import ImageIO

private enum BloodCore {
    static func classify(_ data: Data, isImage: Bool, declaredURL: Bool) -> UInt8 {
        data.withUnsafeBytes { raw in
            clipbar_classify(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, isImage, declaredURL)
        }
    }

    static func fingerprint(kind: UInt8, data: Data) -> UInt64 {
        data.withUnsafeBytes { raw in
            clipbar_fingerprint(kind, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
    }

    static func duplicateIndex(hashes: [UInt64], candidate: UInt64, startingAt start: Int) -> Int? {
        guard start >= 0, start < hashes.count else { return nil }
        let result = hashes.withUnsafeBufferPointer { buffer in
            clipbar_find_duplicate(buffer.baseAddress!.advanced(by: start), buffer.count - start, candidate)
        }
        guard result != UInt64.max else { return nil }
        return start + Int(result)
    }

    static func preview(_ text: String, maxBytes: Int) -> String {
        let input = Array(text.utf8)
        var output = [UInt8](repeating: 0, count: maxBytes)
        let copied = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                clipbar_preview(source.baseAddress, source.count, UInt64(maxBytes), destination.baseAddress, destination.count)
            }
        }
        let length = min(Int(copied), output.count)
        let result = String(decoding: output.prefix(length), as: UTF8.self)
        return input.count > length ? result + "…" : result
    }
}

struct ClipboardEntry: Codable, Identifiable {
    enum Kind: String, Codable {
        case text
        case url
        case image

        var bloodTag: UInt8 {
            switch self {
            case .text: return 0
            case .url: return 1
            case .image: return 2
            }
        }
    }

    var id: String
    var kind: Kind
    var value: String?
    var textFile: String?
    var imageFile: String?
    var imageType: String?
    var fingerprint: UInt64
    var updatedAt: Date

    var displayText: String {
        kind == .image ? "图片" : (value ?? "")
    }
}

@MainActor
final class ClipboardStore {
    private static let maxEntries = 100
    private static let maxTextBytes = 1_000_000
    private static let maxImageBytes = 20 * 1024 * 1024
    private static let thumbnailPixels = 64

    private let pasteboard = NSPasteboard.general
    private let fileManager = FileManager.default
    private let appDirectory: URL
    private let imagesDirectory: URL
    private let textDirectory: URL
    private let historyFile: URL
    private var timer: Timer?
    private var lastChangeCount: Int

    private(set) var entries: [ClipboardEntry] = []
    private(set) var isPaused: Bool
    var onChange: (() -> Void)?

    init() {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appDirectory = support.appendingPathComponent("ClipBar", isDirectory: true)
        imagesDirectory = appDirectory.appendingPathComponent("Images", isDirectory: true)
        textDirectory = appDirectory.appendingPathComponent("Texts", isDirectory: true)
        historyFile = appDirectory.appendingPathComponent("history.json")
        isPaused = UserDefaults.standard.bool(forKey: "monitoringPaused")
        lastChangeCount = pasteboard.changeCount

        do {
            try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: textDirectory, withIntermediateDirectories: true)
        } catch {
            NSLog("ClipBar: cannot create history directory: %@", error.localizedDescription)
        }
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func toggleMonitoring() {
        isPaused.toggle()
        UserDefaults.standard.set(isPaused, forKey: "monitoringPaused")
        lastChangeCount = pasteboard.changeCount
        onChange?()
    }

    func clearHistory() {
        entries.removeAll(keepingCapacity: false)
        try? fileManager.removeItem(at: historyFile)
        removeUnusedPayloads()
        onChange?()
    }

    func imageURL(for entry: ClipboardEntry) -> URL? {
        guard let imageFile = entry.imageFile else { return nil }
        let leaf = URL(fileURLWithPath: imageFile).lastPathComponent
        guard leaf == imageFile else { return nil }
        return imagesDirectory.appendingPathComponent(leaf)
    }

    func copy(_ entry: ClipboardEntry) {
        let value: String?
        let imageData: Data?
        switch entry.kind {
        case .text, .url:
            guard let text = fullText(for: entry) else { return }
            value = text
            imageData = nil
        case .image:
            guard let url = imageURL(for: entry),
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
            value = nil
            imageData = data
        }

        pasteboard.clearContents()
        switch entry.kind {
        case .text, .url:
            guard let value else { return }
            pasteboard.setString(value, forType: .string)
            if entry.kind == .url {
                pasteboard.setString(value, forType: .URL)
            }
        case .image:
            guard let imageData else { return }
            let type = NSPasteboard.PasteboardType(rawValue: entry.imageType ?? NSPasteboard.PasteboardType.png.rawValue)
            pasteboard.setData(imageData, forType: type)
        }
        lastChangeCount = pasteboard.changeCount
    }

    private func pollPasteboard() {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        guard !isPaused else { return }

        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        if let type = pasteboard.availableType(from: imageTypes),
           let raw = pasteboard.data(forType: type),
           isSupportedImage(raw) {
            addImage(raw, sourceType: type)
            return
        }

        let declaredURL = pasteboard.availableType(from: [.URL, .fileURL]) != nil
        if let object = pasteboard.readObjects(forClasses: [NSURL.self], options: nil)?.first as? URL {
            addText(object.absoluteString, declaredURL: true)
            return
        }
        guard let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL) else { return }
        addText(text, declaredURL: declaredURL)
    }

    private func isSupportedImage(_ data: Data) -> Bool {
        guard data.count <= Self.maxImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private func imageFileWithinLimits(at url: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let fileSize = (attributes[.size] as? NSNumber)?.intValue,
              fileSize > 0, fileSize <= Self.maxImageBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    func thumbnail(for entry: ClipboardEntry) -> NSImage? {
        guard entry.kind == .image,
              let url = imageURL(for: entry),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.thumbnailPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func matches(_ entry: ClipboardEntry, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if entry.kind == .image { return "图片".localizedCaseInsensitiveContains(query) }
        guard let text = fullText(for: entry) else { return false }
        return text.localizedCaseInsensitiveContains(query)
    }

    private func addText(_ text: String, declaredURL: Bool) {
        let data = Data(text.utf8)
        guard !text.isEmpty, data.count <= Self.maxTextBytes else { return }
        let classified = BloodCore.classify(data, isImage: false, declaredURL: declaredURL)
        let kind: ClipboardEntry.Kind = classified == 1 ? .url : .text
        insert(kind: kind, value: text, imageData: nil, payload: data, imageType: nil)
    }

    private func addImage(_ data: Data, sourceType: NSPasteboard.PasteboardType) {
        guard !data.isEmpty, data.count <= Self.maxImageBytes else { return }
        let classified = BloodCore.classify(data, isImage: true, declaredURL: false)
        guard classified == 2 else { return }
        insert(kind: .image, value: nil, imageData: data, payload: data, imageType: sourceType.rawValue)
    }

    private func insert(kind: ClipboardEntry.Kind, value: String?, imageData: Data?, payload: Data, imageType: String?) {
        let fingerprint = BloodCore.fingerprint(kind: kind.bloodTag, data: payload)
        let hashes = entries.map(\.fingerprint)
        var offset = 0
        while let index = BloodCore.duplicateIndex(hashes: hashes, candidate: fingerprint, startingAt: offset) {
            if entries[index].kind == kind && contentMatches(entries[index], value: value, imageData: imageData) {
                var existing = entries.remove(at: index)
                existing.updatedAt = Date()
                entries.insert(existing, at: 0)
                persist()
                onChange?()
                return
            }
            offset = index + 1
        }

        let id = UUID().uuidString
        var imageFile: String?
        var textFile: String?
        if kind == .image {
            guard let imageData, let imageType else { return }
            let ext = imageType == NSPasteboard.PasteboardType.tiff.rawValue ? "tiff" : "png"
            let imageName = "\(id).\(ext)"
            guard let url = imageURL(for: imageName) else { return }
            do {
                try imageData.write(to: url, options: .atomic)
            } catch {
                NSLog("ClipBar: failed to save clipboard image: %@", error.localizedDescription)
                return
            }
            imageFile = imageName
        } else {
            guard value != nil else { return }
            let textName = "\(id).txt"
            guard let url = textURL(for: textName) else { return }
            do {
                try payload.write(to: url, options: .atomic)
            } catch {
                NSLog("ClipBar: failed to save clipboard text: %@", error.localizedDescription)
                return
            }
            textFile = textName
        }

        let preview = value.map { BloodCore.preview($0, maxBytes: 160) }
        entries.insert(ClipboardEntry(id: id, kind: kind, value: preview, textFile: textFile, imageFile: imageFile, imageType: imageType, fingerprint: fingerprint, updatedAt: Date()), at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        removeUnusedPayloads()
        persist()
        onChange?()
    }

    private func contentMatches(_ entry: ClipboardEntry, value: String?, imageData: Data?) -> Bool {
        guard let imageData else { return fullText(for: entry) == value }
        guard let url = imageURL(for: entry),
              let existing = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return existing == imageData
    }

    private func imageURL(for imageFile: String) -> URL? {
        let leaf = URL(fileURLWithPath: imageFile).lastPathComponent
        guard leaf == imageFile else { return nil }
        return imagesDirectory.appendingPathComponent(leaf)
    }

    private func textURL(for textFile: String) -> URL? {
        let leaf = URL(fileURLWithPath: textFile).lastPathComponent
        guard leaf == textFile else { return nil }
        return textDirectory.appendingPathComponent(leaf)
    }

    private func fullText(for entry: ClipboardEntry) -> String? {
        guard let textFile = entry.textFile, let url = textURL(for: textFile) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func textFileWithinLimits(_ textFile: String) -> Bool {
        guard let url = textURL(for: textFile),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let fileSize = (attributes[.size] as? NSNumber)?.intValue else { return false }
        return fileSize > 0 && fileSize <= Self.maxTextBytes
    }

    private func load() {
        let loaded: [ClipboardEntry]
        do {
            let data = try Data(contentsOf: historyFile)
            loaded = try JSONDecoder().decode([ClipboardEntry].self, from: data)
        } catch {
            return
        }

        var entriesToKeep: [ClipboardEntry] = []
        var migrated = false
        for var entry in loaded.prefix(Self.maxEntries) {
            if entry.kind == .image {
                guard let url = imageURL(for: entry), imageFileWithinLimits(at: url) else { continue }
                if entry.imageType == nil {
                    entry.imageType = NSPasteboard.PasteboardType.png.rawValue
                    migrated = true
                }
                entriesToKeep.append(entry)
                continue
            }

            guard let value = entry.value, !value.isEmpty else { continue }
            if let textFile = entry.textFile {
                guard textFileWithinLimits(textFile) else { continue }
            } else {
                let data = Data(value.utf8)
                guard data.count <= Self.maxTextBytes else { continue }
                let textFile = "\(entry.id).txt"
                guard let url = textURL(for: textFile) else { continue }
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    continue
                }
                entry.textFile = textFile
                entry.value = BloodCore.preview(value, maxBytes: 160)
                migrated = true
            }
            entriesToKeep.append(entry)
        }
        entries = entriesToKeep
        if migrated || entries.count != loaded.count {
            removeUnusedPayloads()
            persist()
        }
    }

    private func removeUnusedPayloads() {
        removeUnusedFiles(in: imagesDirectory, retained: Set(entries.compactMap(\.imageFile)))
        removeUnusedFiles(in: textDirectory, retained: Set(entries.compactMap(\.textFile)))
    }

    private func removeUnusedFiles(in directory: URL, retained: Set<String>) {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where !retained.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    private func persist() {
        do {
            try fileManager.createDirectory(at: appDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: historyFile, options: .atomic)
        } catch {
            NSLog("ClipBar: cannot persist clipboard history: %@", error.localizedDescription)
        }
    }
}
