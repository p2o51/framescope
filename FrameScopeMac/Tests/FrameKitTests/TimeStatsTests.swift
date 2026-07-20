import Testing
import Foundation
@testable import FrameKit

/// The same fixture the Rust parser tests use, so both ports are pinned to
/// identical expected numbers.
let sampleDump = """
SurfaceFlinger TimeStats:
Legacy stats are as follows:
totalFrames = 366
missedFrames = 90
presentToPresent histogram is as below:
0ms=1 16ms=200 17ms=100 33ms=40 84ms=3 125ms=2 300ms=1

Global aggregated jank payload (Timeline stats):
totalTimelineFrames = 369
jankyFrames = 245
sfLongCpuJankyFrames = 52

displayRefreshRate = 60 fps
renderRate = 60 fps
uid = 10235
layerName = SurfaceView[com.example.game/com.example.game.Main]@0(BLAST)#1
packageName =
gameMode = Unsupported
totalFrames = 300
droppedFrames = 5
Jank payload for this layer:
totalTimelineFrames = 300
jankyFrames = 60
sfLongCpuJankyFrames = 10
averageFPS = 58.5
present2present histogram is as below:
0ms=0 16ms=250 17ms=30 33ms=15 84ms=3 125ms=1 300ms=1
latch2present histogram is as below:
0ms=0 16ms=1

"""

@Test func parsesLayerAndPackage() {
    let p = TimeStats.parse(sampleDump)
    #expect(p.globalTimelineTotal == 369)
    #expect(p.globalJankyFrames == 245)
    #expect(p.layers.count == 1)
    let l = p.layers[0]
    #expect(l.packageName == "com.example.game")
    #expect(l.totalFrames == 300)
    #expect(l.droppedFrames == 5)
    #expect(l.timelineTotal == 300)
    #expect(l.jankyFrames == 60)
    #expect(abs(l.averageFPS - 58.5) < 1e-6)
    // present2present total = 250+30+15+3+1+1 = 300
    #expect(l.present2present.total == 300)
    // refresh/render rates from the group header above layerName
    #expect(l.displayRefreshHz == 60.0)
    #expect(l.renderHz == 60.0)
}

@Test func computesMetrics() {
    let p = TimeStats.parse(sampleDump)
    let m = TimeStats.metrics(from: p.layers[0])
    // jank: buckets >=84ms -> 3+1+1 = 5; big-jank >=125 -> 1+1 = 2
    #expect(m.jankCount == 5)
    #expect(m.bigJankCount == 2)
    #expect(m.jankyPct > 19.9 && m.jankyPct < 20.1)   // 60/300
    #expect(m.fpsP99 > 0 && m.fpsP99 <= m.fpsP90)
    // median bucket is 16ms -> 62.5 fps, and P50 >= P90 >= P99
    #expect(abs(m.fpsP50 - 62.5) < 1e-6)
    #expect(m.fpsP50 >= m.fpsP90 && m.fpsP90 >= m.fpsP99)
    #expect(m.displayRefreshHz == 60.0)
}

@Test func selectsGameLayerByPackage() {
    let p = TimeStats.parse(sampleDump)
    let l = TimeStats.selectLayer(p, package: "com.example.game", mode: .auto)
    #expect(l?.layerName.contains("SurfaceView") == true)
}

@Test func globalModeUsesTheDisplayHistogram() {
    let p = TimeStats.parse(sampleDump)
    let m = TimeStats.metricsFromGlobal(p)
    #expect(m != nil)
    // presentToPresent total = 1+200+100+40+3+2+1 = 347
    #expect(m?.totalFrames == 347)
    #expect(m?.timelineTotal == 369)
    #expect(m?.jankyFrames == 245)
}

@Test func packageFromLayerNameVariants() {
    #expect(TimeStats.packageFromLayer(
        "SurfaceView[com.example.game/com.example.game.Main]@0(BLAST)#1") == "com.example.game")
    #expect(TimeStats.packageFromLayer("VRI-com.pkg.app/com.pkg.app.Main#455") == "com.pkg.app")
}

@Test func percentileWalksTheCumulativeDistribution() {
    let h = Histogram(buckets: [
        HistBucket(ms: 0, count: 0),
        HistBucket(ms: 16, count: 90),
        HistBucket(ms: 33, count: 10),
    ])
    #expect(h.total == 100)
    #expect(h.percentileMs(0.50) == 16)
    #expect(h.percentileMs(0.90) == 16)
    #expect(h.percentileMs(0.99) == 33)
    // an empty bucket lower bound of 0 ms still reports as 1 ms, never 0
    #expect(Histogram(buckets: [HistBucket(ms: 0, count: 5)]).percentileMs(0.5) == 1)
}
