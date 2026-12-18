import Foundation

/// Calls `onChange`, debounced 200 ms, when a file in `directory` is added, removed, renamed or written in place. While the directory is missing it watches the parent until it appears; when the directory is deleted or renamed it starts over.
@MainActor
final class ConfigWatcher {
    private let directory: URL
    private let onChange: @MainActor () -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?

    init(directory: URL, onChange: @escaping @MainActor () -> Void) {
        self.directory = directory
        self.onChange = onChange
        watch()
    }

    /// Opens a source on the directory (catches editors that save by rename) and on each file in it (catches writes in place), or on the parent while the directory is missing.
    private func watch() {
        sources.forEach { $0.cancel() }
        sources = []
        let manager = FileManager.default
        if manager.fileExists(atPath: directory.path) {
            add(directory.path, [.write, .delete, .rename])
            for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] {
                add(directory.appending(path: name).path, [.write, .extend, .delete, .rename])
            }
        } else {
            add(directory.deletingLastPathComponent().path, [.write])
        }
    }

    private func add(_ path: String, _ events: DispatchSource.FileSystemEvent) {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        sources.append(source)
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watch()
                self.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
}
