import MatKit
import SwiftUI

/// A session – a STUB until the session lane fills `Session/` (rendering, input, key bar): the name of the connection and "Trennen".
struct SessionView: View {
    let session: SessionManager.Session
    let manager: SessionManager
    /// The iPhone: back to the library while the session keeps running.
    var onLibrary: (() -> Void)?

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: session.target.protocolKind.symbol)
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(MatTheme.gateText)
            Text(verbatim: session.target.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("sessionName")
            Group {
                if session.target.kind == .matgate {
                    Text("Session on Matgate")
                } else {
                    Text("Session")
                }
            }
            .foregroundStyle(.secondary)
            Button(role: .destructive) {
                manager.close(session.id)
            } label: {
                Label("Disconnect", systemImage: "xmark.circle")
                    .frame(minWidth: 160)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityIdentifier("disconnect")
            if let onLibrary {
                Button("To the library", action: onLibrary)
                    .accessibilityIdentifier("toLibrary")
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
