import Foundation
import SwiftData

private struct HarnessFailure: Error, CustomStringConvertible {
  let description: String
}

@main
private enum ReportHistoryStorageHarness {
  static func main() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("report-history-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }

    try await boundsPersistentHistoryWithoutLosingReports(in: directory)
    try keepsSuppressedReportsAcrossRestart(in: directory)
    try migratesSuppressedReportsOutOfDefaults(in: directory)
    try fallsBackToDefaultsWhenTheFileCannotBeWritten(in: directory)
    print("Report history storage behavior passed")
  }

  private static func boundsPersistentHistoryWithoutLosingReports(in directory: URL) async throws {
    try await Database.shared.open(in: directory)
    var identifiers: Set<UUID> = []
    for index in 0 ..< 501 {
      let report = makeReport(at: Date(timeIntervalSince1970: Double(index)))
      identifiers.insert(report.id)
      try await DataStore.shared.saveStagedReport(report)
      DataStore.shared.publishStagedReport(id: report.id)
    }

    let transactions = try await Database.shared.performBackgroundTask { context in
      try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count
    }
    try expect(transactions < 100, "persistent history kept \(transactions) transactions")
    let stored = await DataStore.shared.fetchReports(offset: 0, limit: 1_000, ascending: true)
    try expect(Set(stored.map(\.id)) == identifiers, "purging history must keep every report")
  }

  private static func keepsSuppressedReportsAcrossRestart(in directory: URL) throws {
    try withDefaults { defaults in
      let file = directory.appendingPathComponent("restart.json")
      let kept = UUID()
      let published = UUID()
      let registry = makeRegistry(file, defaults)
      registry.insert(kept)
      registry.insert(published)
      registry.remove(published)
      try expect(
        makeRegistry(file, defaults).snapshot() == [kept],
        "a restart must hide exactly the unpublished reports"
      )
      try expect(
        defaults.object(forKey: "suppressed") == nil,
        "a successful file write must not touch UserDefaults"
      )
    }
  }

  private static func migratesSuppressedReportsOutOfDefaults(in directory: URL) throws {
    try withDefaults { defaults in
      let file = directory.appendingPathComponent("migrate.json")
      let legacy = UUID()
      defaults.set([legacy.uuidString], forKey: "suppressed")
      try expect(
        makeRegistry(file, defaults).snapshot() == [legacy],
        "reports suppressed by an older version must stay hidden"
      )
      try expect(
        defaults.object(forKey: "suppressed") == nil,
        "migrated identifiers must leave UserDefaults"
      )
      try expect(
        makeRegistry(file, defaults).snapshot() == [legacy],
        "migrated identifiers must survive the next restart"
      )
    }
  }

  private static func fallsBackToDefaultsWhenTheFileCannotBeWritten(in directory: URL) throws {
    try withDefaults { defaults in
      let blocker = directory.appendingPathComponent("blocker")
      try Data().write(to: blocker)
      let unwritable = blocker.appendingPathComponent("registry.json")
      let id = UUID()
      makeRegistry(unwritable, defaults).insert(id)
      try expect(
        makeRegistry(unwritable, defaults).snapshot() == [id],
        "an unwritable file must not expose an unpublished report after restart"
      )
    }
  }

  private static func makeRegistry(
    _ file: URL,
    _ defaults: UserDefaults
  ) -> SuppressedReportRegistry {
    SuppressedReportRegistry(fileURL: file, defaults: defaults, defaultsKey: "suppressed")
  }

  private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suite = "report-history-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
      throw HarnessFailure(description: "could not create isolated defaults")
    }
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
  }

  private static func makeReport(at date: Date) -> ReportValue {
    ReportValue(
      id: UUID(),
      processName: "Editor",
      windowTitle: nil,
      timeStamp: date,
      artist: nil,
      mediaName: nil,
      mediaProcessName: nil,
      mediaDuration: nil,
      mediaElapsedTime: nil,
      integrations: ["Yohaku"],
      decodedSyncPayload: .legacy(["Yohaku"])
    )
  }

  private static func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw HarnessFailure(description: message) }
  }
}
