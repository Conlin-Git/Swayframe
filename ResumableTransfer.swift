import Foundation

/// The body stays on the destination volume and survives a lost connection or app restart.
struct DownloadCheckpoint {
    let body: URL
    private let metadata: URL
    struct Record: Codable {
        let source: URL
        let resource: URL
        let validator: String?
        let total: Int64
        var complete: Bool
    }

    init(_ destination: URL) {
        let folder = destination.deletingLastPathComponent()
        body = folder.appendingPathComponent("." + destination.lastPathComponent + ".partial")
        metadata = body.appendingPathExtension("json")
    }

    var record: Record? {
        guard let data = try? Data(contentsOf: metadata) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    var size: Int64 {
        (try? FileManager.default.attributesOfItem(atPath: body.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    func save(_ record: Record) throws {
        try JSONEncoder().encode(record).write(to: metadata, options: .atomic)
    }

    func discard() {
        try? FileManager.default.removeItem(at: metadata)
        try? FileManager.default.removeItem(at: body)
    }
}

private enum TransferError: LocalizedError {
    case invalidRange, http(Int), unsafeResponse
    var errorDescription: String? {
        switch self {
        case .invalidRange: "下载失败"
        case .http(let status): "素材服务器返回 HTTP \(status)。"
        case .unsafeResponse: "素材服务器返回了不受支持的下载地址。"
        }
    }
}

struct ResumableTransfer {
    fileprivate static let chunkSize: Int64 = 128 * 1024

    let checkpoint: DownloadCheckpoint
    let acceptedHost: String?
    let report: @Sendable (TransferProgress) -> Void

    func download(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> URL {
        guard let source = request.url, source.scheme == "https" else { throw TransferError.unsafeResponse }
        try FileManager.default.createDirectory(at: checkpoint.body.deletingLastPathComponent(), withIntermediateDirectories: true)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var useParallelRanges = source.host == "livewallpapers4free.com" && source.path.hasPrefix("/download/")
        var retries = 0
        var restarted = false
        defer {
            // A partial file without a representation validator cannot be resumed safely.
            if let saved = checkpoint.record, !saved.complete, saved.validator == nil { checkpoint.discard() }
        }
        while true {
            try Task.checkCancellation()
            let record = checkpoint.record
            let count = checkpoint.size
            if let record, record.source == source, record.complete, count > 0, record.total == count {
                return checkpoint.body
            }
            var next = request
            next.cachePolicy = .reloadIgnoringLocalCacheData
            next.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let resume = record.flatMap { record in
                record.source == source && record.validator != nil && count > 0 ? record : nil
            }
            if count > 0, resume == nil {
                checkpoint.discard()
                guard !restarted else { throw TransferError.invalidRange }
                restarted = true
                continue
            }
            if useParallelRanges, let resume, resume.total - count >= Self.chunkSize {
                do {
                    try await downloadRanges(next, record: resume, from: count, configuration: configuration)
                    return checkpoint.body
                } catch {
                    try Task.checkCancellation()
                    // A changed representation or a server ignoring ranges needs the ordinary If-Range path.
                    useParallelRanges = false
                    continue
                }
            }
            if let resume {
                next.setValue("bytes=\(count)-", forHTTPHeaderField: "Range")
                next.setValue(resume.validator, forHTTPHeaderField: "If-Range")
            }
            let attempt = TransferAttempt(transfer: self, source: source, prior: resume,
                                          offset: resume == nil ? 0 : count, allowFullFallback: !restarted,
                                          canSplit: useParallelRanges && resume == nil)
            do {
                let complete = try await attempt.run(next, session: session)
                if complete { return checkpoint.body }
                retries = 0
            } catch TransferError.invalidRange {
                checkpoint.discard()
                guard !restarted else { throw TransferError.invalidRange }
                restarted = true
            } catch let error as URLError where retries < 2 && [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
                if attempt.replacedPartial { restarted = true }
                retries += 1
                try await Task.sleep(for: .seconds(retries))
            }
        }
    }

    private func downloadRanges(_ request: URLRequest, record: DownloadCheckpoint.Record, from start: Int64,
                                configuration: URLSessionConfiguration) async throws {
        let file = try FileHandle(forWritingTo: checkpoint.body)
        defer { try? file.close() }
        guard try file.seekToEnd() == UInt64(start) else { throw TransferError.invalidRange }
        let connections = (0..<4).map { _ in URLSession(configuration: configuration) }
        defer { connections.forEach { $0.invalidateAndCancel() } }
        var committed = start
        let progress = RangeProgress(received: start, total: record.total, report: report)
        // Commit only consecutive, validated chunks. An interrupted run leaves an ordinary resumable prefix.
        while committed < record.total {
            try Task.checkCancellation()
            var lower = committed
            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                for connection in connections where lower < record.total {
                    let count = min(Self.chunkSize, record.total - lower)
                    let range = lower..<(lower + count)
                    lower = range.upperBound
                    group.addTask {
                        var part = request
                        part.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                        part.setValue(record.validator, forHTTPHeaderField: "If-Range")
                        let attempt = TransferAttempt(transfer: self, source: record.source, prior: record,
                                                      offset: range.lowerBound, allowFullFallback: false,
                                                      requestedEnd: range.upperBound, progress: progress)
                        _ = try await attempt.run(part, session: connection)
                        return (range.lowerBound, attempt.chunk)
                    }
                }
                var ready: [Int64: Data] = [:]
                for try await (lower, data) in group {
                    ready[lower] = data
                    while let next = ready.removeValue(forKey: committed) {
                        try file.write(contentsOf: next)
                        committed += Int64(next.count)
                    }
                }
            }
        }
        var finished = record
        finished.complete = true
        try checkpoint.save(finished)
        report(.init(received: committed, expected: record.total))
    }
}

private final class RangeProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var received: Int64
    private var lastReport = ContinuousClock.now
    let total: Int64
    let report: @Sendable (TransferProgress) -> Void

    init(received: Int64, total: Int64, report: @escaping @Sendable (TransferProgress) -> Void) {
        self.received = received
        self.total = total
        self.report = report
    }

    func add(_ count: Int) {
        lock.withLock {
            received += Int64(count)
            let now = ContinuousClock.now
            if now - lastReport >= .milliseconds(150) {
                report(.init(received: received, expected: total))
                lastReport = now
            }
        }
    }
}

/// Response, data and completion callbacks run on the session's serial delegate queue.
private final class TransferAttempt: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let transfer: ResumableTransfer
    let source: URL
    let prior: DownloadCheckpoint.Record?
    let offset: Int64
    let allowFullFallback: Bool
    let canSplit: Bool
    let requestedEnd: Int64?
    let progress: RangeProgress?
    private(set) var chunk = Data()
    private var splitAfterPrefix = false
    private var handedOff = false
    private(set) var replacedPartial = false
    private var handle: FileHandle?
    private var record: DownloadCheckpoint.Record?
    private var written: Int64 = 0
    private var responseEnd: Int64?
    private var lastReport = ContinuousClock.now
    private var failure: Error?
    private var completion: CheckedContinuation<Bool, Error>?
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var canceled = false

    init(transfer: ResumableTransfer, source: URL, prior: DownloadCheckpoint.Record?, offset: Int64, allowFullFallback: Bool,
         canSplit: Bool = false, requestedEnd: Int64? = nil, progress: RangeProgress? = nil) {
        self.canSplit = canSplit
        self.requestedEnd = requestedEnd
        self.progress = progress
        self.transfer = transfer
        self.source = source
        self.prior = prior
        self.offset = offset
        self.allowFullFallback = allowFullFallback
    }

    func run(_ request: URLRequest, session: URLSession) async throws -> Bool {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                let next = session.dataTask(with: request)
                next.delegate = self
                lock.withLock {
                    task = next
                    next.resume()
                    if canceled { next.cancel() }
                }
            }
        } onCancel: {
            self.lock.withLock {
                self.canceled = true
                self.task?.cancel()
            }
        }
    }

