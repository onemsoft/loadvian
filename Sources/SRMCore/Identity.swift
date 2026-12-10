/// Product identity in one place (Loadvian, D-111, D-115).
public enum SRMIdentity {
    /// CLI executable name.
    public static let cliName = "loadvian"
    /// Product name (provisionally selected brand, D-111; not legally cleared, Q-038).
    public static let productName = "Loadvian"
    /// Semantic version of the developer harness.
    public static let version = "0.7.0-beta.dev+phase07"
    /// Version of every JSON document the CLI prints. Bump on breaking changes.
    public static let jsonSchemaVersion = 1
}
