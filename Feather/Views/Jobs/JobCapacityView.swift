import SwiftUI
struct JobCapacityView:View {
    @ObservedObject private var center=JobCenter.shared
    var body:some View {
        let s=center.capacity
        if s.queued+s.activeIO+s.activeNetwork+s.activeDevice>0 {
            DisclosureGroup(issueText("Processing capacity")) {
                LabeledContent(issueText("Local processing"),value:"\(s.activeIO) / \(s.ioLimit)")
                LabeledContent(issueText("Signing (included above)"),value:"\(s.activeSign) / 1")
                LabeledContent(issueText("App-managed network"),value:"\(s.activeNetwork) / \(s.networkLimit)")
                LabeledContent(issueText("Final device operation"),value:"\(s.activeDevice) / 1")
                LabeledContent(issueText("Waiting for capacity"),value:String(s.queued))
                Text(verbatim:issueText("capacity."+s.policy.rawValue)).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
