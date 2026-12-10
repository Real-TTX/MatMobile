import SwiftUI

/// The head of the settings of every app of the family, as the head of the menu of the PWAs: the app's logo (its icon, rounded like iOS) and its name,
/// small below the version. Never a server, an address or an account: the head is on every screenshot a person shares. Put it as the first section of the settings; the texts come from
/// the app (MatKit has no localisation).
public struct MatAppHeader: View {
    let logo: Image
    let name: String
    let lines: [String]

    public init(logo: Image, name: String, lines: [String] = []) {
        self.logo = logo
        self.name = name
        self.lines = lines
    }

    public var body: some View {
        HStack(spacing: 14) {
            logo
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 60, height: 60)
                // the corner of an icon of iOS: 22.37 % of its side, continuous
                .clipShape(RoundedRectangle(cornerRadius: 60 * 0.2237, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 60 * 0.2237, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(lines.indices, id: \.self) { index in
                    Text(verbatim: lines[index])
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("appHeader")
    }
}
