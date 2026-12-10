/// Why a settings form refused its input. Text: `text(_ error:)` in `Texts.swift`.
enum FormError: Hashable, Error {
  /// Not a positive number.
  case invalidNumber
  /// Capacity: one field filled and the other empty.
  case bothOrNeither
  /// `CIDR(String)` returned nil: malformed or host bits set.
  case invalidAddress
  case invalidPort
  case emptyDomain
  case missingLink
}
