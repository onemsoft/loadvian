/// Product identity in one place (Loadvian, D-111, D-115).
public enum SRMIdentity {
    /// CLI executable name.
    public static let cliName = "loadvian"
    /// Product name (provisionally selected brand, D-111; not legally cleared, Q-038).
    public static let productName = "Loadvian"
    /// Public semantic version. 1.4.0 is in development and not accepted; v1.0.0 and v1.3.0 are the published releases.
    /// Internal compatibility identifiers (protocol, JSON schema, bundle id, module names, store schema) are versioned
    /// separately.
    public static let version = "1.4.0"
    /// Version of every JSON document the CLI prints. Bump on breaking changes.
    public static let jsonSchemaVersion = 1
}
