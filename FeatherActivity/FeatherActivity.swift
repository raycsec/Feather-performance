import ActivityKit
import SwiftUI
import WidgetKit

@main
struct FeatherActivity: Widget {
	private func isStale(_ context: ActivityViewContext<FeatherTaskAttributes>) -> Bool {
		guard context.state.terminalSymbol == nil else { return false }
        let elapsed = context.state.isDisplayStale(at:Date())
        if #available(iOS 16.2, *) { return elapsed || context.isStale }
        // On 16.1 this only updates when WidgetKit actually renders again.
        return elapsed
	}

	var body: some WidgetConfiguration {
		ActivityConfiguration(for: FeatherTaskAttributes.self) { context in
			LockScreenTask(state: context.state, stale: isStale(context))
				.padding()
		} dynamicIsland: { context in
			let state = context.state
			let stale = isStale(context)
			return DynamicIsland {
				DynamicIslandExpandedRegion(.leading) {
					Label(state.operation.title, systemImage: state.operation.symbol)
						.font(.headline).lineLimit(1)
				}
				DynamicIslandExpandedRegion(.trailing) {
					TaskStatusValue(state: state, stale: stale)
				}
				DynamicIslandExpandedRegion(.bottom) {
					TaskDetails(state: state, stale: stale)
				}
			} compactLeading: {
				Image(systemName: state.operation.symbol)
					.accessibilityLabel(state.operation.title)
			} compactTrailing: {
				TaskStatusValue(state: state, stale: stale)
					.font(.caption2.weight(.semibold))
					.minimumScaleFactor(0.75)
			} minimal: {
				ZStack {
					if let symbol = state.terminalSymbol {
                        Image(systemName: symbol)
                    } else if let fraction = state.fraction, !stale {
						ZStack {
							Circle().stroke(Color.secondary, lineWidth: 2)
							Circle().trim(from: 0, to: CGFloat(fraction))
								.stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
								.rotationEffect(.degrees(-90))
							Image(systemName: state.operation.symbol).font(.system(size: 9))
						}
						.frame(width: 19, height: 19)
					} else {
						Image(systemName: stale ? "clock" : state.operation.symbol)
					}
				}
				.accessibilityElement(children: .ignore)
				.accessibilityLabel(state.heading)
				.accessibilityValue(state.terminalSymbol != nil ? state.heading : (stale ? TaskWords.text("Awaiting update") : (state.percent ?? TaskWords.text("In progress"))))
			}
		}
	}
}

private struct TaskStatusValue: View {
	let state: PublicTaskState
	let stale: Bool

	var body: some View {
		if let symbol = state.terminalSymbol {
            Image(systemName: symbol).accessibilityLabel(state.heading)
        } else if let percent = state.percent, !stale {
			Text(verbatim: percent).monospacedDigit().lineLimit(1)
		} else {
			Image(systemName: stale ? "clock" : "ellipsis")
				.accessibilityLabel(TaskWords.text(stale ? "Awaiting update" : "In progress"))
		}
	}
}

private struct TaskDetails: View {
	let state: PublicTaskState
	let stale: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			HStack {
				Text(verbatim: stale && state.terminalSymbol == nil ? TaskWords.text("Awaiting update") : state.heading)
				Spacer()
				if let count = state.additionalCountLabel {
					Text(verbatim: count).foregroundStyle(.secondary)
				}
			}
			.font(.subheadline)
			if !stale && state.terminalSymbol == nil {
				if let fraction = state.fraction {
					ProgressView(value: fraction)
						.progressViewStyle(.linear)
						.accessibilityHidden(true)
				} else {
					ProgressView().progressViewStyle(.linear)
						.accessibilityLabel(TaskWords.text("In progress"))
				}
				HStack {
					if let measurement = state.measurement { Text(verbatim: measurement) }
					Spacer(minLength: 4)
					if state.startedAt < Date.distantFuture {
						Label {
							Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
								.monospacedDigit()
						} icon: {
							Image(systemName: "clock")
						}
						.accessibilityLabel(Text(verbatim: TaskWords.text("Time elapsed")))
						.accessibilityValue(Text(state.startedAt, style: .timer))
					}
				}
				.font(.caption).foregroundStyle(.secondary)
				if let speed = state.sampleSpeed {
					Text(verbatim: TaskWords.format("Last sample: %@", [speed, state.sampleETA].compactMap { $0 }.joined(separator: " · ")))
						.font(.caption2).foregroundStyle(.secondary)
				}
			}
		}
	}
}

private struct LockScreenTask: View {
	let state: PublicTaskState
	let stale: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack {
				Label(state.operation.title, systemImage: state.operation.symbol)
				Spacer()
				TaskStatusValue(state: state, stale: stale)
			}
			.font(.headline)
			TaskDetails(state: state, stale: stale)
		}
		.accessibilityElement(children: .combine)
	}
}
