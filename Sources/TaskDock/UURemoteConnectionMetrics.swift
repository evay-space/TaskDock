import Foundation

struct UURemoteConnectionMetrics: Equatable {
    enum Quality {
        case unknown, good, fair, poor
    }

    var latencyMS: Int?
    var packetLossPercent: Double?

    var quality: Quality {
        guard latencyMS != nil || packetLossPercent != nil else { return .unknown }
        if (latencyMS ?? 0) >= 120 || (packetLossPercent ?? 0) >= 3 { return .poor }
        if (latencyMS ?? 0) >= 60 || (packetLossPercent ?? 0) >= 1 { return .fair }
        return .good
    }

    var help: String {
        var readings: [String] = []
        if let latencyMS { readings.append("网络延时 \(latencyMS) ms") }
        if let loss = packetLossPercent {
            readings.append("丢包率 \(loss.formatted(.number.precision(.fractionLength(0...2))))%")
        }
        if readings.isEmpty { return "暂无网络数据。可在 UU 远程中打开“显示网络状态”。" }
        let status: String
        switch quality {
        case .good: status = "连接流畅"
        case .fair: status = "连接一般"
        case .poor: status = "连接较差"
        case .unknown: return readings.joined(separator: " · ")
        }
        return ([status] + readings).joined(separator: " · ")
    }

    private static let latencyLabels = #"网络延[时迟]|当前延[时迟]|\b(?:network\s+latency|current\s+latency|rtt)\b"#
    private static let averageLabels = #"平均延[时迟]|\baverage\s+latency\b"#
    private static let lossLabels = #"丢包率|\b(?:packet\s+loss|loss)\b"#

    static func parse(_ labels: [String]) -> Self {
        let lines = labels.flatMap { $0.components(separatedBy: .newlines) }.map { line in
            String(line.map { $0.isWhitespace ? " " : $0 })
        }
        let text = lines.joined(separator: "\n")
        let number = #"(?<![-−0-9.,])([0-9]{1,5}(?:[.,][0-9]+)?)(?![0-9.])"#
        let reading = number + #"[ \t]*(?:(?:ms|毫秒)(?![A-Za-z])|(?=\n|$))"#
        let padding = #"[\s:：=]*"#
        let current = #"(?:当前|\bcurrent\b)"#
        let standalone = lines.enumerated().compactMap { index, label -> Double? in
            if index > 0, lines[index - 1].range(of: #"帧延[时迟]|\bframe\s+latency\b|最高延[时迟]|\bmaximum\s+latency\b"#,
                                                  options: [.regularExpression, .caseInsensitive]) != nil { return nil }
            return value(in: label, matching: #"^\s*"# + number + #"[ \t]*(?:ms|毫秒)[ \t]*(?=$|[,，|/]|[0-9]+(?:[.,][0-9]+)?[ \t]*[%％])"#)
        }.first
        let latency = value(in: text, matching: "(?:\(latencyLabels)|\(current))\(padding)(?:\(current)\(padding))?\(reading)")
            ?? standalone
            ?? value(in: text, matching: "(?:\(averageLabels))\(padding)\(reading)")
        let lossNumber = #"(?<![-−0-9.,])([0-9]{1,3}(?:[.,][0-9]+)?)[ \t]*[%％]"#
        let loss = value(in: text, matching: "(?:\(lossLabels))\(padding)\(lossNumber)")
            ?? value(in: text, matching: "\(lossNumber)[ \t]*(?:\(lossLabels))")
        return Self(latencyMS: latency.flatMap { (0...10_000).contains($0) ? Int($0.rounded()) : nil },
            packetLossPercent: loss.flatMap { (0...100).contains($0) ? $0 : nil })
    }

    static func isMetricLabel(_ text: String) -> Bool {
        text.range(of: "(?:\(latencyLabels)|\(averageLabels)|\(lossLabels)|最高延[时迟]|frame latency|帧延[时迟]|帧率|带宽|bandwidth|\\b[0-9]+(?:[.,][0-9]+)?\\s*(?:ms|毫秒|fps|mbps))",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func value(in text: String, matching pattern: String) -> Double? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Double(text[range].replacingOccurrences(of: ",", with: "."))
    }
}
