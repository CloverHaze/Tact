import SwiftUI

struct TactMark: View {
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.268)
            .fill(Color(red: 0.105, green: 0.112, blue: 0.129))
            .frame(width: size, height: size)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color(red: 1, green: 0.337, blue: 0.115))
                    .frame(width: size * 0.134, height: size * 0.625)
                    .padding(.leading, size * 0.634)
            }
            .accessibilityHidden(true)
    }
}
