import Foundation

private struct HarnessFailure: Error, CustomStringConvertible {
  let description: String
}

@main
@MainActor
private enum SettledActionHarness {
  static func main() async throws {
    var fired: [Int] = []
    let action = SettledAction(delay: .milliseconds(300))

    for value in 1 ... 10 {
      action.schedule { fired.append(value) }
      try await Task.sleep(for: .milliseconds(30))
    }
    try expect(fired.isEmpty, "a changing source must not fire")
    try await Task.sleep(for: .milliseconds(600))
    try expect(fired == [10], "only the last change must fire once, got \(fired)")

    action.schedule { fired.append(11) }
    action.cancel()
    try await Task.sleep(for: .milliseconds(600))
    try expect(fired == [10], "a cancelled change must not fire")

    action.schedule { fired.append(12) }
    try await Task.sleep(for: .milliseconds(600))
    try expect(fired == [10, 12], "a change after cancellation must still fire")
    print("Settled action behavior passed")
  }

  private static func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw HarnessFailure(description: message) }
  }
}
