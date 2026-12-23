import CryptoKit
import Foundation

/// Завантажує мовні пакети TinyASR із Hugging Face. Єдине місце в Holos, яке звертається до мережі,
/// і лише після натискання «Завантажити» чи під час першого встановлення (build.sh). Кожен файл перевіряється за SHA-256.
@MainActor
final class TinyASRDownloader: ObservableObject {
    static let shared = TinyASRDownloader()

    /// Пакет, який зараз завантажується; одночасно — лише один
    @Published private(set) var active: TinyASRPack?
    /// 0…1
    @Published private(set) var progress = 0.0
    @Published private(set) var failure: String?
    private var task: Task<Void, Never>?

    enum Failure: LocalizedError {
        case http(Int)
        case checksum(String)
        case archive(String)

        var errorDescription: String? {
            switch self {
            case .http(let code): return "Сервер відповів кодом \(code)"
            case .checksum(let name): return "Контрольна сума \(name) не збігається — файл відкинуто"
            case .archive(let name): return "Не вдалося розпакувати \(name)"
            }
        }
    }

    /// Завантажує пакет; `completion` — лише після успіху
    func start(_ pack: TinyASRPack, completion: @escaping @MainActor () -> Void) {
        guard active == nil else { return }
        active = pack
        progress = 0
        failure = nil
        task = Task {
            do {
                try await Self.install(pack, in: TinyASRPack.directory) { value in
                    Task { @MainActor in self.progress = max(self.progress, value) }
                }
                try Task.checkCancellation()
                Log.app.notice("Пакет TinyASR \(pack.id, privacy: .public) завантажено")
                active = nil
                completion()
            } catch {
                active = nil
                // Скасував сам користувач — це не помилка
                guard !Task.isCancelled else { return }
                failure = "Не вдалося завантажити пакет: \(error.localizedDescription)"
                Log.app.error("Пакет TinyASR \(pack.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Детектор мовлення (якщо його ще немає) і сам пакет → `directory`
    nonisolated static func install(_ pack: TinyASRPack, in directory: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let vad = directory.appendingPathComponent(TinyASRPack.vadFileName)
        let needsVAD = !FileManager.default.fileExists(atPath: vad.path)
        let vadBytes = needsVAD ? Double(TinyASRPack.vadBytes) : 0
        let total = vadBytes + Double(pack.bytes)
        if needsVAD {
            try await fetch(TinyASRPack.vadFileName, sha256: TinyASRPack.vadSHA256, to: vad) { onProgress($0 * vadBytes / total) }
        }
        try await fetch(pack.fileName, sha256: pack.sha256, to: directory.appendingPathComponent(pack.fileName)) {
            onProgress((vadBytes + $0 * Double(pack.bytes)) / total)
        }
    }

    /// `name`.gz із репозиторію → перевірка → розпакований файл. На місці з'являється лише готовий файл.
    private nonisolated static func fetch(_ name: String, sha256: String, to target: URL,
                                          onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let archive = try await download(TinyASRPack.url(name + ".gz"), onProgress: onProgress)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw Failure.checksum(name) }
        guard let content = gunzip(archive) else { throw Failure.archive(name) }
        try Task.checkCancellation()
        try content.write(to: target, options: .atomic)
    }

    private nonisolated static func download(_ url: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        // Без кешу й cookie на диску
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: url) { file, response, error in
                    box.observation = nil
                    if let error { return continuation.resume(throwing: error) }
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard let file, code == 200 else { return continuation.resume(throwing: Failure.http(code)) }
                    // Тимчасовий файл живе лише до кінця цього блоку
                    continuation.resume(with: Result { try Data(contentsOf: file) })
                }
                box.observation = task.progress.observe(\.fractionCompleted) { progress, _ in onProgress(progress.fractionCompleted) }
                box.start(task)
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Скасування може прийти і до створення завдання, і з іншого потоку
    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false
        var observation: NSKeyValueObservation?

        func start(_ task: URLSessionDownloadTask) {
            lock.lock(); defer { lock.unlock() }
            self.task = task
            task.resume()
            if cancelled { task.cancel() }
        }

        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            task?.cancel()
        }
    }

    /// Foundation вміє лише «голий» deflate, тож заголовок і хвіст gzip (RFC 1952) знімаємо самі
    nonisolated static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }  // додаткові поля
        for flag: UInt8 in [8, 16] where flags & flag != 0 {  // ім'я файлу, коментар
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        let end = bytes.count - 8
        guard start < end else { return nil }
        let size = bytes[(end + 4)...].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard let result = try? (Data(bytes[start..<end]) as NSData).decompressed(using: .zlib) as Data,
              result.count == size else { return nil }
        return result
    }
}
