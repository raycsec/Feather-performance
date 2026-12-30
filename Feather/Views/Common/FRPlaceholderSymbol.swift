import SwiftUI

/// System artwork only for a missing icon. Real user and brand artwork is not rewritten.
struct FRPlaceholderSymbol: View {
    var name: String = "square.dashed"
    var size: CGFloat = 56
    var body: some View {
        Image(systemName: name)
            .font(.system(size: size * 0.55, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .accessibilityHidden(true) // adjacent labels name the actual item
    }
}
