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

struct ArchiveReuseDetails:View {
	let facts:ArchiveReuseFacts
	var body:some View {
		VStack(alignment:.leading,spacing:3) {
			LabeledContent(issueText("Newly inflated bytes"),value:facts.inflated.formatted())
			if facts.members>0 {
				LabeledContent(issueText("Fully verified reused bytes"),value:facts.resumed.formatted())
				LabeledContent(issueText("Complete members restored"),value:facts.members.formatted())
			}
		}.font(.footnote).monospacedDigit()
	}
}
