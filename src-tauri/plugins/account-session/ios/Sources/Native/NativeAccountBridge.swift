import Combine
import Foundation

// No WebView or page lifecycle dependency. One request owns one initial reply
// and, until disconnected, a stream of versioned replacements.
@MainActor
final class NativeAccountBridge {
  struct Summary: Decodable, Equatable {
    enum AuthState: String, Decodable { case unknown, authenticated, loggedOut = "logged_out" }
    let providerId: String
    let uuid: UUID
    let authState: AuthState
    let paused: Bool
    let active: Bool
  }

  enum Failure: String, Error, Decodable {
    case cancelled, timeout, unauthorized, network, storage, invalidData, busy
  }

  struct Frame: Decodable {
    enum Kind: String, Decodable { case initial, changed, heartbeat, failed }
    let version: Int
    let requestId: String
    let generation: UInt64
    let stateVersion: UInt64
    let kind: Kind
    let accounts: [Summary]
    let error: Failure?
  }

  enum Operation: String { case subscribe, cancel, close }
  typealias Send = @MainActor (Operation, String, UInt64) -> Void
  typealias Completion = @MainActor (Result<[Summary], Failure>) -> Void

  private struct Consumer {
    let completion: Completion
    let changed: @MainActor ([Summary]) -> Void
    let failed: @MainActor (Failure) -> Void
  }

  private let initialTimeout: Duration
  private let leaseTimeout: Duration
  private var capability: String?
  private var send: Send?
  private var generation: UInt64 = 0
  private var requestId: String?
  private var consumer: Consumer?
  private var timer: Task<Void, Never>?
  private(set) var initialVersion: UInt64?
  var changedVersion: UInt64? { latest?.kind == .changed ? latest?.stateVersion : nil }
  var installed: Bool { send != nil }
  private(set) var latest: Frame?
  private(set) var failure: Failure?

  nonisolated init(initialTimeout: Duration = .seconds(8), leaseTimeout: Duration = .seconds(60)) {
    self.initialTimeout = initialTimeout
    self.leaseTimeout = leaseTimeout
  }

  // Repeating an install after a lost acknowledgement must not replace a live
  // channel, reset its generation or take the consumer's slot.
  func install(capability: String, prewarm: Bool = true, send: @escaping Send) -> Bool {
    if let installed = self.capability {
      guard installed == capability, self.send != nil else { return false }
      if failure == .cancelled { return true }
    } else {
      self.capability = capability
      self.send = send
    }
    if prewarm { startIfNeeded() }
    return true
  }

  func subscribe(completion: @escaping Completion,
                 onFailure: @escaping @MainActor (Failure) -> Void,
                 onChange: @escaping @MainActor ([Summary]) -> Void = { _ in }) {
    guard send != nil else { completion(.failure(.unauthorized)); return }
    guard consumer == nil else { completion(.failure(.busy)); return }
    consumer = Consumer(completion: completion, changed: onChange, failed: onFailure)
    if let latest {
      completion(.success(latest.accounts))
    } else {
      startIfNeeded()
    }
  }

  private func startIfNeeded() {
    guard requestId == nil, let send else { return }
    generation += 1
    let id = UUID().uuidString.lowercased()
    requestId = id
    failure = nil
    armTimeout(initialTimeout)
    send(.subscribe, id, generation)
  }

  private func armTimeout(_ duration: Duration) {
    timer?.cancel()
    timer = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: duration) } catch { return }
      guard !Task.isCancelled else { return }
      self?.finish(.timeout)
    }
  }

  func receive(_ frame: Frame, capability: String) -> Bool {
    guard capability == self.capability, frame.version == 1,
          frame.requestId == requestId, frame.generation == generation else { return false }
    let current = latest?.stateVersion ?? 0
    guard frame.stateVersion >= current else { return true }
    switch frame.kind {
    case .initial:
      guard latest == nil, frame.stateVersion > 0 else { return true }
      initialVersion = frame.stateVersion
      latest = frame
      armTimeout(leaseTimeout)
      consumer?.completion(.success(frame.accounts))
    case .changed:
      guard let latest else { return false }
      guard frame.stateVersion > current, frame.accounts != latest.accounts else { return true }
      self.latest = frame
      armTimeout(leaseTimeout)
      consumer?.changed(frame.accounts)
    case .failed:
      finish(frame.error ?? .invalidData)
    case .heartbeat:
      guard latest != nil else { return false }
      armTimeout(leaseTimeout)
    }
    return true
  }

  func disconnect() { finish(.cancelled) }

  func close() {
    let sender = send
    send = nil
    sender?(.close, requestId ?? UUID().uuidString.lowercased(), generation + 1)
    disconnect()
  }

  private func finish(_ error: Failure) {
    guard let id = requestId else { return }
    requestId = nil
    timer?.cancel()
    timer = nil
    let listener = consumer
    consumer = nil
    let receivedInitial = latest != nil
    initialVersion = nil
    latest = nil
    failure = error
    send?(.cancel, id, generation)
    if !receivedInitial {
      listener?.completion(.failure(error))
    } else if error != .cancelled {
      listener?.failed(error)
    }
  }
}

@MainActor
final class NativeAccountListModel: ObservableObject {
  typealias Bridge = NativeAccountBridge
  enum State {
    case loading
    case loaded([Bridge.Summary], initial: UInt64, changed: UInt64?)
    case failed(Bridge.Failure)
  }

  @Published private(set) var state = State.loading
  private let bridge: Bridge
  private var bound = false
  private var handshake: Task<Void, Never>?

  init(_ bridge: Bridge) { self.bridge = bridge }

  func start() {
    guard !bound else { return }
    state = .loading
    guard bridge.installed else {
      guard handshake == nil else { return }
      handshake = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(8)) } catch { return }
        guard !Task.isCancelled else { return }
        self?.handshake = nil
        self?.state = .failed(.timeout)
      }
      return
    }
    handshake?.cancel()
    handshake = nil
    bound = true
    bridge.subscribe(completion: { [weak self] result in
      guard let self, self.bound else { return }
      switch result {
      case .success(let rows): self.display(rows)
      case .failure(let reason): self.fail(reason)
      }
    }, onFailure: { [weak self] in self?.fail($0) },
       onChange: { [weak self] in self?.display($0) })
  }

  private func display(_ rows: [Bridge.Summary]) {
    guard bound, let initial = bridge.initialVersion else { return }
    state = .loaded(rows, initial: initial, changed: bridge.changedVersion)
  }

  private func fail(_ reason: Bridge.Failure) {
    bound = false
    state = .failed(reason)
  }

  func stop() {
    handshake?.cancel()
    handshake = nil
    bound = false
    bridge.disconnect()
    state = .loading
  }
}
