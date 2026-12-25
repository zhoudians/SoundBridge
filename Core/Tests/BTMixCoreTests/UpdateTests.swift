#if os(macOS)
import Foundation
import Security
import Testing
@testable import BTMixCore

private func release(_ tag: String, draft: Bool = false, pre: Bool = false) -> Data {
    try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": pre])
}

@Test func onlyNewerRegularReleasesAreOffered() throws {
    let u = try Update.newer(than: "1.0.0", in: release("v1.10.0"))
    #expect(u?.version == "1.10.0")
    #expect(u?.page.absoluteString == "https://github.com/zhoudians/SoundBridge/releases/tag/v1.10.0")
    #expect(try Update.newer(than: "1.9", in: release("v1.10.0")) != nil)
    #expect(try Update.newer(than: "1.10", in: release("v1.10.0")) == nil)
    #expect(try Update.newer(than: "2.0.0", in: release("v1.10.0")) == nil)
    #expect(try Update.newer(than: "1.0.0", in: release("v1.10.0", pre: true)) == nil)
    #expect(try Update.newer(than: "1.0.0", in: release("v1.10.0", draft: true)) == nil)
    #expect(try Update.newer(than: "1.0.0", in: release("nightly/../9")) == nil)
}

/// Installs from real disk images holding tiny signed apps.
@Test func installsOnlyWhatIsSignedAndNewer() throws {
    let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    func run(_ tool: String, _ a: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        try #require(p.terminationStatus == 0, "\(tool) \(a)")
    }
    func make(_ app: URL, _ version: String, id: String = "app.btmix.sender") throws {
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: app.path + "/Contents/MacOS/x")
        try (["CFBundleIdentifier": id, "CFBundleExecutable": "x", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version] as NSDictionary)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try run("/usr/bin/codesign", "--force", "-s", "-", app.path)
    }
    func image(_ name: String, _ version: String, id: String = "app.btmix.sender", tamper: Bool = false) throws -> URL {
        let folder = dir.appendingPathComponent(name), app = folder.appendingPathComponent("SoundBridge Sender.app"), dmg = dir.appendingPathComponent(name + ".dmg")
        try make(app, version, id: id)
        if tamper { try Data("x".utf8).write(to: app.appendingPathComponent("Contents/extra")) }
        try run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", folder.path, "-volname", name, dmg.path)
        return dmg
    }
    let app = dir.appendingPathComponent("Applications/My Sound.app")
    try make(app, "1.0.0")
    func installed() -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
    var requirement: SecRequirement?
    SecRequirementCreateWithString("identifier \"app.btmix.sender\"" as CFString, [], &requirement)
    func install(_ dmg: URL, _ version: String) throws -> URL {
        try UpdateInstaller.replace(app, from: dmg, requirement: requirement!, version: version, current: "1.0.0")
    }

    #expect(throws: UpdateInstaller.Failure.signature) { _ = try install(image("other", "1.1.0", id: "com.example.other"), "1.1.0") }
    #expect(throws: UpdateInstaller.Failure.signature) { _ = try install(image("tampered", "1.1.0", tamper: true), "1.1.0") }
    #expect(throws: UpdateInstaller.Failure.version) { _ = try install(image("old", "0.9.0"), "1.1.0") }
    try Data("no image".utf8).write(to: dir.appendingPathComponent("broken.dmg"))
    #expect(throws: UpdateInstaller.Failure.image) { _ = try install(dir.appendingPathComponent("broken.dmg"), "1.1.0") }
    #expect(installed() == "1.0.0")

    let leftover = try install(image("good", "1.1.0"), "1.1.0")
    #expect(installed() == "1.1.0")
    try run("/usr/bin/codesign", "--verify", "--strict", app.path)
    #expect(!fm.fileExists(atPath: leftover.path + "/image/SoundBridge Sender.app"))
    try fm.removeItem(at: leftover)
}
#endif
