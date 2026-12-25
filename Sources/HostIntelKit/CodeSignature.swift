import Foundation
import Security

/// Who signed a running program, as macOS checked it.
public struct CodeSigner: Sendable, Hashable {
    public var team: String
    public var identifier: String

    public init(team: String, identifier: String) {
        self.team = team
        self.identifier = identifier
    }
}

/// Reads the signature of running processes. Nil whenever it is not valid, not from an Apple-issued certificate, or the process
/// is another one by now. Answers are kept per process identity, because the open app list asks again and again.
public final class RunningCodeSigner: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [ProcessIdentity: CodeSigner?] = [:]
    private let probe = DarwinProcessProbe()

    public init() {}

    public func signer(of p: ProcessRecord) -> CodeSigner? {
        if let hit = lock.withLock({ known[p.identity] }) { return hit }
        let found = Self.read(p.identity.pid)
        // The number still belongs to the process that was asked about.
        guard case .record(let now) = probe.read(pid: p.identity.pid), now.identity == p.identity, now.executablePath == p.executablePath else { return nil }
        lock.withLock {
            if known.count > 500 { known = [:] }
            known[p.identity] = .some(found)
        }
        return found
    }

    static func read(_ pid: Int32) -> CodeSigner? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
        var rule: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &rule) == errSecSuccess, let rule,
              SecCodeCheckValidity(code, [], rule) == errSecSuccess else { return nil }
        var file: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [CFString: Any], let team = d[kSecCodeInfoTeamIdentifier] as? String, let id = d[kSecCodeInfoIdentifier] as? String else { return nil }
        return CodeSigner(team: team, identifier: id)
    }
}
