import Foundation

enum ProfileSafety {
  static func normalizedEmail(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
    guard candidate.count <= 120, !candidate.contains(where: { $0.isWhitespace }),
          parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
          !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return nil }
    return candidate
  }

  static func identityMismatch(expected: String?, detected: String?) -> Bool {
    guard let a = normalizedEmail(expected), let b = normalizedEmail(detected) else { return false }
    return a != b
  }

  static func matches(uuid: String, sequence: UInt64, view: UInt64,
                      currentUuid: String, currentSequence: UInt64, currentView: UInt64) -> Bool {
    guard let left = UUID(uuidString: uuid), let right = UUID(uuidString: currentUuid) else { return false }
    return left == right && sequence == currentSequence && view == currentView
  }

  static func shouldPause(status: Int) -> Bool { status == 403 || status == 429 }
}
