import Foundation

/// Bounded text log for the optional debug terminal. Off by default and a no-op until enabled.
public final class DebugLog: @unchecked Sendable {
    public static let shared = DebugLog()

    private let lock = NSLock()
    private var enabled = false
    private var lines: [String] = []
    private let limit = 700
    private let started = Date()

    private init() {}

    public static var isEnabled: Bool { shared.enabled }

    public func setEnabled(_ on: Bool) {
        lock.lock()
        enabled = on
        lock.unlock()
        if on {
            append("debug terminal on")
        }
    }

    public static func event(_ message: String) {
        shared.append(message)
    }

    public func append(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        lines.append(String(format: "[%d.%03d] %@", ms / 1000, ms % 1000, message))
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
    }

    public func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    public func clear() {
        lock.lock()
        lines.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}
