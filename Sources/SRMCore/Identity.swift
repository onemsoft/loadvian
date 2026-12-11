/// Product identity in one place (Loadvian, D-111, D-115).
public enum SRMIdentity {
    /// CLI executable name.
    public static let cliName = "loadvian"
    /// Product name (provisionally selected brand, D-111; not legally cleared, Q-038).
    public static let productName = "Loadvian"
    /// Public semantic version (M7-D: v1.1.0 release candidate, subject to Product Owner acceptance; v1.0.0
    /// is the published release). Internal compatibility identifiers (protocol, JSON schema, bundle id,
    /// module names) are versioned separately.
    public static let version = "1.1.0"
    /// Version of every JSON document the CLI prints. Bump on breaking changes.
    public static let jsonSchemaVersion = 1
}
