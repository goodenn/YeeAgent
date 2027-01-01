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
    func route(_ raw: String, allowed: Bool = false, connector: String? = nil, start: Bool = false) -> MuseNavigation.Route {
      MuseNavigation.route(URL(string: raw)!, allowed: allowed, googleAuth: false,
                           connectorHost: connector, startConnector: start)
    }
    precondition(route("https://muse.ai/", allowed: true) == .account)
    precondition(route("https://l.meta.ai/r", allowed: true) == .browser)
    precondition(route("https://article.example/read") == .browser)
    precondition(route("https://docs.github.com/articles/oauth-apps") == .browser)
    precondition(route("https://example.org/oauth2/authorize") == .reject)
    precondition(route("https://github.com/login/oauth", start: true) == .connector)
    precondition(route("https://github.com/login", connector: "github.com") == .connector)
    precondition(route("https://other.example/", connector: "github.com") == .reject)
    for link in ["http://example.org/", "https://name@example.org/", "https://example.org/callback",
                 "https://example.org/?code=value", "https://example.org/#access_token=value",
                 "https://example.org/?X-Amz-Signature=value", "https://example.org:444/"] {
      precondition(route(link) == .reject)
    }
    precondition(!MuseNavigation.isContent(URL(string: "about:blank")))
    precondition(MuseNavigation.isContent(URL(string: "https://muse.ai/")))
    print("PASS profile and Muse navigation policy (no live account)")
  }
}
