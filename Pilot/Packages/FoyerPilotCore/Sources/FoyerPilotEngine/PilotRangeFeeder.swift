import CPilotCore
import Darwin
import Foundation

/// Background byte feeder servicing C23 `PilotByteSource` demands on a dedicated OS thread
/// (never blocking Swift's cooperative thread pool).
///
/// Supports:
/// - Local files (`pread`) exercising the exact same custom AVIOContext + sliding window.
/// - HTTP/1.1 Range origins with strict `206 Partial Content`, `Content-Range`, and immutable `ETag`
///   validation, bounded chunked reads, and non-EOF retry recovery on `503 Retry-After` holes or
///   idle connection resets.
final class PilotByteFeeder: @unchecked Sendable {
    private let source: OpaquePointer
    private let mediaSource: PilotMediaSource
    private let queue = DispatchQueue(label: "foyer.pilot.feeder", qos: .userInitiated)
    private let stateLock = NSLock()

    private var session: URLSession?
    private var activeTask: URLSessionDataTask?
    private var activeWaitSem: DispatchSemaphore?
    private var stopped = false
    private var fileDescriptor: Int32 = -1
    private var fileSize: Int64 = -1

    // Verified byte map tracked via C23 bounds-safe interval table
    private var verifiedMap = PilotVerifiedMap()

    // Feeder metrics
    private var requestsIssued: UInt64 = 0
    private var http206Responses: UInt64 = 0
    private var http503HoleRetries: UInt64 = 0
    private var transportRetries: UInt64 = 0
    private var bytesFetched: UInt64 = 0
    private var observedETag: String?
    private var knownTotalSize: Int64 = -1

