import Observation
import WeftCore
import WeftShared

/// The add-rule form of the Rules tab. Holds the text as typed; `rule(id:)` validates it.
@Observable final class RuleDraft {
  enum Match: CaseIterable, Identifiable {
    case address
    case domain
    var id: Self { self }
  }

  enum Action: CaseIterable, Identifiable {
    case distribute
    case only
    case primary
    case downloader
    var id: Self { self }
  }

  var match: Match = .address
  /// CIDR text such as "10.0.0.0/8".
  var address = ""
  /// Optional port text; empty means any port.
  var port = ""
  /// Domain suffix text such as "example.com".
  var domain = ""
  var action: Action = .distribute
  /// Interface name for `.only`; empty until the user picks one.
  var linkName = ""
  var strict = false
  var error: FormError?

  /// The rule, or why the form cannot become one. `CIDR(String)` already rejects host bits.
  func rule(id: UInt32) -> Result<Rule, FormError> {
    let match: RuleMatch
    switch self.match {
    case .address:
      guard let cidr = CIDR(address.trimmingCharacters(in: .whitespaces)) else { return .failure(.invalidAddress) }
      let portText = port.trimmingCharacters(in: .whitespaces)
      let port: UInt16?
      if portText.isEmpty {
        port = nil
      } else if let value = UInt16(portText) {
        port = value
      } else {
        return .failure(.invalidPort)
      }
      match = .address(cidr, port: port)
    case .domain:
      let suffix = domain.trimmingCharacters(in: .whitespaces).lowercased()
      guard !suffix.isEmpty else { return .failure(.emptyDomain) }
      match = .domain(suffix: suffix)
    }
    let action: RuleAction
    switch self.action {
    case .distribute: action = .distribute
    case .primary: action = .primary
    case .downloader: action = .downloader
    case .only:
      guard !linkName.isEmpty else { return .failure(.missingLink) }
      action = .only(linkName: linkName)
    }
    return .success(Rule(id: id, match: match, action: action, strict: strict))
  }

  /// After a rule was added: the match fields are empty again, the action stays.
  func clearMatch() {
    address = ""
    port = ""
    domain = ""
    error = nil
  }
}
