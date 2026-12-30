import Foundation

@main
struct SafetyTests {
  static func main() {
    precondition(ProfileSafety.normalizedEmail(" A@EXAMPLE.ORG ") == "a@example.org")
    precondition(ProfileSafety.normalizedEmail("not an email") == nil)
    precondition(ProfileSafety.normalizedEmail("a@@example.org") == nil)
    precondition(!ProfileSafety.identityMismatch(expected: "a@example.org", detected: "A@example.org"))
    precondition(ProfileSafety.identityMismatch(expected: "a@example.org", detected: "b@example.org"))
    precondition(!ProfileSafety.identityMismatch(expected: nil, detected: "b@example.org"))
    precondition(!ProfileSafety.identityMismatch(expected: "a@example.org", detected: nil))
    precondition(ProfileSafety.shouldPause(status: 403))
    precondition(ProfileSafety.shouldPause(status: 429))
    precondition(!ProfileSafety.shouldPause(status: 200))
    precondition(!ProfileSafety.shouldPause(status: 401))
    let a = UUID().uuidString, b = UUID().uuidString
    precondition(ProfileSafety.matches(uuid: a, sequence: 1, view: 2, currentUuid: a, currentSequence: 1, currentView: 2))
    precondition(!ProfileSafety.matches(uuid: a, sequence: 1, view: 2, currentUuid: b, currentSequence: 1, currentView: 2))
    precondition(!ProfileSafety.matches(uuid: a, sequence: 1, view: 2, currentUuid: a, currentSequence: 2, currentView: 2))
    precondition(!ProfileSafety.matches(uuid: a, sequence: 1, view: 2, currentUuid: a, currentSequence: 1, currentView: 3))
    print("PASS: 15 profile security policy checks (no live account)")
  }
}
