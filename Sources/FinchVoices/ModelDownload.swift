import Foundation
import Synchronization

/// No credentials, persistent HTTP cache, account, or framework download fallback.
final class ModelDownload: NSObject, URLSessionDownloadDelegate {
    private let progress: @Sendable (Int64) -> Void
    private let completion: CheckedContinuation<URL, Error>
    private let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let moveFailure = Mutex<Error?>(nil)

    private init(progress: @escaping @Sendable (Int64) -> Void, completion: CheckedContinuation<URL, Error>) {
        self.progress = progress
        self.completion = completion
    }

    // The async URLSession download overload bypasses byte callbacks on macOS.
    // Use one task and its serial delegate queue, resolving only in didCompleteWithError.
    static func fetch(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let active = Mutex<URLSessionTask?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let config = URLSessionConfiguration.ephemeral
                config.urlCredentialStorage = nil
                config.httpCookieStorage = nil
                config.urlCache = nil
                let handler = ModelDownload(progress: progress, completion: continuation)
                let session = URLSession(configuration: config, delegate: handler, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                active.withLock { $0 = task }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            active.withLock { $0?.cancel() }
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        let step: Int64 = 512 * 1024
        if totalBytesWritten / step > (totalBytesWritten - bytesWritten) / step {
            progress(totalBytesWritten)
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveFailure.withLock { $0 = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        if let failure = error ?? moveFailure.withLock({ $0 }) {
            try? FileManager.default.removeItem(at: destination)
            if (failure as? URLError)?.code == .cancelled {
                completion.resume(throwing: CancellationError())
            } else {
                completion.resume(throwing: failure)
            }
        } else if status != 200 {
            try? FileManager.default.removeItem(at: destination)
            completion.resume(throwing: VoiceError.download(status))
        } else {
            completion.resume(returning: destination)
        }
    }
}
