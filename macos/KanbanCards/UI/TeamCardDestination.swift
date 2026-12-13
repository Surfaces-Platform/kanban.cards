import SwiftUI

struct TeamCardDestination: View {
    @Environment(\.dismiss) private var dismiss
    let identity: CardWindowID

    var body: some View {
        CardWindowView(identity: identity, embedded: true, onClose: { dismiss() })
    }
}
