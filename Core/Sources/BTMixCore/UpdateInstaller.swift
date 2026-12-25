#if os(macOS)
import Foundation
import Security

/// Replaces the running app with a newer release. The download is trusted only if it satisfies the running app's own
/// designated requirement: same identifier, signed by the same developer. Until the final swap the old app is untouched.
public enum UpdateInstaller {
    enum Failure: Error { case notReplaceable, download, image, signature, version }

    /// When this returns, the new version is in place and opens as soon as this process has quit.
    public static func install(_ u: Update, over app: URL, current: String) async throws {
        // Run straight from the disk image, or from a hidden read-only copy, there is nothing to replace.
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw Failure.notReplaceable }
        let requirement = try ownRequirement()
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (image, response) = try await session.download(from: u.image)
        defer { try? FileManager.default.removeItem(at: image) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
        let leftover = try replace(app, from: image, requirement: requirement, version: u.version, current: current)
        try relaunch(app, removing: leftover)
    }

    /// Returns the folder that now holds the old app; the caller removes it.
    static func replace(_ app: URL, from image: URL, requirement: SecRequirement, version: String, current: String) throws -> URL {
        let fm = FileManager.default
        // On the app's own volume, so the swap is only two renames.
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let mount = staging.appendingPathComponent("image"), new = staging.appendingPathComponent("new.app")
            guard run("/usr/bin/hdiutil", "attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path) else { throw Failure.image }
            do {
                defer { if !run("/usr/bin/hdiutil", "detach", mount.path) { _ = run("/usr/bin/hdiutil", "detach", mount.path, "-force") } }
                try fm.copyItem(at: mount.appendingPathComponent("SoundBridge Sender.app"), to: new)
            }
            // Check the copy, which nobody else can swap any more, not the image.
            var code: SecStaticCode?
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw Failure.signature }
            // An old release, though properly signed, must not pass for a new one.
            let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
            guard let v = info?["CFBundleShortVersionString"] as? String, v == version, Update.isNewer(v, than: current) else { throw Failure.version }
            let old = staging.appendingPathComponent("old.app")
            try fm.moveItem(at: app, to: old)
            do { try fm.moveItem(at: new, to: app) } catch { try? fm.moveItem(at: old, to: app); throw error }
            return staging
        } catch {
            // Never delete the only copy of the app.
            if fm.fileExists(atPath: app.path) { try? fm.removeItem(at: staging) }
            throw error
        }
    }

    private static func ownRequirement() throws -> SecRequirement {
        var me: SecCode?, onDisk: SecStaticCode?, r: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopyDesignatedRequirement(onDisk, [], &r) == errSecSuccess, let r else { throw Failure.signature }
        return r
    }

    /// Waits for this process to quit (at most 30 s), then opens the new app and removes the old one.
    private static func relaunch(_ app: URL, removing leftover: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done; /usr/bin/open \"$2\"; rm -rf \"$3\"",
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path, leftover.path]
        try p.run()
    }

    private static func run(_ tool: String, _ arguments: String...) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
#endif
