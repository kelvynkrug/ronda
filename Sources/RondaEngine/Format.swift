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

    /// Fatia da CPU inteira. Abaixo de 1% o número exato não diz nada.
    public static func percent(_ value: Double) -> String { value > 0 && value < 1 ? "<1%" : "\(Int(value.rounded()))%" }

    /// Espaço em disco na mesma conta do Finder, em que 1 GB são mil MB.
    static func diskSize(_ bytes: UInt64) -> String { bytes >= 1_000_000_000_000 ? String(format: "%.1f TB", locale: locale, Double(bytes) / 1e12) : "\(Int((Double(bytes) / 1e9).rounded())) GB" }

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
