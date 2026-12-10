/// Product identity in one place so the executable/product name stays replaceable (Q-001).
public enum SRMIdentity {
    /// Temporary developer-harness CLI name.
    public static let cliName = "srm"
    /// Working product name (not final branding).
    public static let productName = "Simulator Resource Manager"
    /// Semantic version of the developer harness.
    public static let version = "0.7.0-beta.dev+phase07"
    /// Version of every JSON document the CLI prints. Bump on breaking changes.
    public static let jsonSchemaVersion = 1
}
