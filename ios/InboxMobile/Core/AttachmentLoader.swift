import CryptoKit
import Foundation
import ImageIO
import UIKit

/// 첨부 받기·캐시.
/// 데스크는 서버와 같은 맥이라 로컬 경로를 바로 열지만, 아이폰은 서버에 받기(POST /api/download-attachment)를 시킨 뒤
/// GET /api/attachments 로 바이트를 받아 앱 캐시 폴더에 파일로 둔다. 말풍선에는 그 파일의 썸네일(최대 520px)을 쓴다
@MainActor
final class AttachmentLoader {
    enum LoadError: LocalizedError {
        case noSource
        case autoFailed
        var errorDescription: String? {
            switch self {
            case .noSource: return "원본 링크가 없어 받을 수 없어요"
            case .autoFailed: return "받기에 실패했어요 · 다시 받기를 눌러 주세요"
            }
        }
    }

    /// 말풍선 썸네일 최대 변 (데스크 MediaRenderer 와 같음)
    static let thumbnailPixel = 520
    /// 크게 보기 사진 최대 변 (원본 그대로 풀면 메모리가 크다)
    static let fullPixel = 3000
    /// 여러 장 개수를 모를 때 끝(404)까지 확인하는 최대 장수
    static let probeLimit = 30

    private let api: APIClient
    let directory: URL
    /// 디스크 캐시 용량 한도. 넘으면 오래 안 쓴 메시지 폴더부터 지운다
    var diskLimit: Int = 300 * 1024 * 1024
    private var thumbs = ImageLRU(limit: 240)
    /// 받기 응답으로 알게 된 장수 (데스크는 폴더를 직접 세지만 아이폰은 응답 paths 로 안다)
    private var counts: [String: Int] = [:]
    /// 같은 파일을 동시에 두 번 받지 않게 진행 중 요청을 묶는다
    private var inflight: [String: Task<URL?, Error>] = [:]
    /// 받기가 실패한 첨부 ("chatId|messageId"). 세션 동안 썸네일·방 열 때 자동 받기가 다시 서버에 받기를 시키지 않는다.
    /// 사용자가 '다운로드·다시 다운로드'를 눌러 성공하면 지운다
    private var failedDownloads: Set<String> = []

    init(api: APIClient, directory: URL? = nil) {
        self.api = api
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InboxAttachments", isDirectory: true)
    }

    // MARK: 서버에 받기

    /// 서버에 받기를 시킨다 (맥 ~/Downloads/kakao-inbox). force 면 다시 받고 앱 캐시도 비운다
    func download(chatId: String, messageId: String, force: Bool = false, timeout: TimeInterval = 180) async throws -> DownloadedMedia {
        let key = "\(chatId)|\(messageId)"
        let data: Data
        do {
            data = try await api.data(
                ChatPaths.downloadPath,
                body: ChatPaths.downloadBody(chatId: chatId, messageId: messageId, force: force),
                timeout: timeout
            )
        } catch {
            // 방을 떠나 끊긴 것(취소)은 실패로 치지 않는다
            if !Task.isCancelled && !Self.isCancellation(error) { failedDownloads.insert(key) }
            throw error
        }
        guard let media = try? JSONDecoder().decode(DownloadedMedia.self, from: data) else {
            failedDownloads.insert(key)
            throw APIError.server(0, "응답 형식이 달라요")
        }
        if media.partial == true { failedDownloads.insert(key) } else { failedDownloads.remove(key) }
        // 이미 받아 둔 첨부는 {path, cached:true} 뿐이라 paths 가 없을 수 있다
        if let n = media.paths?.count ?? media.count, n > 0 { counts[messageId] = n }
        if force { removeCached(chatId: chatId, messageId: messageId) }
        return media
    }

    // MARK: 파일

    /// 알고 있는 장수. 1순위 첨부 imageUrls 수, 다음 받기 응답, 없으면 1
    func expectedCount(_ entry: Entry) -> Int {
        if entry.attachmentCount > 0 { return entry.attachmentCount }
        return counts[entry.id] ?? 1
    }

    /// 개수를 확실히 모르는 여러 장 사진은 404 까지 확인한다
    private func shouldProbe(_ entry: Entry) -> Bool {
        entry.attachmentCount == 0 && counts[entry.id] == nil && entry.type == "multi_photo"
    }

    /// 이번 세션에 받기가 실패한 첨부인지 (자동 받기가 건너뛴다)
    func autoDownloadFailed(chatId: String, messageId: String) -> Bool {
        failedDownloads.contains("\(chatId)|\(messageId)")
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return false
    }

