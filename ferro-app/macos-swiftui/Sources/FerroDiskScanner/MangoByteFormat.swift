import Foundation

/// Decimal (base-1000) byte formatting matching MangoDisk's macOS `FormatUtils.bytes`
/// (`src/lib/utils/format.ts` & `src/lib/services/byte-size-service.ts`).
public enum MangoByteFormat {
    private static let units = ["B", "KB", "MB", "GB", "TB"]
    private static let base: Double = 1000.0

    public static func format(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let raw = Double(bytes)
        let index = min(Int(floor(log(raw) / log(base))), units.count - 1)
        let value = raw / pow(base, Double(index))
        let digits: Int
        if value >= 100.0 || index == 0 {
            digits = 0
        } else if value >= 10.0 {
            digits = 1
        } else {
            digits = 2
        }
        return String(format: "%.\(digits)f %@", value, units[index])
    }

    public static func decimalMegabytes(_ mb: Int) -> Int64 {
        Int64(max(0, mb)) * 1_000_000
    }
}
