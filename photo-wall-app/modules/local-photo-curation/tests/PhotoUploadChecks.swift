// Run on macOS from modules/local-photo-curation:
// swiftc -swift-version 6 ios/PhotoReviewPolicy.swift ios/PhotoUploadShared.swift tests/PhotoUploadChecks.swift -o /tmp/PhotoUploadChecks && /tmp/PhotoUploadChecks
// A synthetic, in-memory ledger only. Never call the shared-container or Keychain helpers.
import Foundation

@main struct PhotoUploadChecks {
  typealias Access = PhotoUploadShared.Access
  typealias Candidate = PhotoUploadShared.Candidate
  typealias Item = PhotoUploadShared.Item
  typealias Ledger = PhotoUploadShared.Ledger

  private static let a = Candidate(asset: "fixture-A", version: 101)
  private static let b = Candidate(asset: "fixture-B", version: 202)
  private static let c = Candidate(asset: "fixture-C", version: 303)
  private static let edited = Candidate(asset: "fixture-A", version: 102)
  private static let access = Access(token: "synthetic-fixture-credential-01", client: "fixture-install",
                                     policy: PhotoReviewPolicy.version, expires: 1)

  static func main() throws {
    try ownershipAndPrivacy()
    reservations()
    reclaimExpiredLease()
    versionChangesAndRemoval()
    handoff()
    try receiptReplay()
    capacityAndDuplicates()
    try mailboxRoundTrip()
    print("PASS photo upload ownership, expiry, journal privacy, reservations, leases, edits, handoff, receipts and deduplication")
  }

  static func ownershipAndPrivacy() throws {
    // This expiry is in 1970. Access.valid short-circuits before querying PhotoKit.
    precondition(!access.valid)
    let renewal = Access(token: access.token, client: access.client, policy: access.policy, expires: 2)
    precondition(renewal.owner == access.owner)
    let anotherToken = Access(token: access.token + "x", client: access.client, policy: access.policy, expires: 1)
    let anotherClient = Access(token: access.token, client: "fixture-other", policy: access.policy, expires: 1)
    let anotherPolicy = Access(token: access.token, client: access.client, policy: "fixture-old-policy", expires: 1)
    precondition(Set([access, anotherToken, anotherClient, anotherPolicy].map(\.owner)).count == 4)
    precondition(Data(base64Encoded: access.owner)?.count == 32)

    var ledger = Ledger(owner: access.owner)
    _ = ledger.exchange([a, b], reserve: 1, at: 10)
    let data = try JSONEncoder().encode(ledger)
    let text = String(decoding: data, as: UTF8.self)
    for secret in [access.token, access.client, access.policy, PhotoUploadShared.base] {
      precondition(!text.contains(secret))
    }
    let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(Set(object.keys) == ["owner", "updated", "items"])
    let rows = object["items"] as! [[String: Any]]
    precondition(rows.count == 2 && rows.allSatisfy { Set($0.keys) == ["asset", "version", "status", "until"] })
    let restored = try JSONDecoder().decode(Ledger.self, from: data)
    precondition(restored.owner == access.owner && restored.owner != anotherToken.owner)
  }

  static func reservations() {
    var ledger = Ledger()
    precondition(ledger.exchange([a, a, b, c], reserve: 1, at: 10).isEmpty)
    precondition(ledger.items.map(\.status) == ["host", "pending", "pending"])
    let host = ledger.items[0], second = ledger.items[1]
    precondition(host.until == 42 && ledger.claim(host, now: 41) == nil)
    let busy = ledger.claim(second, now: 11)!
    precondition(busy.status == "busy" && busy.until == 101)
    precondition(ledger.claim(second, now: 12) == nil)
    let held = ledger.exchange([b, c, a], reserve: 1, at: 13)
    precondition(held.map(\.asset) == [b.asset])
    precondition(ledger.items.map(\.status) == ["busy", "host", "pending"])
    precondition(ledger.items[0].until == 101)
    let next = ledger.items[1]
    precondition(ledger.claim(next, now: next.until - 1) == nil)
    precondition(ledger.claim(next, now: next.until) != nil)
  }

  static func reclaimExpiredLease() {
    var ledger = Ledger()
    _ = ledger.exchange([a], reserve: 0, at: 10)
    let original = ledger.items[0]
    let first = ledger.claim(original, now: 10)!
    precondition(ledger.owns(first) && !ledger.owns(original))
    precondition(ledger.claim(original, now: first.until - 1) == nil)
    let replacement = ledger.claim(original, now: first.until)!
    precondition(first.matches(replacement) && first.until != replacement.until)
    precondition(!ledger.owns(first) && ledger.owns(replacement))
    ledger.finish(first, status: "uploaded")
    precondition(ledger.items[0].status == "busy" && ledger.items[0].until == replacement.until)
    ledger.finish(replacement, status: "deferred", until: 220)
    precondition(!ledger.owns(replacement))
    precondition(ledger.exchange([a], reserve: 0, at: 200).isEmpty)
    precondition(ledger.claim(original, now: 219) == nil)
    let later = ledger.claim(original, now: 220)!
    ledger.finish(later, status: "uploaded")
    ledger.finish(later, status: "excluded")
    precondition(ledger.items[0].status == "uploaded" && ledger.claim(original, now: 999) == nil)
  }

