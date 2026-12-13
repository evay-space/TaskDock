import Foundation

@main
struct UURemoteConnectionMetricsSelfTest {
    static func main() {
        let good = UURemoteConnectionMetrics.parse(["EH机", "38 ms", "0.2% loss"])
        precondition(good.latencyMS == 38 && good.packetLossPercent == 0.2 && good.quality == .good)
        precondition(good.help.contains("38 ms"))

        let fair = UURemoteConnectionMetrics.parse(["网络延时", "当前", "61 ms", "丢包率：", "0.5%"])
        precondition(fair.latencyMS == 61 && fair.packetLossPercent == 0.5 && fair.quality == .fair)

        let poor = UURemoteConnectionMetrics.parse(["Average Latency: 55 ms", "Packet Loss: 3,1%"])
        precondition(poor.latencyMS == 55 && poor.packetLossPercent == 3.1 && poor.quality == .poor)

        precondition(UURemoteConnectionMetrics.parse(["Network Latency: 120ms"]).quality == .poor)
        precondition(UURemoteConnectionMetrics.parse(["丢包率: 1%"]).quality == .fair)
        precondition(UURemoteConnectionMetrics.parse(["带宽占用：12 Mbps", "帧率: 60 FPS", "帧延时: ", "17 ms"]).quality == .unknown)
        precondition(UURemoteConnectionMetrics.parse(["Network Latency: —", "Packet Loss: —"]).quality == .unknown)
        precondition(UURemoteConnectionMetrics.parse(["Network Latency: -30 ms", "Packet Loss: 1234%"]).quality == .unknown)
        let liveOverlay = """
        控制中心 00:46:44
        UDP relay
        1\u{2006}fps
        415.6\u{2006}Kbps
        36\u{2006}ms
        42\u{2006}ms\u{2006}frm.
        0.0%\u{2006}loss
        1080P\u{2006}auto
        """
        let live = UURemoteConnectionMetrics.parse([liveOverlay])
        precondition(live.latencyMS == 36 && live.packetLossPercent == 0 && live.quality == .good)
        precondition(UURemoteConnectionMetrics.parse(["42\u{2006}ms\u{2006}frm."]).quality == .unknown)
        print("UU_REMOTE_CONNECTION_METRICS_OK")
    }
}
