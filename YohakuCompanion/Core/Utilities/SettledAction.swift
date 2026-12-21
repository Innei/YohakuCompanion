import Foundation

// A source that never goes quiet for `delay` never fires. Callers must have
// another path, such as a periodic refresh, that picks up its latest state.
@MainActor
final class SettledAction {
  private let delay: Duration
  private var task: Task<Void, Never>?

  init(delay: Duration) {
    self.delay = delay
  }

  func schedule(_ action: @escaping @MainActor () -> Void) {
    task?.cancel()
    task = Task { [delay] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      action()
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
  }
}
