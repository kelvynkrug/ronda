import Foundation

public enum Format {
    private static let locale = Locale(identifier: "pt_BR")

    public static func size(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1000 ? gigabytes(bytes) + " GB" : "\(Int(mb.rounded())) MB"
    }

    /// Só o número, para quando a unidade aparece separada.
    public static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f", locale: locale, Double(bytes) / 1_073_741_824)
    }

    public static func elapsed(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start) / 60))
        if minutes < 1 { return "menos de 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 1440 { return "\(minutes / 60) h" }
        let hours = minutes % 1440 / 60
        return hours == 0 ? "\(minutes / 1440) d" : "\(minutes / 1440) d \(hours) h"
    }

    public static func count(_ n: Int, _ singular: String, _ plural: String) -> String { "\(n) \(n == 1 ? singular : plural)" }
}
