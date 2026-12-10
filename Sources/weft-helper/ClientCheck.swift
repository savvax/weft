import Darwin
import Security
import WeftShared

/// The peer must be the recorded user and, unless the record trusts every
/// process of that user (developer mode), its code must have the recorded hash, a valid
/// signature and the hardened runtime.
struct ClientCheck {
  /// Nil when the record is missing or malformed: then nobody is accepted.
  let record: Install.Record?

  func accepts(_ fd: Int32) -> Bool {
    guard let record else { return false }
    var credential = xucred()
    var length = socklen_t(MemoryLayout<xucred>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &credential, &length) == 0, credential.cr_uid == record.uid
    else { return false }
    guard !record.trustAnyProcess else { return true }
    guard let code = code(fd), let information = Self.signingInformation(code) else { return false }
    return Self.data(information, kSecCodeInfoUnique) == record.cdhash && Self.flags(information).contains(.runtime)
  }

  /// The running, valid code behind the peer's audit token.
  private func code(_ fd: Int32) -> SecStaticCode? {
    var token = audit_token_t()
    var length = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0, let attributes = Self.attributes(token)
    else { return nil }
    var guest: SecCode?
    var code: SecStaticCode?
    guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &guest) == errSecSuccess, let guest,
      SecCodeCheckValidity(guest, SecCSFlags(), nil) == errSecSuccess,
      SecCodeCopyStaticCode(guest, SecCSFlags(), &code) == errSecSuccess
    else { return nil }
    return code
  }

  /// `{ kSecGuestAttributeAudit: token }`; the token is 32 bytes.
  private static func attributes(_ token: audit_token_t) -> CFDictionary? {
    let data = withUnsafeBytes(of: token) { CFDataCreate(nil, $0.bindMemory(to: UInt8.self).baseAddress, 32) }
    guard let data else { return nil }
    var keys: [UnsafeRawPointer?] = [unsafeBitCast(kSecGuestAttributeAudit, to: UnsafeRawPointer.self)]
    var values: [UnsafeRawPointer?] = [unsafeBitCast(data, to: UnsafeRawPointer.self)]
    var keyCallbacks = kCFTypeDictionaryKeyCallBacks
    var valueCallbacks = kCFTypeDictionaryValueCallBacks
    return CFDictionaryCreate(nil, &keys, &values, 1, &keyCallbacks, &valueCallbacks)
  }

  /// `kSecCSSigningInformation` of `code`.
  static func signingInformation(_ code: SecStaticCode) -> CFDictionary? {
    var information: CFDictionary?
    guard
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        == errSecSuccess
    else { return nil }
    return information
  }

  /// The value of `key` as `CFData`, when it is one (checked by type id: `as?` on CF types is unchecked).
  static func data(_ dictionary: CFDictionary, _ key: CFString) -> [UInt8]? {
    guard let value = CFDictionaryGetValue(dictionary, unsafeBitCast(key, to: UnsafeRawPointer.self)) else {
      return nil
    }
    let data = unsafeBitCast(value, to: CFData.self)
    guard CFGetTypeID(data) == CFDataGetTypeID(), let pointer = CFDataGetBytePtr(data) else { return nil }
    return Array(UnsafeBufferPointer(start: pointer, count: CFDataGetLength(data)))
  }

  /// `kSecCodeInfoFlags`: the signature's option flags.
  static func flags(_ dictionary: CFDictionary) -> SecCodeSignatureFlags {
    guard let value = CFDictionaryGetValue(dictionary, unsafeBitCast(kSecCodeInfoFlags, to: UnsafeRawPointer.self))
    else { return [] }
    let number = unsafeBitCast(value, to: CFNumber.self)
    var flags: UInt32 = 0
    guard CFGetTypeID(number) == CFNumberGetTypeID(), CFNumberGetValue(number, .sInt32Type, &flags) else { return [] }
    return SecCodeSignatureFlags(rawValue: flags)
  }
}
