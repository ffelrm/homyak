public enum LoginMaintenanceExit {
    public static func code(succeeded: Bool, agentEnabled: Bool) -> Int32 {
        succeeded ? (agentEnabled ? 0 : 2) : 1
    }
}
