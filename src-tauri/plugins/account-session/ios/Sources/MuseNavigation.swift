import Foundation

/// Shared by WKNavigationAction (including new windows) and the final response.
/// A request from a trusted origin does not confer trust on its destination.
enum MuseNavigation {
  enum Route: Equatable { case account, connector, browser, reject }

  static func route(_ url: URL, allowed: Bool, googleAuth: Bool,
                    connectorHost: String?, startConnector: Bool) -> Route {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
          !host.isEmpty, url.user == nil, url.password == nil else { return .reject }
    // This host is a redirector even though its parent is in the account list.
    if host != "l.meta.ai" && (allowed || googleAuth) { return .account }
    guard url.port == nil || url.port == 443 else { return .reject }
    if host != "l.meta.ai" && (connectorHost == host || startConnector) { return .connector }
    // Don't send an authorization flow, signed resource or private callback to
    // another app. Never peel a nested destination out of a redirect URL.
    guard connectorHost == nil, canShare(url) else { return .reject }
    return .browser
  }

  static func canShare(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let host = parts.host?.lowercased(), !host.isEmpty,
          parts.user == nil, parts.password == nil,
          parts.scheme?.lowercased() == "https" else { return false }
    let reserved = ["code", "state", "access_token", "id_token", "refresh_token", "token",
                    "client_id", "redirect_uri", "response_type", "signature", "sig", "x-amz-signature",
                    "media_grant", "samlresponse", "samlrequest", "ticket", "api_key"]
    if parts.queryItems?.contains(where: { reserved.contains($0.name.lowercased()) }) == true { return false }
    let fragment = parts.fragment?.lowercased() ?? ""
    if reserved.contains(where: { fragment.contains($0 + "=") }) { return false }
    // Match complete authorization endpoints, not documentation slugs such
    // as /articles/oauth-apps or /guides/callbacks.
    let segments = parts.path.lowercased().split(separator: "/")
    let restricted: Set<Substring> = ["oauth", "oauth2", "authorize", "callback", "sso"]
    return !segments.contains(where: restricted.contains) && !segments.suffix(2).elementsEqual(["login", "device"])
  }

  static func isContent(_ url: URL?) -> Bool {
    guard let url else { return false }
    return url.scheme?.lowercased() != "about" && url.host?.lowercased() != "l.meta.ai"
  }
}
