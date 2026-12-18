import Foundation

/// Saves the layout doc one write at a time. Edits are recorded in the order they were applied; on a version conflict it re-reads the doc, replays the unsaved edits onto it, hands the result to `onReload` and retries.
@MainActor
public final class LayoutSaver {
    public var onReload: ((Layout) -> Void)?
    public var onProblem: ((String) -> Void)?
    /// Called after each successful write.
    public var onSaved: (() -> Void)?
    private let api: HcAPI
    private let name: String
    private var base = Layout()
    private var version: UInt64 = 0
    private var unsaved: [LayoutEdit] = []
    private var saving: Task<Void, Never>?

    public init(api: HcAPI, name: String) {
        self.api = api
        self.name = name
    }

    /// Reads the doc; never written gives an empty layout.
    public func load() async throws -> Layout {
        let (value, version) = try await api.docGet(name)
        base = try value?.decode(Layout.self) ?? Layout()
        self.version = version
        unsaved = []
        return base
    }

    /// Queues `edit` for saving. A failed save keeps its edits; the next `record` tries them again.
    public func record(_ edit: LayoutEdit) {
        unsaved.append(edit)
        if saving == nil {
            saving = Task { await save() }
        }
    }

    public func waitUntilIdle() async {
        while let saving { await saving.value }
    }

    private var current: Layout {
        unsaved.reduce(into: base) { $0.apply($1) }
    }

    private func save() async {
        defer { saving = nil }
        var conflicts = 0
        while !unsaved.isEmpty {
            let sending = unsaved.count
            let layout = current
            do {
                version = try await api.docSet(name, try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(layout)), version: version)
                base = layout
                unsaved.removeFirst(sending)
                conflicts = 0
                onSaved?()
            } catch let error as HcError where error.kind == "conflict" {
                conflicts += 1
                guard conflicts < 3 else {
                    onProblem?("The layout could not be saved: it changed elsewhere 3 times in a row.")
                    return
                }
                do {
                    let (value, version) = try await api.docGet(name)
                    base = try value?.decode(Layout.self) ?? Layout()
                    self.version = version
                    onReload?(current)
                } catch {
                    onProblem?("The layout could not be re-read: \(error)")
                    return
                }
            } catch {
                onProblem?("The layout could not be saved: \(error)")
                return
            }
        }
    }
}
