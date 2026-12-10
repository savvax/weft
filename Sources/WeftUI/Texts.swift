import Foundation
import WeftCore

/// One lookup for the whole module: keys are English, values come from `Localizable.strings`.
func localized(_ key: String.LocalizationValue) -> String {
  String(localized: key, bundle: .module)
}

/// The state line: one `switch` over every `AppState`.
public func text(_ state: AppState) -> String {
  switch state {
  case .off: localized("state.off")
  case .starting: localized("state.starting")
  case .helper(let problem): text(problem)
  case .on(v4: .capturing, v6: _), .on(v4: _, v6: .capturing): localized("state.working")
  // Only the VPN case is named specially; both pass reasons show the same line.
  case .on(v4: .passThrough, v6: _), .on(v4: _, v6: .passThrough): localized("state.passThrough.vpn")
  case .on(v4: .waiting(.oneLink), v6: _): localized("state.waiting.oneLink")
  case .on(v4: .waiting(.sameRouter), v6: _): localized("state.waiting.sameRouter")
  case .on(v4: .waiting(.noFamily), v6: _): localized("state.waiting.noFamily")
  }
}

public func text(_ problem: HelperProblem) -> String {
  switch problem {
  case .notInstalled: localized("helper.notInstalled")
  case .needsUpdate: localized("helper.needsUpdate")
  case .needsApproval: localized("helper.needsApproval")
  case .disabledInSettings: localized("helper.disabledInSettings")
  case .unavailable: localized("helper.unavailable")
  }
}

/// The per-link line: numbers come from `link`; `sameRouter(as:)` already carries the
/// hardware port name of the other link.
public func text(_ reason: LinkReason, link: LinkStatus, among: [LinkStatus]) -> String {
  switch reason {
  case .working:
    String(
      localized: "reason.working", defaultValue: "working, \(rate(link.rate.down)), \(share(link.share)) of traffic",
      bundle: .module
    )
  case .idleFastNotSaturated: localized("reason.idleFastNotSaturated")
  case .sameRouter(let port):
    String(localized: "reason.sameRouter", defaultValue: "same router as \(port)", bundle: .module)
  case .pausedVPN: localized("reason.pausedVPN")
  case .reserve: localized("reason.reserve")
  case .quotaExhausted: localized("reason.quotaExhausted")
  case .off: localized("reason.off")
  case .checking: localized("reason.checking")
  case .noInternet: localized("reason.noInternet")
  case .captivePortal: localized("reason.captivePortal")
  case .noRoute: localized("reason.noRoute")
  case .notAggregating: localized("reason.notAggregating")
  }
}

/// One VoiceOver line per row: name, role, rate, reason; the share is in the `.working` reason.
public func text(_ link: LinkStatus, among: [LinkStatus]) -> String {
  [link.hardwarePort, text(link.role), rate(link.rate.down), text(link.reason, link: link, among: among)]
    .joined(separator: ", ")
}

/// The line under the Helper buttons: what is running or how it ended.
func text(_ action: HelperAction) -> String {
  switch action {
  case .installing: localized("helper.action.installing")
  case .uninstalling: localized("helper.action.uninstalling")
  case .succeeded: localized("helper.action.succeeded")
  case .cancelled: localized("helper.action.cancelled")
  case .failed(let reason): reason
  }
}

public func text(_ role: LinkRole) -> String {
  switch role {
  case .active: localized("role.active")
  case .overflow: localized("role.overflow")
  case .reserve: localized("role.reserve")
  case .off: localized("role.off")
  }
}

public func text(_ kind: LinkKind) -> String {
  switch kind {
  case .ethernet: localized("kind.ethernet")
  case .wifi: localized("kind.wifi")
  case .tether: localized("kind.tether")
  case .other: localized("kind.other")
  }
}

public func text(_ health: LinkHealth) -> String {
  switch health {
  case .checking: localized("reason.checking")
  case .working: localized("health.working")
  case .noInternet: localized("reason.noInternet")
  case .captivePortal: localized("reason.captivePortal")
  case .noRoute: localized("reason.noRoute")
  }
}

