import Foundation

/// The address of a Mat app as a person types it ("photo.example.com", "http://10.0.0.5:4830/"), made an absolute base address without a slash at the end.
public enum MatServer {
    /// Nil when the text is no address of a server (empty, another scheme, no host). Without a scheme it is https.
    public static func normalize(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(" ") else {
            return nil
        }

        if !value.contains("://") {
            value = "https://" + value
        }

        while value.hasSuffix("/") {
            value.removeLast()
        }

        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, url.query == nil, url.fragment == nil else {
            return nil
        }

        return url
    }

    /// The address as it is shown (without https://).
    public static func display(_ url: URL) -> String {
        let text = url.absoluteString
        return text.hasPrefix("https://") ? String(text.dropFirst("https://".count)) : text
    }
}
