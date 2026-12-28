import Darwin
import Dispatch
import Foundation

/// Lightweight, zero-idle-CPU directory watcher backed by macOS `kqueue`
/// (`O_EVTONLY` + `DispatchSourceFileSystemObject`) with built-in debounce
/// and guaranteed file descriptor cleanup.
public final class DirectoryChangeMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var source: (any DispatchSourceFileSystemObject)?
    private var debounceWorkItem: DispatchWorkItem?
    private var monitoredPath: String?
    private var generation: UInt64 = 0

    public init(label: String = "com.harder.sing-box-menubar.directory-monitor") {
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    public var currentDirectoryPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return monitoredPath
    }

    /// Starts watching `directoryPath` for filesystem mutations and invokes `onChange` after
    /// `debounceSeconds` of quiet time. Replaces any active watch. Returns `false` if the
    /// directory does not exist or cannot be opened with `O_EVTONLY`.
    @discardableResult
    public func start(
        directoryPath: String,
        debounceSeconds: TimeInterval = 2.0,
        onChange: @escaping @Sendable () -> Void
    ) -> Bool {
        stop()

        let expandedPath = (directoryPath as NSString).expandingTildeInPath
        let fd = Darwin.open(expandedPath, O_EVTONLY)
        guard fd >= 0 else {
            return false
        }

        let delay = max(0.0, debounceSeconds)
        let newSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )

        lock.lock()
        generation &+= 1
        let activeGeneration = generation
        source = newSource
        monitoredPath = expandedPath
        lock.unlock()

        newSource.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleDebouncedCallback(
                expectedGeneration: activeGeneration,
                delay: delay,
                onChange: onChange
            )
        }

        // Capture only `fd` so cancelHandler always closes the descriptor even after deinit.
        newSource.setCancelHandler {
            Darwin.close(fd)
        }

        newSource.resume()
        return true
    }

    public func stop() {
        lock.lock()
        generation &+= 1
        let oldWorkItem = debounceWorkItem
        let oldSource = source
        debounceWorkItem = nil
        source = nil
        monitoredPath = nil
        lock.unlock()

        oldWorkItem?.cancel()
        oldSource?.cancel()
    }

    private func scheduleDebouncedCallback(
        expectedGeneration: UInt64,
        delay: TimeInterval,
        onChange: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        guard generation == expectedGeneration else {
            lock.unlock()
            return
        }
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillValid = (self.generation == expectedGeneration)
            if stillValid {
                self.debounceWorkItem = nil
            }
            self.lock.unlock()
            guard stillValid else { return }
            onChange()
        }
        debounceWorkItem = workItem
        lock.unlock()

        if delay <= 0 {
            queue.async(execute: workItem)
        } else {
            queue.asyncAfter(deadline: .now() + delay, execute: workItem)
        }
    }
}
