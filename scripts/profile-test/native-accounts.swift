// swiftc -parse-as-library .../NativeAccountBridge.swift scripts/profile-test/native-accounts.swift -o /tmp/native-accounts
import Foundation

@main
struct NativeAccountsTests {
  @MainActor static func main() async throws {
    typealias Bridge = NativeAccountBridge
    let capability = UUID().uuidString.lowercased()
    var requests: [(Bridge.Operation, String, UInt64)] = []
    let bridge = Bridge(initialTimeout: .milliseconds(150), leaseTimeout: .milliseconds(150))
    let sender: Bridge.Send = { requests.append(($0, $1, $2)) }
    var streamErrors: [Bridge.Failure] = []
    let failed: @MainActor (Bridge.Failure) -> Void = { streamErrors.append($0) }
    var completions = 0
    var changes = 0
    var errors: [Bridge.Failure] = []
    let completion: Bridge.Completion = { result in
      switch result {
      case .failure(let error): errors.append(error)
      case .success(let accounts):
        precondition(accounts.count == 1 && accounts[0].authState == .loggedOut)
        completions += 1
      }
    }
    @MainActor func frame(_ index: Int, _ kind: String, _ version: Int, id: String? = nil) throws -> Bridge.Frame {
      let (_, requestId, generation) = requests[index]
      var json: [String: Any] = [
        "version": 1, "requestId": id ?? requestId, "generation": generation,
        "stateVersion": version, "kind": kind,
        "accounts": [["providerId": "dot", "uuid": "20000000-0000-4000-8000-000000000002",
                      "authState": "logged_out", "active": false, "paused": kind == "changed"]],
      ]
      if kind == "heartbeat" || kind == "failed" { json["accounts"] = [String]() }
      if kind == "failed" { json["error"] = "storage" }
      return try JSONDecoder().decode(Bridge.Frame.self, from: JSONSerialization.data(withJSONObject: json))
    }
    precondition(bridge.install(capability: capability, send: sender))
    precondition(bridge.install(capability: capability, send: sender))
    precondition(!bridge.install(capability: "wrong", send: sender))
    bridge.subscribe(completion: completion, onFailure: failed)
    precondition(requests.count == 1 && requests[0].0 == .subscribe)
    let cancelled = try frame(0, "initial", 1)
    bridge.disconnect()
    bridge.disconnect()
    precondition(requests.count == 2 && requests[1].0 == .cancel && errors == [.cancelled])
    precondition(!bridge.receive(cancelled, capability: capability))
    precondition(bridge.install(capability: capability, send: sender))
    precondition(requests.count == 2) // delayed install ack cannot undo a disconnect
    bridge.subscribe(completion: completion, onFailure: failed) { accounts in
      precondition(accounts[0].paused)
      changes += 1
    }
    let initial = try frame(2, "initial", 2)
    let stale = try frame(0, "initial", 9, id: requests[2].1)
    let wrongId = try frame(2, "initial", 9, id: requests[0].1)
    precondition(!bridge.receive(stale, capability: capability))
    precondition(!bridge.receive(wrongId, capability: capability))
    precondition(!bridge.receive(initial, capability: "wrong"))
    precondition(bridge.latest == nil && completions == 0)
    precondition(bridge.receive(initial, capability: capability))
    precondition(bridge.receive(initial, capability: capability))
    let duplicate = try frame(2, "initial", 3)
    precondition(bridge.receive(duplicate, capability: capability))
    let update = try frame(2, "changed", 4)
    let older = try frame(2, "changed", 3)
    precondition(bridge.receive(update, capability: capability))
    precondition(bridge.receive(update, capability: capability))
    precondition(bridge.receive(older, capability: capability))
    precondition(bridge.latest?.stateVersion == 4 && completions == 1 && changes == 1)
    bridge.disconnect()
    precondition(bridge.latest == nil && !bridge.receive(update, capability: capability))
    bridge.subscribe(completion: completion, onFailure: failed)
    try await Task.sleep(for: .milliseconds(500))
    precondition(errors == [.cancelled, .timeout] && requests.last?.0 == .cancel)
    bridge.close()
    bridge.subscribe(completion: completion, onFailure: failed)
    precondition(errors.last == .unauthorized && requests.last?.0 == .close)

    // The plugin can receive multiple frames before a consumer binds.
    let warm = Bridge(leaseTimeout: .milliseconds(150))
    let index = requests.count
    precondition(warm.install(capability: capability, send: sender))
    let first = try frame(index, "initial", 10)
    let newest = try frame(index, "changed", 11)
    precondition(warm.receive(first, capability: capability))
    precondition(warm.receive(newest, capability: capability))
    var replays = 0
    warm.subscribe(completion: { result in
      guard case .success(let accounts) = result else { preconditionFailure() }
      precondition(accounts.first?.paused == true)
      replays += 1
    }, onFailure: failed)
    precondition(replays == 1 && requests.count == index + 1)
    warm.subscribe(completion: completion, onFailure: failed)
    precondition(errors.last == .busy)
    let storage = try frame(index, "failed", 12)
    precondition(warm.receive(storage, capability: capability))
    precondition(!warm.receive(storage, capability: capability))
    precondition(streamErrors == [.storage] && warm.latest == nil && replays == 1)
    let retryIndex = requests.count
    warm.subscribe(completion: completion, onFailure: failed)
    let retry = try frame(retryIndex, "initial", 13)
    let heartbeat = try frame(retryIndex, "heartbeat", 13)
    precondition(warm.receive(retry, capability: capability))
    precondition(warm.receive(heartbeat, capability: capability))
    precondition(warm.latest?.kind == .initial && completions == 2)
    try await Task.sleep(for: .milliseconds(500))
    precondition(streamErrors == [.storage, .timeout] && warm.latest == nil)
    warm.subscribe(completion: completion, onFailure: failed)
    precondition(requests.last?.0 == .subscribe && !warm.receive(retry, capability: capability))
    warm.close()
    precondition(errors.last == .cancelled && requests.last?.0 == .close)
    // Production host: no background prewarm, install can race the first mount.
    let live = Bridge()
    let list = NativeAccountListModel(live)
    let start = requests.count
    list.start()
    precondition(live.install(capability: capability, prewarm: false, send: sender))
    precondition(requests.count == start)
    list.start()
    list.start()
    precondition(requests.count == start + 1)
    let loaded = try frame(start, "initial", 20)
    let idle = try frame(start, "heartbeat", 21)
    let unchanged = Bridge.Frame(version: 1, requestId: loaded.requestId, generation: loaded.generation,
                                 stateVersion: 22, kind: .changed, accounts: loaded.accounts, error: nil)
    precondition(live.receive(loaded, capability: capability))
    precondition(live.receive(idle, capability: capability))
    precondition(live.receive(unchanged, capability: capability))
    guard case .loaded(let accounts, 20, nil) = list.state else { preconditionFailure() }
    precondition(accounts.count == 1)
    let actual = try frame(start, "changed", 23)
    precondition(live.receive(actual, capability: capability))
    guard case .loaded(let updated, 20, .some(23)) = list.state else { preconditionFailure() }
    precondition(updated.first?.paused == true)
    list.stop()
    list.stop()
    precondition(requests.count == start + 2 && requests.last?.0 == .cancel)
    list.start()
    precondition(!live.receive(actual, capability: capability))
    let resumed = try frame(start + 2, "initial", 26)
    precondition(live.receive(resumed, capability: capability))
    guard case .loaded(_, 26, nil) = list.state else { preconditionFailure() }
    let issue = try frame(start + 2, "failed", 27)
    precondition(live.receive(issue, capability: capability))
    guard case .failed(.storage) = list.state else { preconditionFailure() }
    list.start()
    let empty = Bridge.Frame(version: 1, requestId: requests.last!.1, generation: requests.last!.2,
                             stateVersion: 28, kind: .initial, accounts: [], error: nil)
    precondition(live.receive(empty, capability: capability))
    guard case .loaded(let rows, 28, nil) = list.state, rows.isEmpty else { preconditionFailure() }
    list.stop()
    live.close()
    print("Native account list: initial, actual changes, reconnect, failure and empty passed")
    print("Native account lifecycle passed")
  }
}
