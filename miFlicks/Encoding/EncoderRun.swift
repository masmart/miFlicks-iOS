import FFmpeg
import Foundation

/// Runs the built-in FFmpeg once. It works on its own threads, so the main actor and
/// Swift's cooperative executor never wait for it.
final class EncoderRun: @unchecked Sendable {
    /// FFmpeg keeps its state in globals, so a second run waits for the first.
    private static let turn = NSLock()

    private let lock = NSLock()
    private var cancelled = false
    private var log = ""
    private var last = 0.0
    private var duration = 0.0
    private var progress: (@Sendable (Double) -> Void)?

    /// Returns the log text of a successful run.
    @discardableResult
    func run(_ arguments: [String], durationMS: Int? = nil,
             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        duration = Double(durationMS ?? 0) * 1000
        self.progress = progress
        let status = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
                let thread = Thread { [self] in continuation.resume(returning: execute(arguments)) }
                // The size of a program's main thread. Other threads get only 512 KB.
                thread.stackSize = 8 << 20
                thread.qualityOfService = .userInitiated
                thread.start()
            }
        } onCancel: {
            self.lock.withLock { self.cancelled = true }
        }
        try Task.checkCancellation()
        let text = lock.withLock { log }
        guard status == 0 else {
            let detail = String(text.prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExportFailure(detail.nonempty ?? "The encoder stopped before it finished. Check the source and available storage.")
        }
        return text
    }

    private func execute(_ arguments: [String]) -> Int32 {
        Self.turn.withLock {
            guard !lock.withLock({ cancelled }) else { return 255 }
            var values: [UnsafeMutablePointer<CChar>?] = (["ffmpeg"] + arguments).map { strdup($0) } + [nil]
            defer { for value in values { free(value) } }
            let context = Unmanaged.passUnretained(self).toOpaque()
            return ffmpeg_embed_run(Int32(arguments.count + 1), &values, context, { context, text in
                guard let context, let text else { return }
                Unmanaged<EncoderRun>.fromOpaque(context).takeUnretainedValue().append(String(cString: text))
            }, { context, time in
                guard let context else { return 0 }
                return Unmanaged<EncoderRun>.fromOpaque(context).takeUnretainedValue().report(time) ? 1 : 0
            })
        }
    }

    private func append(_ text: String) {
        lock.withLock { if log.utf8.count < 1_000_000 { log += text } }
    }

    /// Returns true to stop the encoder.
    private func report(_ time: Int64) -> Bool {
        lock.lock()
        let stop = cancelled
        let fraction = duration > 0 && time > 0 ? min(0.99, Double(time) / duration) : 0
        let advanced = !stop && fraction > last
        if advanced { last = fraction }
        lock.unlock()
        if advanced { progress?(fraction) }
        return stop
    }
}
