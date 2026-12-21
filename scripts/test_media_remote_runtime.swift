import Foundation

private enum RuntimeHarnessFailure: Error, CustomStringConvertible {
  case unavailable(attempt: Int)
  case helperRelaunched(launches: Int)
  case helperOutlivedMonitoring

  var description: String {
    switch self {
    case .unavailable(let attempt):
      return "MediaRemote runtime lookup was unavailable on attempt \(attempt)"
    case .helperRelaunched(let launches):
      return "Expected one osascript helper while monitoring, observed \(launches)"
    case .helperOutlivedMonitoring:
      return "The osascript helper kept running after monitoring stopped"
    }
  }
}

@main
private enum MediaRemoteRuntimeHarness {
  static func main() throws {
    guard #available(macOS 15.4, *) else {
      print("MediaRemote runtime behavior skipped before macOS 15.4")
      return
    }

    let provider = JXAMediaInfoProvider(
      pollInterval: 1,
      requestTimeout: 5,
      preferredApplicationIdentifiers: []
    )

    for attempt in 1 ... 2 {
      switch provider.fetchMediaInfo(timeout: 5) {
      case .unavailable:
        throw RuntimeHarnessFailure.unavailable(attempt: attempt)
      case .resolved:
        continue
      }
    }

    try verifyMonitoringReusesOneHelper(provider)

    print("MediaRemote runtime behavior passed")
  }

  private static func verifyMonitoringReusesOneHelper(
    _ provider: JXAMediaInfoProvider
  ) throws {
    provider.startMonitoring { _ in }
    var observed = Set<Int32>()
    let deadline = Date.now.addingTimeInterval(5)
    while Date.now < deadline {
      observed.formUnion(helperProcessIdentifiers())
      usleep(10_000)
    }
    provider.stopMonitoring()

    guard observed.count == 1 else {
      throw RuntimeHarnessFailure.helperRelaunched(launches: observed.count)
    }
    usleep(500_000)
    guard helperProcessIdentifiers().isEmpty else {
      throw RuntimeHarnessFailure.helperOutlivedMonitoring
    }
  }

  private static func helperProcessIdentifiers() -> [Int32] {
    var children = [Int32](repeating: 0, count: 256)
    let count = proc_listchildpids(
      getpid(),
      &children,
      Int32(children.count * MemoryLayout<Int32>.size)
    )
    return children.prefix(max(0, Int(count))).filter { pid in
      var path = [CChar](repeating: 0, count: 4_096)
      guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
      return String(cString: path).hasSuffix("/osascript")
    }
  }
}
