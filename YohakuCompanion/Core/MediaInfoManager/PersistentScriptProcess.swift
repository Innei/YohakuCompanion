// PersistentScriptProcess.swift
// YohakuCompanion

import Darwin
import Foundation

enum PersistentScriptResult: Sendable, Equatable {
  case completed(Data)
  case launchFailed
  case timedOut
  case terminated
}

// The caller must serialize `request(timeout:)`; `stop()` may be called from
// any thread.
final class PersistentScriptProcess: @unchecked Sendable {
  private final class Session: @unchecked Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    var buffer = Data()
    var responseCount = 0

    func kill() {
      guard process.isRunning else { return }
      Darwin.kill(process.processIdentifier, SIGKILL)
    }
  }

  private let executableURL: URL
  private let arguments: [String]
  private let maximumResponses: Int
  private let lock = NSLock()
  private var session: Session?

  init(executableURL: URL, arguments: [String], maximumResponses: Int) {
    self.executableURL = executableURL
    self.arguments = arguments
    self.maximumResponses = max(1, maximumResponses)
  }

  deinit {
    session?.kill()
  }

  func request(timeout: TimeInterval) -> PersistentScriptResult {
    guard timeout > 0 else { return .timedOut }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    guard let session = activeSession() else { return .launchFailed }

    var newline: UInt8 = 0x0A
    guard Darwin.write(session.input.fileHandleForWriting.fileDescriptor, &newline, 1) == 1 else {
      retire(session)
      return .terminated
    }

    let result = readLine(from: session, deadline: deadline)
    guard case .completed = result else {
      // A late response must never be read as the answer to the next request.
      retire(session)
      return result
    }

    session.responseCount += 1
    if session.responseCount >= maximumResponses {
      retire(session)
    }
    return result
  }

  func stop() {
    lock.lock()
    let session = self.session
    self.session = nil
    lock.unlock()
    session?.kill()
  }

  private func activeSession() -> Session? {
    lock.lock()
    defer { lock.unlock() }
    if let session, session.process.isRunning { return session }

    let session = Session()
    session.process.executableURL = executableURL
    session.process.arguments = arguments
    session.process.standardInput = session.input
    session.process.standardOutput = session.output
    session.process.standardError = FileHandle.nullDevice

    // Writing to a child that has just died would otherwise raise SIGPIPE and
    // take the whole app down.
    _ = fcntl(session.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

    do {
      try session.process.run()
    } catch {
      self.session = nil
      return nil
    }
    self.session = session
    return session
  }

  private func retire(_ session: Session) {
    lock.lock()
    if self.session === session { self.session = nil }
    lock.unlock()
    session.kill()
  }

  private func readLine(from session: Session, deadline: TimeInterval) -> PersistentScriptResult {
    let descriptor = session.output.fileHandleForReading.fileDescriptor
    var chunk = [UInt8](repeating: 0, count: 65_536)

    while true {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { return .timedOut }

      var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = Darwin.poll(&event, 1, Int32((remaining * 1_000).rounded(.up)))
      if ready == 0 { return .timedOut }
      if ready < 0 {
        if errno == EINTR { continue }
        return .terminated
      }

      let count = Darwin.read(descriptor, &chunk, chunk.count)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { return .terminated }

      if let newline = chunk[..<count].firstIndex(of: 0x0A) {
        session.buffer.append(contentsOf: chunk[..<newline])
        let line = session.buffer
        session.buffer = Data(chunk[(newline + 1)..<count])
        return .completed(line)
      }
      session.buffer.append(contentsOf: chunk[..<count])
    }
  }
}
