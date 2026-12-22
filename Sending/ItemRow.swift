import SwiftUI

/// An item, with how much of it has been sent or why it wasn't.
struct ItemRow: View {
    let item: ItemSender.Item

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                switch item.state {
                case .sending(let fraction):
                    ProgressView(value: fraction)
                case .failed(let message):
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                case .waiting, .sent:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
            if item.state == .sent {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Sent")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
