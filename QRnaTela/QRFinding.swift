import Foundation

struct QRFinding: Identifiable, Equatable {
    let id: String = UUID().uuidString
    let content: String
    let date: Date = .now

    // Never launch custom schemes, automatic payments, executable URLs, or credentials.
    var url: URL? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return components.url
    }

    var host: String? { url?.host }
    var isPix: Bool {
        content.uppercased().hasPrefix("000201") && content.uppercased().contains("BR.GOV.BCB.PIX")
    }
}
