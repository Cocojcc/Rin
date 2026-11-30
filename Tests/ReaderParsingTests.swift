import XCTest
@testable import Rin

/// Rin reads the text a few system tools print. Their output can change with a macOS update, and
/// a change shows up only as figures quietly going missing, so these pin the formats Rin reads.
/// The samples follow real output (macOS 27), with names and addresses replaced.
final class ReaderParsingTests: XCTestCase {
    func testPSRows() {
        let rows = ProcessReader.parsePS("""
                1   0.0  29408
              346   0.4  74384
            98193  12.5 1048576
            not a row
            """)
        XCTAssertEqual(rows.map(\.0), [1, 346, 98193])
        XCTAssertEqual(rows[1].1, 0.4, accuracy: 1e-9)
        XCTAssertEqual(rows[2].2, 1_048_576 * 1024)
    }

    func testNettopTotals() {
        let totals = ProcessReader.parseNettop("""
            ,bytes_in,bytes_out,
            launchd.1,0,0,
            mDNSResponder.474,48447615,15357445,
            com.apple.WebKit.Networking.812,1200,300,
            2.1.332.78263,119552,5081287,
            no-pid,5,5,
            """)
        XCTAssertEqual(Set(totals.keys), [1, 474, 812, 78263])
        XCTAssertEqual(totals[474]?.0, 48_447_615)
        XCTAssertEqual(totals[474]?.1, 15_357_445)
        // A name with dots of its own: the pid is after the last one.
        XCTAssertEqual(totals[812]?.0, 1200)
        XCTAssertEqual(totals[78263]?.1, 5_081_287)
    }

    func testTopFootprints() {
        let held = FootprintProbe.parse("""
            Processes: 712 total, 3 running, 709 sleeping, 4210 threads
            2026/11/30 21:27:39
            Load Avg: 2.41, 2.62, 2.80
            Networks: packets: 95656810/115G in, 76110530/62G out.
            Disks: 55269636/1289G read, 253782817/5666G written.

            PID    MEM   #TH    CMPRS TIME    
            99895  29M   2      28M   00:00.71
            94052  6528K 1/1    0B    00:00.42
            92973  5104K 2      1280K 11:19:38
            400    942M+ 767/10 12M-  05:47.56
            """)
        XCTAssertEqual(Set(held.keys), [99895, 94052, 92973, 400])
        XCTAssertEqual(held[99895]?.memory, 29 * 1_048_576)
        XCTAssertEqual(held[99895]?.compressed, 28 * 1_048_576)
        XCTAssertEqual(held[94052]?.memory, 6528 * 1024)
        XCTAssertEqual(held[94052]?.threads, 1)
        XCTAssertEqual(held[94052]?.compressed, 0)
        XCTAssertEqual(held[92973]!.cpuTime, 11 * 3600 + 19 * 60 + 38, accuracy: 1e-6)
        XCTAssertEqual(held[94052]!.cpuTime, 0.42, accuracy: 1e-6)
        // Figures marked as rising or falling, and threads with how many are running.
        XCTAssertEqual(held[400]?.memory, 942 * 1_048_576)
        XCTAssertEqual(held[400]?.compressed, 12 * 1_048_576)
        XCTAssertEqual(held[400]?.threads, 767)
        XCTAssertEqual(held[400]!.cpuTime, 5 * 60 + 47.56, accuracy: 1e-6)
    }

    func testBluetoothProfiler() throws {
        let json = #"""
        {"SPBluetoothDataType":[{
          "controller_properties":{"controller_state":"attrib_on"},
          "device_connected":[
            {"Magic Keyboard":{"device_address":"AA-BB-CC-00-00-01","device_minorType":"Keyboard","device_vendorID":"0x004C"}},
            {"Magic Trackpad":{"device_address":"AA:BB:CC:00:00:02","device_minorType":"Magic Trackpad","device_batteryLevelMain":"55%"}}
          ],
          "device_not_connected":[
            {"Test AirPods Pro":{"device_address":"AA:BB:CC:00:00:03","device_minorType":"Headphones",
              "device_batteryLevelLeft":"100%","device_batteryLevelRight":"90%","device_batteryLevelCase":"72%"}},
            {"Living Room TV":{"device_address":"AA:BB:CC:00:00:04","device_rssi":"-51"}},
            {"No Address":{"device_rssi":"-42"}}
          ]
        }]}
        """#
        let listed = BluetoothReader.parseProfiler(Data(json.utf8))
        XCTAssertEqual(listed.connected.map(\.name), ["Magic Keyboard", "Magic Trackpad"])
        XCTAssertEqual(listed.connected[0].id, "aa:bb:cc:00:00:01")
        XCTAssertEqual(listed.connected[0].kind, .keyboard)
        XCTAssertNil(listed.connected[0].level)
        XCTAssertEqual(listed.connected[1].kind, .trackpad)
        XCTAssertEqual(listed.connected[1].level!, 0.55, accuracy: 1e-9)

        XCTAssertEqual(listed.notConnected.map(\.name), ["Test AirPods Pro", "Living Room TV"])
        let buds = listed.notConnected[0]
        XCTAssertEqual(buds.kind, .earbuds)
        XCTAssertFalse(buds.connected)
        XCTAssertEqual(buds.left!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(buds.right!, 0.9, accuracy: 1e-9)
        XCTAssertEqual(buds.caseLevel!, 0.72, accuracy: 1e-9)
        // Without a main battery, the lower bud stands for the pair.
        XCTAssertEqual(buds.level!, 0.9, accuracy: 1e-9)
        XCTAssertEqual(listed.notConnected[1].kind, .other)
    }

    func testBluetoothProfilerWithNothingUsable() {
        XCTAssertTrue(BluetoothReader.parseProfiler(Data()).connected.isEmpty)
        XCTAssertTrue(BluetoothReader.parseProfiler(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)).notConnected.isEmpty)
    }
}
