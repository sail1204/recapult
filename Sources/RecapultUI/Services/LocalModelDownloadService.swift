import Foundation
import Observation

// MARK: - LocalModelDownloadService

@Observable
@MainActor
public final class LocalModelDownloadService {
    public enum State: Equatable {
        case idle, fetching, downloading, complete, error(String)
    }

    public private(set) var state: State = .idle
    public private(set) var progress: Double = 0
    public private(set) var statusMessage: String = ""

    private let repoID: String
    private let destination: URL

    public init(repoID: String, destination: URL) {
        self.repoID = repoID
        self.destination = destination
    }

    public func start() async {
        guard state == .idle else { return }

        // Already fully downloaded? (.safetensors present = weights landed)
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: destination.path),
           contents.contains(where: { $0.hasSuffix(".safetensors") }) {
            state = .complete
            progress = 1.0
            return
        }

        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            state = .error("Cannot create directory: \(error.localizedDescription)")
            return
        }

        // 1. Fetch file list
        state = .fetching
        statusMessage = "Fetching file list…"

        let files: [HFFile]
        do {
            files = try await Self.fetchFileList(repoID: repoID)
        } catch {
            state = .error("Failed to get file list: \(error.localizedDescription)")
            return
        }

        let downloadable = files.filter { $0.type == "file" }
        let totalBytes = downloadable.reduce(Int64(0)) { $0 + $1.effectiveSize }

        // 2. Download each file sequentially
        state = .downloading
        var completedBytes: Int64 = 0

        for (index, file) in downloadable.enumerated() {
            let lastName = file.path.split(separator: "/").last.map(String.init) ?? file.path
            statusMessage = "\(lastName) (\(index + 1) / \(downloadable.count))"

            let fileURL = destination.appendingPathComponent(file.path)
            let downloadURL = URL(string: "https://huggingface.co/\(repoID)/resolve/main/\(file.path)")!
            let fileSize = file.effectiveSize
            let baseBytes = completedBytes

            do {
                try await Self.downloadFile(
                    from: downloadURL,
                    to: fileURL,
                    onProgress: { @MainActor [weak self] fileProg in
                        guard let self else { return }
                        if totalBytes > 0 {
                            let done = baseBytes + Int64(Double(fileSize) * fileProg)
                            self.progress = Double(done) / Double(totalBytes)
                        } else {
                            self.progress = fileProg
                        }
                    }
                )
            } catch {
                state = .error("Download failed: \(error.localizedDescription)")
                return
            }

            completedBytes += fileSize
            if totalBytes > 0 {
                progress = Double(completedBytes) / Double(totalBytes)
            }
        }

        state = .complete
        progress = 1.0
        statusMessage = "Download complete"
    }

    // MARK: - Static helpers (nonisolated so URLSession runs off main actor)

    nonisolated private static func fetchFileList(repoID: String) async throws -> [HFFile] {
        guard let url = URL(string: "https://huggingface.co/api/models/\(repoID)/tree/main?recursive=true") else {
            throw URLError(.badURL)
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([HFFile].self, from: data)
    }

    nonisolated private static func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @MainActor @Sendable @escaping (Double) -> Void
    ) async throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let delegate = FileDownloadDelegate(destination: destination, onProgress: { p in
            Task { await onProgress(p) }
        })
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: OperationQueue())
        defer { session.invalidateAndCancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }
}

// MARK: - URLSessionDownloadDelegate bridge

private final class FileDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let onProgress: (Double) -> Void
    var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()

    init(destination: URL, onProgress: @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock {
                continuation?.resume()
                continuation = nil
            }
        } catch {
            lock.withLock {
                continuation?.resume(throwing: error)
                continuation = nil
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.withLock {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

// MARK: - HuggingFace API types

struct HFFile: Decodable, Sendable {
    let type: String
    let path: String
    let size: Int64?
    let lfs: LFS?

    var effectiveSize: Int64 { lfs?.size ?? size ?? 0 }

    struct LFS: Decodable, Sendable {
        let size: Int64
        enum CodingKeys: String, CodingKey { case size }
    }
}