    init(byteSource: OpaquePointer, mediaSource: PilotMediaSource) throws {
        self.source = byteSource
        self.mediaSource = mediaSource
        pilot_verified_init(&self.verifiedMap, 0, false)

        switch mediaSource {
        case .localFile(let url):
            let fd = Darwin.open(url.path, O_RDONLY)
            guard fd >= 0 else {
                throw PilotPlaybackError.openFailed(code: errno)
            }
            var st = stat()
            guard fstat(fd, &st) == 0 else {
                Darwin.close(fd)
                throw PilotPlaybackError.openFailed(code: errno)
            }
            self.fileDescriptor = fd
            self.fileSize = Int64(st.st_size)
            self.knownTotalSize = self.fileSize
            pilot_verified_init(&self.verifiedMap, self.fileSize, true)
            pilot_byte_source_set_total_size(byteSource, self.fileSize)

        case .httpRange:
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 5
            cfg.timeoutIntervalForResource = 15
            cfg.httpMaximumConnectionsPerHost = 2
            self.session = URLSession(configuration: cfg)
        }
    }

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            self?.runLoop()
        }
    }

    func cancelActiveFetch() {
        stateLock.lock()
        let task = activeTask
        let sem = activeWaitSem
        stateLock.unlock()
        task?.cancel()
        sem?.signal()
    }

    func stop() {
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        let task = activeTask
        let sem = activeWaitSem
        let sess = session
        let fd = fileDescriptor
        activeTask = nil
        activeWaitSem = nil
        session = nil
        fileDescriptor = -1
        stateLock.unlock()

        task?.cancel()
        sem?.signal()
        sess?.invalidateAndCancel()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    func stopAndWait() {
        stop()
        // Wait for feeder loop on `queue` to drain so PilotByteSource is never freed while in use.
        queue.sync {}
    }

    func metrics() -> PilotFeederMetrics {
        stateLock.lock()
        defer { stateLock.unlock() }
        var mapCopy = verifiedMap
        let covered = pilot_verified_total_covered(&mapCopy)
        return PilotFeederMetrics(
            requestsIssued: requestsIssued,
            http206Responses: http206Responses,
            http503HoleRetries: http503HoleRetries,
            transportRetries: transportRetries,
            bytesFetched: bytesFetched,
            verifiedBytesCovered: covered,
            observedETag: observedETag
        )
    }

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private func runLoop() {
        while !isStopped() {
            let demand = pilot_byte_source_wait_demand(source, 40)
            if demand.closed || isStopped() {
                break
            }
            if !demand.has_demand {
                continue
            }

            switch mediaSource {
            case .localFile:
                fulfillLocalDemand(demand)
            case .httpRange(let url, let headers):
                fulfillHTTPDemand(demand, url: url, headers: headers)
            }
        }
    }

    private func fulfillLocalDemand(_ demand: PilotIODemand) {
        let fd = fileDescriptor
        guard fd >= 0 else { return }
        if demand.offset >= fileSize {
            pilot_byte_source_signal_eof(source, fileSize, demand.generation)
            return
        }

        let remaining = Int(min(Int64(demand.desired_bytes), fileSize - demand.offset))
        guard remaining > 0 else {
            pilot_byte_source_signal_eof(source, fileSize, demand.generation)
            return
        }

        var buf = [UInt8](repeating: 0, count: remaining)
        let nRead: Int = buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return pread(fd, base, remaining, off_t(demand.offset))
        }

        if nRead > 0 {
            stateLock.lock()
            requestsIssued += 1
            bytesFetched += UInt64(nRead)
            _ = pilot_verified_add(&verifiedMap, demand.offset, demand.offset + Int64(nRead))
            stateLock.unlock()

            _ = buf.prefix(nRead).withUnsafeBufferPointer { slice in
                pilot_byte_source_push(source, demand.offset, demand.generation, slice)
            }
        } else if nRead == 0 {
            pilot_byte_source_signal_eof(source, demand.offset, demand.generation)
        } else {
            pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
        }
    }

    private func fulfillHTTPDemand(_ demand: PilotIODemand, url: URL, headers: [String: String]) {
        guard let sess = session else { return }
        let chunkLen = max(65536, min(demand.desired_bytes, 524288))
        var retryAttempt = 0
        let maxRetries = 12

        while !isStopped() {
            // Check if demand was superseded by a newer seek/cancel before issuing HTTP request.
            let currentStats = pilot_byte_source_stats(source)
            if currentStats.total_size >= 0 && demand.offset >= currentStats.total_size {
                pilot_byte_source_signal_eof(source, currentStats.total_size, demand.generation)
                return
            }

            var endByte = demand.offset + Int64(chunkLen) - 1
            if knownTotalSize > 0 && endByte >= knownTotalSize {
                endByte = knownTotalSize - 1
            }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("bytes=\(demand.offset)-\(endByte)", forHTTPHeaderField: "Range")
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }

            stateLock.lock()
            requestsIssued += 1
            stateLock.unlock()

            let outcome = executeSyncRequest(session: sess, request: req)

            switch outcome {
            case .cancelled:
                return

            case .transportError:
                retryAttempt += 1
                stateLock.lock()
                transportRetries += 1
                stateLock.unlock()
                if retryAttempt > maxRetries {
                    pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                    return
                }
                pilot_byte_source_note_hole_wait(source)
                if !sleepInterruptible(ms: min(100 * retryAttempt, 500)) {
                    return
                }

            case .response(let http, let data):
                let status = http.statusCode

                if status == 503 || status == 429 {
                    // Temporary verified-range hole or throttled origin — NEVER treat as EOF!
                    retryAttempt += 1
                    stateLock.lock()
                    http503HoleRetries += 1
                    stateLock.unlock()
                    pilot_byte_source_note_hole_wait(source)
                    if retryAttempt > maxRetries {
                        pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                        return
                    }
                    let retryHeader = http.value(forHTTPHeaderField: "Retry-After")
                    let parsedSec = retryHeader.flatMap(Double.init) ?? 0.15
                    let waitMs = max(50, min(Int(parsedSec * 1000.0), 1500))
                    if !sleepInterruptible(ms: waitMs) {
                        return
                    }
                    continue
                }

                if status == 416 {
                    if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                       let total = Self.parseTotalFromUnsatisfiableRange(cr) {
                        knownTotalSize = total
                        pilot_byte_source_set_total_size(source, total)
                        pilot_byte_source_signal_eof(source, total, demand.generation)
                        return
                    }
                    pilot_byte_source_signal_eof(source, demand.offset, demand.generation)
                    return
                }

                if status == 206 {
                    // Validate ETag identity across continuations.
                    if let etag = http.value(forHTTPHeaderField: "ETag") {
                        stateLock.lock()
                        if let existing = observedETag, existing != etag {
                            stateLock.unlock()
                            pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                            return
                        }
                        if observedETag == nil {
                            observedETag = etag
                        }
                        stateLock.unlock()
                    }

                    guard let cr = http.value(forHTTPHeaderField: "Content-Range"),
                          let parsed = Self.parseContentRange(cr),
                          parsed.start == demand.offset else {
                        pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                        return
                    }

                    let expectedLen = Int(parsed.end - parsed.start + 1)
                    guard data.count >= expectedLen && expectedLen > 0 else {
                        // Truncated body (e.g. mid-stream server drop) — retry cleanly!
                        retryAttempt += 1
                        stateLock.lock()
                        transportRetries += 1
                        stateLock.unlock()
                        pilot_byte_source_note_hole_wait(source)
                        if retryAttempt > maxRetries {
                            pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                            return
                        }
                        if !sleepInterruptible(ms: 120) { return }
                        continue
                    }

                    if let total = parsed.total {
                        knownTotalSize = total
                        pilot_byte_source_set_total_size(source, total)
                    }

                    stateLock.lock()
                    http206Responses += 1
                    bytesFetched += UInt64(expectedLen)
                    if let total = parsed.total, !verifiedMap.total_known {
                        pilot_verified_init(&verifiedMap, total, true)
                    }
                    _ = pilot_verified_add(&verifiedMap, parsed.start, parsed.start + Int64(expectedLen))
                    stateLock.unlock()

                    _ = data.prefix(expectedLen).withUnsafeBytes { raw in
                        let typed = raw.bindMemory(to: UInt8.self)
                        return pilot_byte_source_push(source, parsed.start, demand.generation, typed)
                    }
                    return
                }

                if status == 200 && demand.offset == 0 {
                    let total = Int64(data.count)
                    knownTotalSize = total
                    pilot_byte_source_set_total_size(source, total)
                    stateLock.lock()
                    bytesFetched += UInt64(data.count)
                    pilot_verified_init(&verifiedMap, total, true)
                    _ = pilot_verified_add(&verifiedMap, 0, total)
                    stateLock.unlock()

                    _ = data.withUnsafeBytes { raw in
                        let typed = raw.bindMemory(to: UInt8.self)
                        return pilot_byte_source_push(source, 0, demand.generation, typed)
                    }
                    return
                }

                pilot_byte_source_signal_error(source, PILOT_IO_ERROR.rawValue, demand.generation)
                return
            }
        }
    }

    private enum FetchOutcome {
        case response(HTTPURLResponse, Data)
        case transportError(Error)
        case cancelled
    }

    private func executeSyncRequest(session: URLSession, request: URLRequest) -> FetchOutcome {
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var outcome: FetchOutcome = .cancelled
        }
        let box = Box()

        let task = session.dataTask(with: request) { data, response, error in
            if let nsErr = error as NSError?, nsErr.code == NSURLErrorCancelled {
                box.outcome = .cancelled
            } else if let error {
                box.outcome = .transportError(error)
            } else if let http = response as? HTTPURLResponse {
                box.outcome = .response(http, data ?? Data())
            } else {
                box.outcome = .transportError(PilotPlaybackError.unexpectedHTTPStatus(0))
            }
            sem.signal()
        }

        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return .cancelled
        }
        activeTask = task
        activeWaitSem = sem
        stateLock.unlock()

        task.resume()
        sem.wait()

        stateLock.lock()
        activeTask = nil
        activeWaitSem = nil
        stateLock.unlock()

        return box.outcome
    }

    private func sleepInterruptible(ms: Int) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return false
        }
        activeWaitSem = sem
        stateLock.unlock()

        let result = sem.wait(timeout: .now() + .milliseconds(ms))

        stateLock.lock()
        activeWaitSem = nil
        let stillRunning = !stopped
        stateLock.unlock()

        // If signaled early (cancelActiveFetch / seek), wake immediately and abort stale retry.
        return stillRunning && (result == .timedOut)
    }

    private struct ParsedRange {
        let start: Int64
        let end: Int64
        let total: Int64?
    }

    private static func parseContentRange(_ header: String) -> ParsedRange? {
        // Expected: "bytes <start>-<end>/<total|*>"
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = trimmed.dropFirst(6)
        let parts = rest.split(separator: "/")
        guard parts.count == 2 else { return nil }
        let bounds = parts[0].split(separator: "-")
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]),
              end >= start else { return nil }
        let total: Int64? = (parts[1] == "*") ? nil : Int64(parts[1])
        return ParsedRange(start: start, end: end, total: total)
    }

    private static func parseTotalFromUnsatisfiableRange(_ header: String) -> Int64? {
        // Expected: "bytes */<total>"
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes */") else { return nil }
        return Int64(trimmed.dropFirst(8))
    }
}