  static func versionChangesAndRemoval() {
    var ledger = Ledger()
    _ = ledger.exchange([a], reserve: 0, at: 1)
    let first = ledger.items[0]
    let old = ledger.claim(first, now: 2)!
    precondition(ledger.exchange([edited], reserve: 0, at: 3).isEmpty)
    precondition(ledger.claim(first, now: 3) == nil)
    let current = ledger.items[0]
    let fresh = ledger.claim(current, now: 4)!
    ledger.finish(old, status: "uploaded")
    precondition(ledger.items[0].version == edited.version && ledger.items[0].status == "busy")
    _ = ledger.exchange([], reserve: 0, at: 5)
    ledger.finish(fresh, status: "uploaded")
    precondition(ledger.items.isEmpty && ledger.claim(current, now: 50) == nil)
  }

  static func handoff() {
    var ledger = Ledger()
    _ = ledger.exchange([a, b, c], reserve: 2, at: 1)
    let host = ledger.items[0], stale = ledger.items[1], available = ledger.items[2]
    ledger.handedOff(Item(asset: host.asset, version: host.version + 1))
    ledger.handedOff(available)
    precondition(ledger.items.count == 3)
    ledger.handedOff(host)
    ledger.handedOff(host)
    precondition(ledger.items.map(\.asset) == [b.asset, c.asset])
    let claimed = ledger.claim(stale, now: stale.until)!
    ledger.handedOff(stale)
    precondition(ledger.items.first?.status == "busy")
    ledger.finish(claimed, status: "uploaded")
    ledger.handedOff(stale)
    precondition(ledger.items.first?.status == "uploaded")
  }

  static func receiptReplay() throws {
    var ledger = Ledger(owner: access.owner)
    _ = ledger.exchange([a, b, c], reserve: 0, at: 1)
    let one = ledger.items[0], two = ledger.items[1], three = ledger.items[2]
    ledger.finish(one, status: "uploaded")
    precondition(!ledger.items[0].terminal)
    let uploaded = ledger.claim(one, now: 2)!, excluded = ledger.claim(two, now: 2)!
    ledger.finish(uploaded, status: "uploaded")
    ledger.finish(excluded, status: "excluded")
    let data = try JSONEncoder().encode(ledger)
    var restored = try JSONDecoder().decode(Ledger.self, from: data)
    for now in [3.0, 4.0] {
      let receipts = restored.exchange([a, b, c], reserve: 1, at: now)
      precondition(receipts.map(\.status) == ["uploaded", "excluded"])
      precondition(restored.items[2].matches(three) && restored.items[2].status == "host")
    }
    precondition(restored.exchange([edited, c], reserve: 0, at: 6).isEmpty)
    precondition(restored.items.map(\.status) == ["pending", "pending"])
  }

  static func capacityAndDuplicates() {
    var ledger = Ledger()
    let batch = (0..<(PhotoUploadShared.limit + 20)).map { Candidate(asset: "fixture-\($0)", version: 1) }
    _ = ledger.exchange(batch, reserve: 0, at: 7)
    precondition(ledger.items.count == PhotoUploadShared.limit && ledger.updated == 7)
    _ = ledger.exchange([a, a, b, b, c], reserve: 2, at: 8)
    precondition(ledger.items.map(\.asset) == [a.asset, b.asset, c.asset])
    precondition(ledger.items.map(\.status) == ["host", "host", "pending"])
  }

  static func mailboxRoundTrip() throws {
    let now = 1_797_563_210.875
    let statuses = ["pending", "host", "busy", "deferred", "uploaded", "excluded"]
    func fixture(_ i: Int) -> Item {
      let state = statuses[i % statuses.count]
      let version = now * 1000 - Double(i * 19_531_711)
      let until = state == "pending" ? 0 : now + Double(i * 19) / 7
      return Item(asset: UUID().uuidString + "/L0/001", version: version, status: state, until: until)
    }
    var ledger = Ledger(owner: access.owner, updated: now, items: (0..<64).map(fixture))
    let encoded = try PhotoUploadShared.encodeMailbox(ledger)
    precondition(!encoded.isEmpty && encoded.count <= 4000)
    let restored = try PhotoUploadShared.decodeMailbox(encoded)
    precondition(ledger == restored)
    print("PASS 64 synthetic photo identifiers and mixed statuses round-trip in \(encoded.count) bytes")

    ledger.items.append(contentsOf: (64..<320).map(fixture))
    do {
      _ = try PhotoUploadShared.encodeMailbox(ledger)
      preconditionFailure("Oversized mailbox accepted")
    } catch let error as URLError {
      precondition(error.code == .dataLengthExceedsMaximum)
    }
  }
}
