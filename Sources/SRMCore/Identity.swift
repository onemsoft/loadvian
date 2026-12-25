/// Product identity in one place (Loadvian, D-111, D-115).
public enum SRMIdentity {
    /// CLI executable name.
    public static let cliName = "loadvian"
    /// Product name (provisionally selected brand, D-111; not legally cleared, Q-038).
    public static let productName = "Loadvian"
    /// Public semantic version. 1.6.0 is in development and not accepted; 1.5.0 is accepted and only installed locally; v1.0.0, v1.3.0 and v1.4.0 are the published
    /// releases. A candidate carries the final version, so that an accepted artifact is published as it was built (D-418).
    /// Internal compatibility identifiers (protocol, JSON schema, bundle id, module names, store schema) are versioned
    /// separately.
    public static let version = "1.6.0"
    /// Version of every JSON document the CLI prints. Bump on breaking changes.
    public static let jsonSchemaVersion = 1
}
