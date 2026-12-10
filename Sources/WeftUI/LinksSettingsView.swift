import SwiftUI
import WeftCore

/// "Links": one block per link of the snapshot - role, manual capacity, quota, the duplicate switch.
struct LinksSettingsView: View {
  let model: AppModel

  var body: some View {
    let links = model.snapshot.links
    Form {
      if links.isEmpty { Text(localized("links.none")).foregroundStyle(.secondary) }
      ForEach(links, id: \.name) { link in
        // The model creates the draft in `apply`, so it exists by the time the link is shown.
        if let draft = model.linkDrafts[link.name] {
          LinkSettingsRow(link: link, draft: draft, model: model)
        }
      }
    }
    .formStyle(.grouped)
  }
}