    /// index 번째 파일의 캐시 경로. nil 이면 그 index 는 없다(여러 장의 끝).
    /// 서버가 404 면(아직 안 받음) 받기를 한 번만 시키고 다시 받는다.
    /// auto(말풍선 썸네일)면 이번 세션에 받기가 실패한 첨부는 받기를 다시 시키지 않는다
    func file(chatId: String, entry: Entry, index: Int, auto: Bool = false) async throws -> URL? {
        if let hit = cachedFile(chatId: chatId, messageId: entry.id, index: index) { return hit }
        let key = "\(chatId)|\(entry.id)|\(index)"
        if let running = inflight[key] { return try await running.value }
        let task = Task<URL?, Error> { [weak self] in
            guard let self else { return nil }
            return try await self.fetch(chatId: chatId, entry: entry, index: index, auto: auto)
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        return try await task.value
    }

    /// 앞에서부터 limit 장까지 받는다
    func files(chatId: String, entry: Entry, limit: Int = .max, auto: Bool = false) async throws -> [URL] {
        let probe = shouldProbe(entry)
        var out: [URL] = []
        var index = 0
        while index < min(limit, probe ? Self.probeLimit : expectedCount(entry)) {
            guard let url = try await file(chatId: chatId, entry: entry, index: index, auto: auto) else { break }
            out.append(url)
            index += 1
        }
        if probe, !out.isEmpty, out.count < Self.probeLimit, out.count < limit { counts[entry.id] = out.count }
        return out
    }

    private func fetch(chatId: String, entry: Entry, index: Int, auto: Bool) async throws -> URL? {
        let path = ChatPaths.attachment(chatId: chatId, messageId: entry.id, index: index)
        do {
            return try await save(api.download(path, timeout: 180), chatId: chatId, entry: entry, index: index)
        } catch APIError.server(404, _) {
            // 두 번째 장부터의 404 는 '끝'으로 본다 (받기를 다시 시키면 무한 반복)
            if index > 0 { return nil }
            guard entry.hasDownloadUrl || entry.isDownloaded else { throw LoadError.noSource }
            // 썸네일이 화면에 다시 나올 때마다 실패한 받기를 반복하지 않는다
            if auto && autoDownloadFailed(chatId: chatId, messageId: entry.id) { throw LoadError.autoFailed }
            let media = try await download(chatId: chatId, messageId: entry.id)
            if media.partial == true { throw APIError.server(0, "일부만 받았어요 · 다시 받기를 눌러 주세요") }
            do {
                return try await save(api.download(path, timeout: 180), chatId: chatId, entry: entry, index: index)
            } catch APIError.server(404, _) {
                // 받기는 됐다는데 여전히 없으면 실패로 기억한다
                failedDownloads.insert("\(chatId)|\(entry.id)")
                return nil
            }
        }
    }

    /// 받은 임시 파일을 캐시 폴더로 옮긴다 (본문 전체를 메모리에 올리지 않는다)
    private func save(_ result: (file: URL, http: HTTPURLResponse?), chatId: String, entry: Entry, index: Int) async throws -> URL {
        let head = (try? FileHandle(forReadingFrom: result.file)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 12)
        } ?? Data()
        let name = Self.fileName(
            disposition: result.http?.value(forHTTPHeaderField: "Content-Disposition"),
            fallback: expectedCount(entry) > 1 || index > 0 ? "\(entry.id)_\(index + 1)" : entry.mediaTitle,
            data: head
        )
        let folder = messageFolder(chatId: chatId, messageId: entry.id).appendingPathComponent(String(index), isDirectory: true)
        let target = folder.appendingPathComponent(name)
        let source = result.file
        let root = directory
        let limit = diskLimit
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            defer { try? fm.removeItem(at: source) }
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: target)
            Self.trim(root: root, limit: limit)
        }.value
        return target
    }

    func cachedFile(chatId: String, messageId: String, index: Int) -> URL? {
        let folder = messageFolder(chatId: chatId, messageId: messageId).appendingPathComponent(String(index), isDirectory: true)
        guard let name = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.first(where: { !$0.hasPrefix(".") })
        else { return nil }
        return folder.appendingPathComponent(name)
    }

    func messageFolder(chatId: String, messageId: String) -> URL {
        let digest = SHA256.hash(data: Data("\(chatId)|\(messageId)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(hex.prefix(32)), isDirectory: true)
    }

    func removeCached(chatId: String, messageId: String) {
        try? FileManager.default.removeItem(at: messageFolder(chatId: chatId, messageId: messageId))
        thumbs.removeAll(prefix: "\(chatId)|\(messageId)|")
    }

    /// 로그아웃·세션 만료: 고객 사진이 기기에 남지 않게 전부 지운다
    func clearAll() {
        for task in inflight.values { task.cancel() }
        inflight = [:]
        counts = [:]
        failedDownloads = []
        thumbs = ImageLRU(limit: thumbs.limit)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 사진

    /// 말풍선 썸네일 (메모리 캐시만 보고 바로). 없으면 nil
    func cachedThumbnail(chatId: String, messageId: String, index: Int) -> UIImage? {
        thumbs.get("\(chatId)|\(messageId)|\(index)")
    }

    /// 말풍선 썸네일: 앞 4장과 전체 장수 (여러 장은 2×2 그리드 + "+N")
    func thumbnails(chatId: String, entry: Entry) async throws -> (images: [UIImage], total: Int) {
        let urls = try await files(chatId: chatId, entry: entry, limit: 4, auto: true)
        var images: [UIImage] = []
        for (index, url) in urls.enumerated() {
            let key = "\(chatId)|\(entry.id)|\(index)"
            if let hit = thumbs.get(key) { images.append(hit); continue }
            if let image = await Self.decode(url, maxPixel: Self.thumbnailPixel) {
                thumbs.set(key, image)
                images.append(image)
            }
        }
        return (images, max(urls.count, expectedCount(entry)))
    }

    /// 크게 보기용 사진
    func fullImage(_ url: URL) async -> UIImage? {
        await Self.decode(url, maxPixel: Self.fullPixel)
    }

    /// 파일 읽기·축소는 메인 스레드 밖에서
    nonisolated static func decode(_ url: URL, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    // MARK: 파일 이름

    /// Content-Disposition 의 filename*=UTF-8''… 를 쓰고, 없으면 대체 이름. 확장자가 없으면 바이트로 추정한다
    nonisolated static func fileName(disposition: String?, fallback: String, data: Data) -> String {
        var name = fallback
        if let disposition, let range = disposition.range(of: "filename*=UTF-8''", options: .caseInsensitive) {
            let raw = disposition[range.upperBound...].prefix { $0 != ";" }
            if let decoded = String(raw).removingPercentEncoding, !decoded.isEmpty { name = decoded }
        }
        name = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        if name.isEmpty || name.hasPrefix(".") { name = "attachment" + name }
        if URL(fileURLWithPath: name).pathExtension.isEmpty, let ext = sniffExtension(data) {
            name += "." + ext
        }
        return name
    }

    nonisolated static func sniffExtension(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if b.starts(with: [0x25, 0x50, 0x44, 0x46]) { return "pdf" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if b.count >= 12, b[4...7] == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(bytes: b[8...11], encoding: .ascii) ?? ""
            if brand.hasPrefix("hei") || brand.hasPrefix("mif") { return "heic" }
            if brand.hasPrefix("qt") { return "mov" }
            if brand.hasPrefix("M4A") { return "m4a" }
            return "mp4"
        }
        if b.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return "zip" }
        return nil
    }

    /// 디스크 캐시가 한도를 넘으면 오래 안 쓴 메시지 폴더부터 지운다
    nonisolated static func trim(root: URL, limit: Int) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var items: [(url: URL, date: Date, size: Int)] = []
        for folder in folders {
            var size = 0
            var newest = Date.distantPast
            if let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                for case let file as URL in walker {
                    let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    size += values?.fileSize ?? 0
                    if let d = values?.contentModificationDate, d > newest { newest = d }
                }
            }
            items.append((folder, newest, size))
        }
        var total = items.reduce(0) { $0 + $1.size }
        for item in items.sorted(by: { $0.date < $1.date }) where total > limit {
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }
}

/// 개수 제한 썸네일 캐시 (가장 오래 안 쓴 것부터 뺀다, 데스크 ImageLRU)
struct ImageLRU {
    let limit: Int
    private var items: [String: UIImage] = [:]
    private var order: [String] = []

    init(limit: Int) { self.limit = limit }

    var count: Int { items.count }

    mutating func get(_ key: String) -> UIImage? {
        guard let hit = items[key] else { return nil }
        touch(key)
        return hit
    }

    mutating func set(_ key: String, _ image: UIImage) {
        items[key] = image
        touch(key)
        while order.count > limit {
            items.removeValue(forKey: order.removeFirst())
        }
    }

    mutating func removeAll(prefix: String) {
        for key in order where key.hasPrefix(prefix) { items.removeValue(forKey: key) }
        order.removeAll { $0.hasPrefix(prefix) }
    }

    private mutating func touch(_ key: String) {
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
    }
}
