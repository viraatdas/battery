import AppKit
import BatteryCore
import Darwin

/// Quit, force-quit, or reveal the thing a ranking row names.
///
/// A row's pid is a fact about the moment it was sampled, up to a few minutes
/// ago. Before anything is signalled it is re-checked against the live process
/// table: still running, still the same executable, and owned by this user.
/// Then it is walked up to the process just below launchd — the app a person
/// launched — because quitting a renderer closes a tab, while quitting Arc is
/// what was asked for.
enum ProcessActions {

    struct Target: Equatable {
        var pid: Int32
        var displayName: String
        /// The `.app` bundle, or the executable when there is no bundle.
        var revealURL: URL?
        var isApplication: Bool
    }

    /// `nil` when the row cannot be acted on: not an application, no longer
    /// running, its pid now belongs to something else, or it is not ours.
    static func resolve(_ row: EnergyRanking.Row) -> Target? {
        guard row.kind == .application, let pid = row.pid, pid > 1,
              let path = executablePath(pid),
              matches(path: path, sampledName: row.processName)
        else { return nil }

        let root = launchedAncestor(of: pid)
        guard root != getpid(), owner(of: root) == getuid() else { return nil }

        let app = NSRunningApplication(processIdentifier: root)
        let rootPath = executablePath(root)
        let bundle = app?.bundleURL ?? rootPath.flatMap(outermostBundle)
        let name = app?.localizedName
            ?? bundle?.deletingPathExtension().lastPathComponent
            ?? rootPath.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? row.label
        return Target(
            pid: root,
            displayName: name,
            revealURL: bundle ?? rootPath.map(URL.init(fileURLWithPath:)),
            isApplication: app != nil
        )
    }

    /// Asks politely: the app gets to save and clean up, as from the Dock.
    @discardableResult
    static func quit(_ target: Target) -> Bool {
        if let app = NSRunningApplication(processIdentifier: target.pid) { return app.terminate() }
        return kill(target.pid, SIGTERM) == 0
    }

    @discardableResult
    static func forceQuit(_ target: Target) -> Bool {
        if let app = NSRunningApplication(processIdentifier: target.pid) { return app.forceTerminate() }
        return kill(target.pid, SIGKILL) == 0
    }

    static func reveal(_ target: Target) {
        guard let url = target.revealURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Live process table

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    private static func info(_ pid: Int32) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return info
    }

    private static func owner(of pid: Int32) -> uid_t? {
        info(pid)?.kp_eproc.e_ucred.cr_uid
    }

    /// The process just below launchd, or `pid` itself if it is already there.
    static func launchedAncestor(of pid: Int32) -> Int32 {
        var current = pid
        for _ in 0..<24 {
            guard let parent = info(current)?.kp_eproc.e_ppid, parent > 1 else { break }
            current = parent
        }
        return current
    }

    /// Guards against pid reuse. Sampled names may be argv[0] or the kernel's
    /// 16-character `p_comm`, so either side being a prefix of the other counts.
    static func matches(path: String, sampledName: String?) -> Bool {
        guard let sampledName, !sampledName.isEmpty else { return false }
        let live = URL(fileURLWithPath: path).lastPathComponent
        let sampled = URL(fileURLWithPath: sampledName).lastPathComponent
        return live.hasPrefix(sampled) || sampled.hasPrefix(live)
    }

    /// `/Applications/Arc.app/…/Browser Helper.app/…/Browser Helper` → Arc.app.
    static func outermostBundle(_ path: String) -> URL? {
        let parts = URL(fileURLWithPath: path).pathComponents
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])))
    }
}
