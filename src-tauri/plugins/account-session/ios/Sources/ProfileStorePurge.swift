import Foundation
import WebKit

/// Purge only the explicitly identified persistent profile. Clear cookies in
/// the network process as well as on disk before removing the store directory.
@available(iOS 17.0, macOS 14.0, *)
enum ProfileStorePurge {
  static func remove(_ identifier: UUID, completion: @escaping (Error?) -> Void) {
    WKWebsiteDataStore.fetchAllDataStoreIdentifiers { identifiers in
      guard identifiers.contains(identifier) else { completion(nil); return }
      clearExistingStore(identifier, completion: completion)
    }
  }

  private static func clearExistingStore(_ identifier: UUID, completion: @escaping (Error?) -> Void) {
    let store = WKWebsiteDataStore(forIdentifier: identifier)
    guard store.identifier == identifier, store.isPersistent else {
      completion(NSError(domain: "YeeAgent.ProfileStore", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Unexpected website data store identity"]))
      return
    }
    let cookieStore = store.httpCookieStore
    cookieStore.getAllCookies { cookies in
      let group = DispatchGroup()
      for cookie in cookies {
        group.enter()
        cookieStore.delete(cookie) { group.leave() }
      }
      group.notify(queue: .main) {
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
          cookieStore.getAllCookies { remaining in
            guard remaining.isEmpty else {
              completion(NSError(domain: "YeeAgent.ProfileStore", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Profile cookies remain after clearing"]))
              return
            }
            // Let the callback release its local store before removing the
            // identifier; no active view or concurrent cookie op may own it.
            DispatchQueue.main.async {
              WKWebsiteDataStore.remove(forIdentifier: identifier) { error in
                completion(error)
              }
            }
          }
        }
      }
    }
  }
}