/// One line per user rule in the Rules tab: match, action, strict.
public func text(_ rule: Rule) -> String {
  let strict = rule.strict ? ", \(localized("rule.strict"))" : ""
  return "\(text(rule.match)) \u{2192} \(text(rule.action))\(strict)"
}

public func text(_ match: RuleMatch) -> String {
  switch match {
  case .address(let cidr, nil):
    String(localized: "rule.address", defaultValue: "address \(cidr.description)", bundle: .module)
  case .address(let cidr, let port?):
    String(
      localized: "rule.addressPort", defaultValue: "address \(cidr.description), port \(Int(port))", bundle: .module)
  case .domain(let suffix):
    String(localized: "rule.domain", defaultValue: "domain \(suffix)", bundle: .module)
  }
}

public func text(_ action: RuleAction) -> String {
  switch action {
  case .distribute: localized("action.distribute")
  case .only(let linkName):
    String(localized: "action.only", defaultValue: "only via \(linkName)", bundle: .module)
  case .primary: localized("action.primary")
  case .downloader: localized("action.downloader")
  }
}

/// The "decision" column of the log: which link, or why not Weft at all.
public func text(_ decision: Decision) -> String {
  switch decision {
  case .managed(let link, _, _):
    String(localized: "decision.kind.managed", defaultValue: "via \(link.name)", bundle: .module)
  case .passThrough(let interface, _):
    String(localized: "decision.kind.passThrough", defaultValue: "pass-through \(interface.name)", bundle: .module)
  case .reject(let rejection, _):
    String(localized: "decision.kind.rejected", defaultValue: "rejected: \(text(rejection))", bundle: .module)
  }
}

public func text(_ rejection: Rejection) -> String {
  switch rejection {
  case .flowLimit: localized("rejection.flowLimit")
  case .strictRuleUnavailable: localized("rejection.strictRuleUnavailable")
  case .noRoute: localized("rejection.noRoute")
  }
}

/// Reason codes of the decision log, shortest useful line each.
public func text(_ reason: Reason) -> String {
  switch reason {
  case .naturalRouteNotDefault: localized("decision.naturalRouteNotDefault")
  case .naturalRouteNotManaged: localized("decision.naturalRouteNotManaged")
  case .notCapturing: localized("decision.notCapturing")
  case .noLinkForFamily: localized("decision.noLinkForFamily")
  case .insufficientData: localized("decision.insufficientData")
  case .rulePrimary: localized("decision.rulePrimary")
  case .rulePinned: localized("decision.rulePinned")
  case .ruleDownloader: localized("decision.ruleDownloader")
  case .affinity: localized("decision.affinity")
  case .fillInOrder: localized("decision.fillInOrder")
  case .proportional: localized("decision.proportional")
  case .explore: localized("decision.explore")
  case .equalize: localized("decision.equalize")
  case .flowLimit: localized("decision.flowLimit")
  case .strictRuleUnavailable: localized("decision.strictRuleUnavailable")
  case .noRoute: localized("decision.noRoute")
  }
}

/// "Why no gain?", one sentence per blocker.
public func text(_ blocker: GainBlocker) -> String {
  switch blocker {
  case .sameRouter: localized("blocker.sameRouter")
  case .vpn: localized("blocker.vpn")
  case .singleConnection: localized("blocker.singleConnection")
  case .affinityHoldsAll: localized("blocker.affinityHoldsAll")
  case .missingIPv6: localized("blocker.missingIPv6")
  case .secondLinkTooSlow: localized("blocker.secondLinkTooSlow")
  }
}

func text(_ error: FormError) -> String {
  switch error {
  case .invalidNumber: localized("error.invalidNumber")
  case .bothOrNeither: localized("error.bothOrNeither")
  case .invalidAddress: localized("error.invalidAddress")
  case .invalidPort: localized("error.invalidPort")
  case .emptyDomain: localized("error.emptyDomain")
  case .missingLink: localized("error.missingLink")
  }
}

/// The exact list of what the root helper does, shared by the Helper tab and the first-run screen.
public func helperTasks() -> [String] {
  [localized("helper.task.adapter"), localized("helper.task.routes"), localized("helper.task.watchdog")]
}
