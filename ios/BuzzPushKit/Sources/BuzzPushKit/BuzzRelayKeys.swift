import Foundation

/// The keys and capabilities enrollment takes from a relay's NIP-11 document.
struct RelayKeys {
  /// The current push delegation key.
  let pushPubkey: String
  /// NIP-11 `self`, which signs the relay's own events, if it advertises one.
  let metadataPubkey: String?
  /// Whether the relay reads and pushes group mentions (`supported_extensions`
  /// lists `buzz-mentionable-groups`). A push wake looks for group mentions only
  /// then.
  let mentionableGroups: Bool

  static let mentionableGroupsExtension = "buzz-mentionable-groups"

  /// Reads `data`, a NIP-11 document, which must name exactly one current push
  /// key that `isPubkey` accepts. A `self` that `isPubkey` refuses is no key.
  init(data: Data, isPubkey: (String) -> Bool) throws {
    let document: RelayInformation
    do {
      document = try JSONDecoder().decode(RelayInformation.self, from: data)
    } catch {
      throw BuzzDevPushEnrollmentError.invalidRelayDescriptor
    }
    let current = document.push.keys.filter(\.current)
    guard current.count == 1, isPubkey(current[0].pubkey) else {
      throw BuzzDevPushEnrollmentError.invalidRelayDescriptor
    }
    pushPubkey = current[0].pubkey
    metadataPubkey = document.relaySelf.flatMap { isPubkey($0) ? $0 : nil }
    mentionableGroups =
      document.supportedExtensions?.contains(Self.mentionableGroupsExtension) ?? false
  }
}

private struct RelayInformation: Decodable {
  struct Push: Decodable {
    struct Key: Decodable {
      let pubkey: String
      let current: Bool
    }
    let keys: [Key]
  }
  let relaySelf: String?
  let supportedExtensions: [String]?
  let push: Push

  enum CodingKeys: String, CodingKey {
    case relaySelf = "self"
    case supportedExtensions = "supported_extensions"
    case push
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    push = try container.decode(Push.self, forKey: .push)
    relaySelf = try? container.decode(String.self, forKey: .relaySelf)
    // Optional, as for `self`: a list that doesn't decode offers nothing.
    supportedExtensions = try? container.decode([String].self, forKey: .supportedExtensions)
  }
}
