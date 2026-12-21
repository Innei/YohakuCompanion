import Darwin
import Foundation

private struct HarnessFailure: Error, CustomStringConvertible {
  let description: String
}

@main
private enum PersistentScriptProcessHarness {
  static func main() throws {
    try reusesOneChildUntilTheResponseLimit()
    try discardsALateResponseAfterTimeout()
    try survivesAChildThatExitsBetweenRequests()
    try stopInterruptsAPendingRequest()
    try readsAResponseLargerThanThePipeBuffer()
    try reportsALaunchFailure()
    print("Persistent script process behavior passed")
  }

  private static func reusesOneChildUntilTheResponseLimit() throws {
    let process = shell("while read -r _; do echo $$; done", maximumResponses: 2)
    let first = try text(process.request(timeout: 5))
    let second = try text(process.request(timeout: 5))
    let third = try text(process.request(timeout: 5))
    try expect(first == second, "consecutive requests must share one child")
    try expect(first != third, "the child must be replaced at the response limit")
    try expectExit(of: first, "a replaced child must not keep running")
    process.stop()
    try expectExit(of: third, "stop must end the child")
  }

  private static func discardsALateResponseAfterTimeout() throws {
    let marker = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: marker) }
    let process = shell(
      "while read -r _; do if [ -e '\(marker)' ]; then echo fresh; "
        + "else touch '\(marker)'; sleep 1; echo stale; fi; done"
    )
    defer { process.stop() }
    try expect(process.request(timeout: 0.5) == .timedOut, "a slow child must time out")
    usleep(1_000_000)
    try expect(
      try text(process.request(timeout: 5)) == "fresh",
      "a late response must not answer the next request"
    )
  }

  private static func survivesAChildThatExitsBetweenRequests() throws {
    let process = shell("read -r _; echo once")
    defer { process.stop() }
    try expect(try text(process.request(timeout: 5)) == "once", "first request must succeed")
    _ = process.request(timeout: 5)
    usleep(300_000)
    try expect(
      try text(process.request(timeout: 5)) == "once",
      "a dead child must be replaced"
    )
  }

  private static func stopInterruptsAPendingRequest() throws {
    let process = shell("read -r _; exec sleep 10")
    let startedAt = Date.now
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { process.stop() }
    try expect(
      process.request(timeout: 8) == .terminated,
      "stop must end a pending request"
    )
    try expect(Date.now.timeIntervalSince(startedAt) < 4, "stop must not wait for the timeout")
  }

  private static func readsAResponseLargerThanThePipeBuffer() throws {
    let process = shell("while read -r _; do head -c 1000000 /dev/zero | tr '\\0' x; echo; done")
    defer { process.stop() }
    for _ in 1 ... 2 {
      try expect(
        try text(process.request(timeout: 5)).utf8.count == 1_000_000,
        "a large response must arrive complete"
      )
    }
  }

  private static func reportsALaunchFailure() throws {
    let process = PersistentScriptProcess(
      executableURL: URL(fileURLWithPath: "/nonexistent/helper"),
      arguments: [],
      maximumResponses: 1
    )
    try expect(process.request(timeout: 1) == .launchFailed, "a missing executable must be reported")
  }

  private static func shell(
    _ script: String,
    maximumResponses: Int = 100
  ) -> PersistentScriptProcess {
    PersistentScriptProcess(
      executableURL: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", script],
      maximumResponses: maximumResponses
    )
  }

  private static func text(_ result: PersistentScriptResult) throws -> String {
    guard case .completed(let data) = result else {
      throw HarnessFailure(description: "expected a response, got \(result)")
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func expectExit(of identifier: String, _ message: String) throws {
    guard let pid = pid_t(identifier) else {
      throw HarnessFailure(description: "invalid process identifier: \(identifier)")
    }
    for _ in 1 ... 50 {
      if Darwin.kill(pid, 0) != 0 { return }
      usleep(20_000)
    }
    throw HarnessFailure(description: message)
  }

  private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw HarnessFailure(description: message) }
  }
}
