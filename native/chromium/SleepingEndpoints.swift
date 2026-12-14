import Foundation
import UserNotifications

@MainActor
final class SleepingEndpoints {
  private struct Rule: Decodable {
    let url: String
    let everySeconds: Double?
    let extract: [String: String]
  }
  private var due: [String: Date] = [:]
  private var seen: [String: Int] = [:]
  private var pending = Set<String>()
  func tick(_ lab: Lab) {
    for c in lab.profile.state.connections {
      guard lab.sessions[c.id]?.sleeping != false else {
        due.removeValue(forKey: c.id)
        seen.removeValue(forKey: c.id)
        continue
      }
      guard !pending.contains(c.id), due[c.id, default: .distantPast] <= Date(),
        let raw = c.endpointJson,
        let rule = try? JSONDecoder().decode(Rule.self, from: Data(raw.utf8)),
        rule.url.hasPrefix("https://"),
        routeNavigation(connection: c, destination: rule.url, subframe: false, userLink: false)
          == .inPane,
        lab.notificationDecision(c.id)?.count == true
      else { continue }
      due[c.id] = Date().addingTimeInterval(max(60, rule.everySeconds ?? 300))
      pending.insert(c.id)
      HGPollEndpoint(c.storeId, rule.url) { [weak self, weak lab] status, data in
        guard let self else { return }
        self.pending.remove(c.id)
        guard let lab, (200..<300).contains(status), lab.sessions[c.id]?.sleeping != false,
          lab.profile.state.connections.first(where: { $0.id == c.id }) == c,
          let policy = lab.notificationDecision(c.id), policy.count,
          let count = self.count(data, extract: rule.extract)
        else { return }
        let prior = self.seen.updateValue(count, forKey: c.id)
        lab.connector.observeProviderCount(count, service: c.id)
        if let prior, count > prior {
          let title = c.name + " · " + c.accountLabel
          lab.connector.record(title + " · New unread activity")
          if policy.banner {
            let message = UNMutableNotificationContent()
            message.userInfo = c.notificationTarget
            message.title = title
            message.body = "New unread activity"
            if lab.profile.preference("notifications", "sound", fallback: true) {
              message.sound = .default
            }
            UNUserNotificationCenter.current().add(
              .init(identifier: UUID().uuidString, content: message, trigger: nil))
          }
        }
      }
    }
  }
  private func count(_ data: Data, extract: [String: String]) -> Int? {
    if let pattern = extract["regex"], let body = String(data: data, encoding: .utf8),
      let re = try? NSRegularExpression(pattern: pattern),
      let match = re.firstMatch(in: body, range: NSRange(body.startIndex..., in: body))
    {
      guard match.numberOfRanges > 1, let part = Range(match.range(at: 1), in: body) else {
        return 1
      }
      return Int(body[part].trimmingCharacters(in: .whitespacesAndNewlines)).map { max(0, $0) }
    }
    guard let path = extract["json"],
      var value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    else { return nil }
    for key in path.split(separator: ".").map(String.init) {
      if let object = value as? [String: Any], let next = object[key] {
        value = next
      } else if let a = value as? [Any], let i = Int(key), a.indices.contains(i) {
        value = a[i]
      } else {
        return nil
      }
    }
    if let n = value as? NSNumber { return max(0, n.intValue) }
    if let a = value as? [Any] { return a.count }
    if let s = value as? String { return Int(s) ?? (s.isEmpty ? 0 : 1) }
    return nil
  }
}
