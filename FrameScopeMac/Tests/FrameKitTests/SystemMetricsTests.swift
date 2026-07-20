import Testing
import Foundation
@testable import FrameKit

@Test func parsesCombinedExtended() {
    let out = """
    PID=1234
    STAT=1234 (com.game) S 1 2 3 4 5 6 7 8 9 10 100 50 0 0 20 0 8 0
    AGG=cpu  100 0 200 5000 10 0 5 0 0 0
    CUR=302343
    VOL=4372000
    BTMP=357
    BLVL=90
    FRQ=422000:2246000:2
    FRQ=3052000:3052000:3
    GPUP=
    GPUB=
    GPUR=
    GPUF=396000000
    NET=Inter-|   Receive
    NET= face |bytes    packets
    NET=    lo: 999999 10 0 0 0 0 0 0 999999 10 0 0 0 0 0 0
    NET= wlan0: 1048576 100 0 0 0 0 0 0 524288 50 0 0 0 0 0 0
    NET= rmnet0: 2048 2 0 0 0 0 0 0 1024 1 0 0 0 0 0 0
    """
    let c = SystemMetrics.parseCombined(out)
    #expect(c.procJiffies == 150)
    #expect(c.battTempDeci == 357)
    #expect(c.battLevel == 90)
    #expect(c.freqs.count == 2)
    #expect(c.gpuBusyPct == nil)          // Tensor: no busy source
    #expect(c.gpuFreqHz == 396_000_000.0)
    // lo is excluded; wlan0 + rmnet0 summed
    #expect(c.netRx == 1_048_576 + 2048)
    #expect(c.netTx == 524_288 + 1024)
}

@Test func gpuPctVariants() {
    #expect(SystemMetrics.parsePct("57") == 57)
    #expect(SystemMetrics.parsePct("57 %") == 57)
    #expect(SystemMetrics.parsePct("57%") == 57)
    #expect(SystemMetrics.parsePct(" 57 %") == 57)
    #expect(SystemMetrics.parsePct("") == nil)
    // Adreno busy/total pair
    #expect(SystemMetrics.parseCombined("GPUR=250 1000").gpuBusyPct == 25)
    // power-collapsed GPU: "0 0" is a valid 0% reading
    #expect(SystemMetrics.parseCombined("GPUR=0 0").gpuBusyPct == 0)
}

@Test func netExcludesQualcommAggregators() {
    // rmnet_data0 (muxed) and rmnet_ipa0 (aggregator) carry the SAME bytes;
    // only the muxed side may be counted.
    let out = """
    NET= rmnet_data0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0
    NET= rmnet_ipa0: 1000 1 0 0 0 0 0 0 500 1 0 0 0 0 0 0
    """
    let c = SystemMetrics.parseCombined(out)
    #expect(c.netRx == 1000)
    #expect(c.netTx == 500)
}

@Test func weightedFreqMath() {
    // 2 cores @1000/2000 + 2 cores @3000/4000 -> cur 2000, max 3000
    let (cur, max) = SystemMetrics.weightedFreq([(1000, 2000, 2), (3000, 4000, 2)])!
    #expect(abs(cur - 2000) < 1e-9)
    #expect(abs(max - 3000) < 1e-9)
}

@Test func thermalPrefersTypeCPU() {
    let out = """
    \tTemperature{mValue=56.0, mType=-1, mName=thb_hda, mStatus=0}
    \tTemperature{mValue=51.0, mType=0, mName=LITTLE, mStatus=0}
    \tTemperature{mValue=48.0, mType=0, mName=BIG, mStatus=0}
    \tTemperature{mValue=-9485.0, mType=-1, mName=USB-MINUS-CHARGING, mStatus=0}
    """
    // max of the mType=0 sensors, not the hotter unrelated one
    #expect(SystemMetrics.parseThermal(out) == 51.0)
}

@Test func cpuPercentNeedsABaselineTick() {
    let st = CpuState()
    #expect(SystemMetrics.computeCPU(st, 100, 1000) == nil)   // first tick primes
    // 50 process jiffies out of 1000 total elapsed -> 5%
    #expect(SystemMetrics.computeCPU(st, 150, 2000) == 5.0)
}

@Test func netThroughputNeedsABaselineTick() {
    let st = CpuState()
    let first = SystemMetrics.computeNet(st, 1024, 512)
    #expect(first.0 == nil && first.1 == nil)
    Thread.sleep(forTimeInterval: 0.1)
    let second = SystemMetrics.computeNet(st, 1024 + 10_240, 512)
    // ~10 KB over ~0.1 s ≈ 100 KB/s; only the ballpark is asserted
    #expect((second.0 ?? 0) > 50 && (second.0 ?? 0) < 200)
    #expect(second.1 == 0)
}
