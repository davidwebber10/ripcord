import Foundation

/// Decide once, before taking any action. A cold start already gives us a fresh session.
public enum LaunchAction: Sendable {
    case open, reuse, restart

    public static func resolve(instances: Int, fresh: Bool, textMode: Bool) throws -> LaunchAction {
        guard instances == 0 || instances == 1 else {
            throw Failure(409, "multiple_instances", "More than one Skydive is running. Leave just one instance open.")
        }
        if instances == 1 && !fresh { return .reuse }
        guard textMode else {
            throw Failure(409, "text_mode_required", "Open Skydive once in text mode before asking Ripcord to launch it.")
        }
        return instances == 0 ? .open : .restart
    }
}
