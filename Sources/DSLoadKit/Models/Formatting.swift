import Foundation

/// Mise en forme française des tailles, débits et durées (« 1,2 Go », « 3,4 Mo/s », « 2 min »).
public enum Formatting {
    public static func bytes(_ value: Int64) -> String {
        let units = ["o", "Ko", "Mo", "Go", "To"]
        var amount = Double(max(0, value))
        var index = 0
        while amount >= 1000, index < units.count - 1 {
            amount /= 1000
            index += 1
        }
        if index == 0 { return "\(Int(amount)) o" }
        let digits = amount < 10 ? 1 : 0
        return number(amount, fractionDigits: digits) + " " + units[index]
    }

    public static func speed(_ bytesPerSecond: Int64) -> String {
        bytes(bytesPerSecond) + "/s"
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(total, 1)) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", minutes % 60))" }
        return "\(hours / 24) j \(hours % 24) h"
    }

    public static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded(.down))) %"
    }

    private static func number(_ value: Double, fractionDigits: Int) -> String {
        let formatted = String(format: "%.\(fractionDigits)f", value)
        return formatted.replacingOccurrences(of: ".", with: ",")
    }
}
