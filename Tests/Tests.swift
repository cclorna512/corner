import Foundation

func check(_ condition: @autoclosure () -> Bool, _ description: String,
           file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { fatalError(description, file: file, line: line) }
}

@main
struct Tests {
    static func main() throws {
        let assets = URL(fileURLWithPath: "Agent_Corner_Plush_Assets")
        let example = try Example.load(from: assets)
        let artwork = try Artwork.project()
        let snapshot = example.snapshot()
        check(snapshot.total.ramBytes == 13_958_643_712, "13.0 GiB")
        check(snapshot.total.cpuPercent == 261, "261%")
        check(snapshot.capacity.maximum(.ram) == 32 && snapshot.capacity.maximum(.cpu) == 1200, "capacity")
        let six = example.snapshot(count: 6)
        check(six.total.ramBytes == 22_548_578_304 && six.total.cpuPercent == 261.3, "21.0 GiB and 261.3%")
        check(six.visible.count == 6 && six.hiddenCount == 0, "six visible")
        // The original fixture predates the expanded low-load scales.
        let widths: [String: (ram: Double, cpu: Double)] = [
            "web": (100.9551, 45.1424), "cusp": (104.3213, 86.9926), "docs": (91.8000, 47.7892),
            "tests": (94.7376, 47.9758), "api": (96.3657, 74.3296)
        ]
        for item in example.sessions {
            check(item.agent.species == item.species, "species")
            let sprite = artwork.sprite(item.species, item.tint!, item.state)
            for metric in Metric.allCases {
                let width = snapshot.capacity.width(item.session.readings.value(metric), metric: metric, base: sprite.base)
                let reference = widths[item.name]!
                let expected = metric == .ram ? reference.ram : reference.cpu
                check(width > item.expectedWidthPt![metric.rawValue.lowercased()]!, "expanded low end")
                check(abs(width - expected) < 0.0001, "width for \(item.name) \(metric) = \(width)")
            }
        }
        print("PASS replay totals and ten expected widths")
        for species in Species.allCases {
            for tint in Tint.allCases {
                let awake = artwork.sprite(species, tint, .active)
                check(awake.image === artwork.sprite(species, tint, .neutral).image, "shared awake sprite")
                for state in Activity.allCases {
                    let sprite = artwork.sprite(species, tint, state)
                    check(sprite.image.width == 350 && sprite.image.height == (species == .crab ? 258 : 308), "crop")
                    check(sprite.base == (species == .crab ? 68 : 63.5), "width in points")
                }
            }
        }
        print("PASS artwork bounds, poses and base sizes")
        testRoster()
        try testSessionNames()
        try testClaudeActivity()
        testTypicalMemory()
        testInstalledMemoryScale()
        testSettledMemory(artwork)
        testRAMCorrectionFit(artwork, alternating: true)
        testRAMCorrectionFit(artwork, alternating: false)
        testRAMSilhouettes(artwork)
        testMemoryContrast(example, art: artwork)
        testDiscovery()
        testInspectorFolders()
        testGroupRecovery()
        testTerminalPromotion()
        testArrivalRecovery()
        testArrivalCollection()
        testPartialIntervals()
        testStartupRouting()
        testServerInterruptions()
        testInterruptedServerLookup()
        testLiveServerCheckpoint()
        testMidReadExits()
        testPanelReadout(artwork)
        testSoloPanel(artwork)
        testAccounting()
        testCPUSpikes()
        testLateCredit()
        testEvaluationReplays()
        testLauncherOrder()
        testDetachedBurn()
        testPollCapacity()
        testMissingListings()
        testWorkerObservations()
        testActivityAndSize()
        testRecentlyQuiet()
        testQuietInterruptions()
        testQuietWorkers()
        testQuietPresentation(artwork)
        testInspector(example)
        testRetentionAndCredit(art: artwork)
        testInstallations()
        testVSCode()
        testVSCodeCodex()
        testOrca()
        testChatGPT()
        testMarkerRecovery()
        testDockerOwnership()
        try testDesktopLocks()
        testSharedServer(art: artwork)
        testServerFooter(art: artwork)
        testSharedFootnote(example, art: artwork)
        testPetOrder(example)
        testPetVisibility(example, art: artwork)
        testVisibleLimit(example, art: artwork)
        testBalancedPanels(example, art: artwork)
        testMachineReadings()
        testPanelResize(example, art: artwork)
        testPanelReadouts(example, art: artwork)
        testControlPosition(example, art: artwork)
        testPanelAppearance()
        testPetDrag(example, art: artwork)
        testVerticalSwaps(example, art: artwork)
        testFivePetSwap(artwork)
        testSwapReflow(example, art: artwork)
        testLayout(example, artwork: artwork)
        testSmallLoads()
        testPanelFrames(example, art: artwork)
        testCompactMotion(example, art: artwork)
        testPanelMode(example)
    }
}
