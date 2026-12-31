// A connection ceiling for independent tasks, not an active-job grant. HTTP/2+
// multiplexing and the actual scheduling of a background session remain OS-owned.
enum DownloadSessionBudget {
    static func http1Ceiling(configured: Int, roomy: Bool, cores: Int) -> Int {
        min(configured, roomy && cores >= 4 ? 4 : 2)
    }
}
