import XCTest
@testable import Rin

/// Saved settings must keep reading after an update: a decode that fails resets every setting.
final class PreferencesDecodingTests: XCTestCase {
    /// Settings as Rin 0.6.7 saved them, with a few changed from their defaults. Don't update this
    /// when Preferences changes; add a newer one beside it, so old saves stay covered.
    private static let saved067 = #"""
{"alerts":{"batteryOn":false,"batteryPercent":20,"bluetoothDisconnectOn":false,"bluetoothLowOn":true,"colorMenubar":true,"cpuMinutes":1,"cpuOn":true,"cpuThreshold":80,"diskFreeGB":20,"diskOn":true,"enabled":true,"gpuMinutes":1,"gpuOn":false,"gpuThreshold":90,"memoryLevel":4,"memoryOn":true,"networkOn":true,"publicIPInterval":3,"publicIPOn":true,"sound":false,"style":"banner","tempOn":false,"tempThreshold":95},"battery":{"refresh":10,"showCycles":true,"showHealth":true,"showPower":true,"showTemperature":true,"timeFormat":"clock","visible":true},"bluetooth":{"lowLevel":0.2,"refresh":60,"showBuds":true,"showDisconnected":true,"showHistory":false,"visible":true},"cpu":{"processCount":5,"processRefresh":3,"refresh":2,"showCores":true,"showLoad":true,"showProcesses":true,"splitCoreKinds":true,"visible":true},"disk":{"content":"free","refresh":1,"showAllDisks":true,"showGraph":true,"showHealth":true,"showProcesses":false,"visible":true,"volume":""},"general":{"appearance":"dark","autoCheckUpdates":true,"disabledModules":["gpu"],"language":"system","onboarded":true,"slowOnBattery":true,"temperatureUnit":"fahrenheit","widgetsMigrated":true,"widgetsSplit":true},"gpu":{"processCount":4,"refresh":1,"showFrequency":true,"showMemory":true,"showProcesses":true,"showTempPower":true,"showVideo":true,"valueType":"utilization","visible":true},"memory":{"processCount":5,"processRefresh":3,"refresh":1,"showComposition":true,"showPressure":true,"showProcesses":true,"showSwap":true,"valueType":"percent","visible":true},"menubar":{"colorOnHighLoad":true,"combinedIcon":"avatar","combinedIconOnly":false,"combinedRunner":"builtin.girl","combinedSleep":true,"combinedStatus":true,"combinedTop":true,"combinedTopByMemory":false,"displayMode":"combined","iconColor":"mono","moduleSpacing":6,"notchAlertDismissed":false,"order":["cpu","gpu","memory","network","disk","battery","bluetooth","sensors"],"typeface":"monospaced"},"network":{"graphSeconds":60,"interface":"","refresh":1,"showLatency":true,"showProcesses":true,"showPublicIP":true,"speedUnit":"bits","visible":true},"sensors":{"refresh":2,"sensor":"cpuAverage","showAllTemps":true,"showFans":true,"showPower":true,"showThermal":true,"visible":true},"sleep":{"keepDisplay":false,"offWhenLow":true},"widgetState":{"disk":{"enabled":["icon","value"],"merged":true,"options":{}},"gpu":{"enabled":["line","value"],"merged":true,"options":{}},"network":{"enabled":["icon","speed"],"gap":5,"merged":true,"options":{"speed":{"align":"center","boxed":true,"color":"mono","colorWhenLow":true,"details":"percentAndTime","deviceIDs":[],"fanValue":"rpm","firstColor":"green","firstOnTop":true,"fixedWidth":false,"freeOnTop":false,"glyph":"arrows","glyphAfter":true,"glyphGap":2,"graphContent":"total","hidePercentWhenFull":false,"hideWhenFine":false,"icon":0,"labelText":"","layout":"twoLine","monochrome":false,"monospaced":true,"numberAlign":"trailing","numberFixed":false,"points":60,"runner":"builtin.girl","secondColor":"orange","showBolt":true,"showIcon":true,"showLabel":false,"showPercent":true,"showSymbol":true,"showTime":false,"showUnit":true,"showValue":true,"unitStyle":"perSecond"}}}}}
"""#

    private func object(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func testSettingsSavedBy067StillRead() throws {
        let p = try XCTUnwrap(SettingsStore.decode(Data(Self.saved067.utf8)))
        XCTAssertEqual(p.general.appearance, .dark)
        XCTAssertEqual(p.general.temperatureUnit, .fahrenheit)
        XCTAssertEqual(p.general.disabledModules, [.gpu])
        XCTAssertTrue(p.general.widgetsSplit)
        XCTAssertEqual(p.cpu.refresh, 2)
        XCTAssertEqual(p.network.speedUnit, .bits)
        XCTAssertTrue(p.network.showPublicIP)
        XCTAssertEqual(p.menubar.displayMode, .combined)
        XCTAssertEqual(p.menubar.moduleSpacing, 6)
        XCTAssertEqual(p.menubar.typeface, .monospaced)
        XCTAssertEqual(p.alerts.cpuThreshold, 80)
        XCTAssertTrue(p.alerts.publicIPOn)
        XCTAssertEqual(p.alerts.publicIPInterval, 3)
        let network = try XCTUnwrap(p.widgetState[Module.network.rawValue])
        XCTAssertEqual(network.enabled, [.icon, .speed])
        XCTAssertEqual(network.gap, 5)
        XCTAssertEqual(network.options[WidgetKind.speed.rawValue]?.glyphAfter, true)
        XCTAssertEqual(network.options[WidgetKind.speed.rawValue]?.firstColor, .green)
        XCTAssertEqual(p.widgetState[Module.disk.rawValue]?.enabled, [.icon, .value])
    }

    func testMissingFieldsTakeTheirDefaults() throws {
        let p = try XCTUnwrap(SettingsStore.decode(Data(#"{"general":{"appearance":"light"},"cpu":{"refresh":3}}"#.utf8)))
        let defaults = Preferences()
        XCTAssertEqual(p.general.appearance, .light)
        XCTAssertEqual(p.general.temperatureUnit, defaults.general.temperatureUnit)
        XCTAssertEqual(p.cpu.refresh, 3)
        XCTAssertEqual(p.cpu.processCount, defaults.cpu.processCount)
        XCTAssertEqual(p.menubar, defaults.menubar)
    }

    func testUnknownKeysAreIgnored() throws {
        var saved = try object(Self.saved067)
        saved["fromANewerVersion"] = ["anything": 1]
        var cpu = try XCTUnwrap(saved["cpu"] as? [String: Any])
        cpu["aNewerField"] = true
        saved["cpu"] = cpu
        let p = try XCTUnwrap(SettingsStore.decode(data(saved)))
        XCTAssertEqual(p.cpu.refresh, 2)
    }

    /// A choice since removed (or written by a newer Rin) loses only itself, not every setting.
    func testAValueNoLongerReadOnlyResetsItself() throws {
        var saved = try object(Self.saved067)
        var general = try XCTUnwrap(saved["general"] as? [String: Any])
        general["appearance"] = "sepia"
        saved["general"] = general
        var widgets = try XCTUnwrap(saved["widgetState"] as? [String: Any])
        var network = try XCTUnwrap(widgets["network"] as? [String: Any])
        network["enabled"] = ["icon", "hologram"]
        widgets["network"] = network
        saved["widgetState"] = widgets

        let p = try XCTUnwrap(SettingsStore.decode(data(saved)))
        XCTAssertEqual(p.general.appearance, Preferences().general.appearance)
        XCTAssertEqual(p.general.temperatureUnit, .fahrenheit)
        XCTAssertEqual(p.general.disabledModules, [.gpu])
        XCTAssertEqual(p.cpu.refresh, 2)
        XCTAssertEqual(p.menubar.moduleSpacing, 6)
        XCTAssertNil(p.widgetState[Module.network.rawValue])
        XCTAssertEqual(p.widgetState[Module.disk.rawValue]?.enabled, [.icon, .value])
    }

    func testSpacingSavedBeforeTheRename() throws {
        let p = try XCTUnwrap(SettingsStore.decode(Data(#"{"menubar":{"humSpacing":4}}"#.utf8)))
        XCTAssertEqual(p.menubar.moduleSpacing, 4)
        let both = try XCTUnwrap(SettingsStore.decode(Data(#"{"menubar":{"humSpacing":4,"moduleSpacing":7}}"#.utf8)))
        XCTAssertEqual(both.menubar.moduleSpacing, 7)
    }

    func testThreeBarLogoBecomesHerAvatar() throws {
        let json = #"{"menubar":{"combinedIcon":"mark","combinedRunner":"\#(RunnerLibrary.equalizerID)"}}"#
        let p = try XCTUnwrap(SettingsStore.decode(Data(json.utf8)))
        XCTAssertEqual(p.menubar.combinedIcon, .avatar)
        XCTAssertEqual(p.menubar.combinedRunner, RunnerLibrary.defaultID)
    }

    func testCompoundWidgetsSplitIntoPieces() {
        var p = Preferences()
        var cpuLabel = WidgetOptions()
        cpuLabel.showValue = true
        p.widgetState[Module.cpu.rawValue] = ModuleWidgets(enabled: [.iconValue, .line], options: [WidgetKind.line.rawValue: cpuLabel], merged: false)
        p.widgetState[Module.memory.rawValue] = ModuleWidgets(enabled: [.labelLine], merged: false)
        p.splitCompoundWidgets()
        XCTAssertEqual(p.widgetState[Module.cpu.rawValue]?.enabled, [.icon, .value, .line])
        XCTAssertEqual(p.widgetState[Module.memory.rawValue]?.enabled, [.label, .line])
        XCTAssertEqual(p.widgetState[Module.cpu.rawValue]?.merged, true)
        XCTAssertTrue(p.general.widgetsSplit)
    }
}
