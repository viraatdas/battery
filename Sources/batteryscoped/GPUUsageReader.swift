import BatteryCore
import Darwin
import Foundation
import IOKit

/// Per-process GPU time, from the GPU driver's own client accounting.
///
/// Every process that opens the GPU gets a user client under the accelerator
/// in the IORegistry, carrying who created it (`IOUserClientCreator`, "pid N,
/// name") and its cumulative GPU time (`AppUsage[].accumulatedGPUTime`, ns).
/// This is what `ioreg -c AGXDeviceUserClient` prints, and none of it needs
/// root. Differencing two reads gives GPU milliseconds per second.
enum GPUUsageReader {

    struct Client: Equatable {
        var pid: Int32
        var name: String
        var gpuNanoseconds: UInt64
    }

    /// Cumulative GPU time per process, summed over all its clients.
    static func clients() -> [Int32: Client] {
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators
        ) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(accelerators) }

        var byPid: [Int32: Client] = [:]
        var accelerator = IOIteratorNext(accelerators)
        while accelerator != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                while child != 0 {
                    if let client = client(from: child) {
                        byPid[client.pid, default: Client(pid: client.pid, name: client.name, gpuNanoseconds: 0)]
                            .gpuNanoseconds += client.gpuNanoseconds
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(accelerator)
            accelerator = IOIteratorNext(accelerators)
        }
        return byPid
    }

    private static func client(from entry: io_registry_entry_t) -> Client? {
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any],
              let creator = properties["IOUserClientCreator"] as? String,
              let (pid, name) = parseCreator(creator)
        else { return nil }
        let usage = properties["AppUsage"] as? [[String: Any]] ?? []
        let nanoseconds = usage.reduce(UInt64(0)) { total, entry in
            total &+ ((entry["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0)
        }
        return Client(pid: pid, name: name, gpuNanoseconds: nanoseconds)
    }

    /// `"pid 403, WindowServer"` → (403, "WindowServer").
    static func parseCreator(_ text: String) -> (Int32, String)? {
        guard text.hasPrefix("pid ") else { return nil }
        let rest = text.dropFirst(4)
        guard let comma = rest.firstIndex(of: ","), let pid = Int32(rest[..<comma]), pid > 0 else { return nil }
        let name = rest[rest.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        return (pid, name.isEmpty ? "pid \(pid)" : name)
    }

    /// Turns two reads into GPU rows, credited to each process's launched app.
    ///
    /// A pid whose counter went backwards was reused by a new process and is
    /// skipped for this tick. Rows under 1 ms/s (0.1% of a GPU) are dropped —
    /// a window that redraws its cursor is not worth a row.
    static func samples(
        timestampMs: Int64,
        current: [Int32: Client],
        previous: [Int32: Client],
        elapsedSeconds: Double,
        processTable: [Int32: ProcessTableReader.Entry],
        path: (Int32) -> String? = executablePath
    ) -> [GPUSample] {
        guard elapsedSeconds > 0 else { return [] }
        var rows: [GPUSample] = []
        for (pid, client) in current {
            guard let before = previous[pid], client.gpuNanoseconds >= before.gpuNanoseconds else { continue }
            let msPerS = Double(client.gpuNanoseconds - before.gpuNanoseconds) / 1_000_000 / elapsedSeconds
            guard msPerS >= 1 else { continue }

            let appPid = launchedAncestor(of: pid, in: processTable)
            let appProcess = processTable[appPid]?.name ?? client.name
            let appPath = path(appPid)
            rows.append(GPUSample(
                timestampMs: timestampMs,
                pid: pid,
                name: client.name,
                appPid: appPid,
                appProcess: appProcess,
                appName: displayName(path: appPath, fallback: appProcess),
                appPath: appPath,
                gpuMsPerS: msPerS
            ))
        }
        return rows
    }

    /// The process just below launchd: the app a person started.
    static func launchedAncestor(of pid: Int32, in table: [Int32: ProcessTableReader.Entry]) -> Int32 {
        var current = pid
        for _ in 0..<24 {
            guard let parent = table[current]?.ppid, parent > 1, table[parent] != nil else { break }
            current = parent
        }
        return current
    }

    /// `/Applications/Google Chrome.app/…` → "Google Chrome".
    static func displayName(path: String?, fallback: String) -> String {
        guard let path else { return fallback }
        let parts = URL(fileURLWithPath: path).pathComponents
        if let bundle = parts.first(where: { $0.hasSuffix(".app") }) {
            return String(bundle.dropLast(4))
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }
}
