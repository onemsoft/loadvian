import LeaseKit

/// Compact fencing-token text shared by the CLI and other presentation layers (M4-A MCP server):
/// `namespace:instance:epoch:generation:device`. Not a secret on its own; the daemon accepts it only
/// together with the owning session.
public enum FenceText {
    public static func format(_ token: FencingToken) -> String { Phase04CLI.fenceString(token) }
    public static func parse(_ text: String) -> FencingToken? { Phase04CLI.parseFence(text) }
}
