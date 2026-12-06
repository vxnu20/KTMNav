import Foundation
import os

/// Small in-app log so handshake / write problems can be read on the phone at the bike.
final class AppLog: ObservableObject {
    static let shared = AppLog()

    struct Line: Identifiable {
        let id = UUID()
        let date: Date
        let tag: String
        let text: String
    }

    @Published private(set) var lines: [Line] = []
    private let logger = Logger(subsystem: "KTMNav", category: "app")
    private let maxLines = 500

    static func log(_ tag: String, _ text: String) { shared.append(tag, text) }

    private func append(_ tag: String, _ text: String) {
        logger.log("[\(tag, privacy: .public)] \(text, privacy: .public)")
        let line = Line(date: Date(), tag: tag, text: text)
        let push = {
            self.lines.append(line)
            if self.lines.count > self.maxLines { self.lines.removeFirst(self.lines.count - self.maxLines) }
        }
        if Thread.isMainThread { push() } else { DispatchQueue.main.async(execute: push) }
    }

    func clear() { lines.removeAll() }

    func exportText() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return lines.map { "\(f.string(from: $0.date)) [\($0.tag)] \($0.text)" }.joined(separator: "\n")
    }
}
