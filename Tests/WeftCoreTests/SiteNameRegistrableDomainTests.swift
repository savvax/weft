import Testing

@testable import WeftCore

/// Destination key: the registrable domain from the reduced public suffix snapshot.
@Suite struct SiteNameRegistrableDomainTests {
  @Test func suffixPlusOneLabel() {
    let cases: [(host: String, domain: String)] = [
      ("a.b.example.co.uk", "example.co.uk"),
      ("www.github.com", "github.com"),
      ("user.github.io", "user.github.io"),
      ("co.uk", "co.uk"),
      ("localhost", "localhost"),
      ("com", "com"),
      ("not-github.io", "not-github.io"),
      ("mail.co.uk", "mail.co.uk"),
      ("www.gov.uk", "www.gov.uk"),
      ("foo.bar.blogspot.com", "bar.blogspot.com"),
      ("shop.myshopify.com", "shop.myshopify.com"),
      ("x.y.pages.dev", "y.pages.dev"),
      ("a.b.c.example.com.au", "example.com.au"),
      ("bucket.s3.amazonaws.com.evil.com", "evil.com"),
    ]
    for (host, domain) in cases { #expect(SiteName.registrableDomain(host) == domain, "\(host)") }
  }

  @Test func longestSuffixWins() {
    #expect(SiteName.registrableDomain("user.project.github.io") == "project.github.io")
    #expect(SiteName.registrableDomain("a.b.co.uk") == "b.co.uk")
    #expect(SiteName.registrableDomain("www.example.com.ar") == "example.com.ar")
    #expect(SiteName.registrableDomain("bucket.s3.amazonaws.com") == "bucket.s3.amazonaws.com")
    #expect(SiteName.registrableDomain("deep.blob.core.windows.net") == "deep.blob.core.windows.net")
  }

  @Test func caseRootDotAndLiterals() {
    #expect(SiteName.registrableDomain("WWW.Example.CO.UK") == "example.co.uk")
    #expect(SiteName.registrableDomain("example.com.") == "example.com")
    #expect(SiteName.registrableDomain("1.2.3.4") == "1.2.3.4")
    #expect(SiteName.registrableDomain("::1") == "::1")
    #expect(SiteName.registrableDomain("") == "")
    #expect(SiteName.registrableDomain(".") == ".")
  }
}
