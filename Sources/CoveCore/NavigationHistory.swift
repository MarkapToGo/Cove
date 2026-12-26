import Foundation

/// Back and forward, like a web browser.
public struct NavigationHistory: Sendable, Equatable {
    public private(set) var current: URL
    private var past: [URL] = []
    private var future: [URL] = []

    public init(_ start: URL) { current = start }

    public var canGoBack: Bool { !past.isEmpty }
    public var canGoForward: Bool { !future.isEmpty }

    /// Returns false if this is already the current folder.
    @discardableResult
    public mutating func visit(_ url: URL) -> Bool {
        guard url.standardizedFileURL != current.standardizedFileURL else { return false }
        past.append(current)
        future.removeAll()
        current = url
        return true
    }

    @discardableResult
    public mutating func goBack() -> Bool {
        guard let previous = past.popLast() else { return false }
        future.append(current)
        current = previous
        return true
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard let next = future.popLast() else { return false }
        past.append(current)
        current = next
        return true
    }
}
