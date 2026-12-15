import SwiftUI

extension View {
    func cardStyle() -> some View {
        background(Color(.secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
