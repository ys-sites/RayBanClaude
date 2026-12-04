import Foundation

/// Owns one capture continuation. A stale timeout cannot finish its successor.
@MainActor
final class PhotoRequest {
    private(set) var id: UUID?
    private var continuation: CheckedContinuation<Data?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func begin(_ continuation: CheckedContinuation<Data?, Never>, timeout: UInt64) -> UUID {
        cancel()
        let id = UUID()
        self.id = id
        self.continuation = continuation
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: timeout) } catch { return }
            self?.resolve(nil, id: id)
        }
        return id
    }

    func resolve(_ data: Data?, id: UUID) {
        guard self.id == id else { return }
        let pending = continuation
        continuation = nil
        self.id = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending?.resume(returning: data)
    }

    func cancel() {
        if let id { resolve(nil, id: id) }
    }
}