    private func validator(_ response: HTTPURLResponse) -> String? {
        if let tag = response.value(forHTTPHeaderField: "ETag") {
            return tag.hasPrefix("\"") && tag.hasSuffix("\"") ? tag : nil
        }
        guard let modified = response.value(forHTTPHeaderField: "Last-Modified"),
              let date = response.value(forHTTPHeaderField: "Date") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let m = formatter.date(from: modified), let d = formatter.date(from: date),
              d.timeIntervalSince(m) >= 60 else { return nil }
        return modified
    }

    private func prepare(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, let resource = http.url,
              resource.scheme == "https", let host = resource.host,
              host == source.host || transfer.acceptedHost.map({ host == $0 || host.hasSuffix("." + $0) }) == true
        else { throw TransferError.unsafeResponse }

        let total: Int64
        let tag = validator(http)
        let identity = (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        switch http.statusCode {
        case 206:
            guard let prior, prior.resource == resource, identity,
                  let range = http.value(forHTTPHeaderField: "Content-Range"),
                  let match = range.wholeMatch(of: #/bytes (\d+)-(\d+)/(\d+)/#),
                  Int64(match.1) == offset, let end = Int64(match.2), let length = Int64(match.3),
                  end >= offset, length > 0, end < length, prior.total < 0 || prior.total == length,
                  http.expectedContentLength < 0 || http.expectedContentLength == end - offset + 1,
                  http.value(forHTTPHeaderField: "ETag") == nil || tag == prior.validator,
                  tag == nil || tag == prior.validator else { throw TransferError.invalidRange }
            total = length
            responseEnd = end + 1
            written = offset
        case 200:
            if prior != nil {
                // This response supersedes the partial file. Reuse its body without another request.
                guard allowFullFallback else { throw TransferError.invalidRange }
                replacedPartial = true
            }
            total = identity ? http.expectedContentLength : -1
        case 416 where prior != nil: throw TransferError.invalidRange
        default: throw TransferError.http(http.statusCode)
        }

        if let requestedEnd {
            guard responseEnd == requestedEnd, let prior else { throw TransferError.invalidRange }
            record = prior
            return
        }
        let checkpoint = transfer.checkpoint
        if written == 0 {
            // Replace the body before changing its validator so a crash cannot label old bytes as new.
            try Data().write(to: checkpoint.body, options: .atomic)
        }
        let output = try FileHandle(forWritingTo: checkpoint.body)
        handle = output
        guard try output.seekToEnd() == UInt64(written) else { throw TransferError.invalidRange }
        let rangeIgnored = replacedPartial && tag == prior?.validator
        let supportsRange = identity && !rangeIgnored && http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() != "none"
        let next = DownloadCheckpoint.Record(source: source, resource: resource,
            validator: supportsRange ? (http.statusCode == 206 ? prior?.validator : tag) : nil, total: total, complete: false)
        try checkpoint.save(next)
        record = next
        splitAfterPrefix = canSplit && next.validator != nil && total >= 2 * 1024 * 1024
            && http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
        transfer.report(.init(received: written, expected: total))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            try prepare(response)
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, !handedOff, let record else { return }
        do {
            if let responseEnd, Int64(data.count) > responseEnd - written { throw TransferError.invalidRange }
            if requestedEnd != nil {
                chunk.append(data)
                written += Int64(data.count)
                progress?.add(data.count)
                return
            }
            guard let handle else { throw TransferError.invalidRange }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            if splitAfterPrefix && written >= 64 * 1024 && record.total - written >= ResumableTransfer.chunkSize {
                handedOff = true
                dataTask.cancel()
            }
            let now = ContinuousClock.now
            if now - lastReport >= .milliseconds(150) || written == record.total {
                transfer.report(.init(received: written, expected: record.total))
                lastReport = now
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            handle = nil
            completion = nil
            lock.withLock { self.task = nil }
        }
        do {
            try handle?.close()
            if handedOff && failure == nil {
                completion?.resume(returning: false)
                return
            }
            if let error = failure ?? error { throw error }
            guard let record, written > 0 else { throw URLError(.networkConnectionLost) }
            if let expected = responseEnd ?? (record.total >= 0 ? record.total : nil), written != expected {
                throw URLError(.networkConnectionLost)
            }
            let complete = record.total < 0 || record.total == written
            if complete && requestedEnd == nil {
                try transfer.checkpoint.save(.init(source: source, resource: record.resource, validator: record.validator, total: written, complete: true))
            }
            completion?.resume(returning: complete)
        } catch {
            completion?.resume(throwing: error)
        }
    }
}
