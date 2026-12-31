/// In-memory evidence only. Never restore a grant from a prior process or from a Live Activity.
enum JobExecutionMode: Equatable { case requested, continued, scheduled, finite, foreground }
