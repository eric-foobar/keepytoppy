import CoreGraphics
import Testing
@testable import KeepyToppyCore

@Suite("WindowDiscoveryFilter Tests")
struct WindowDiscoveryFilterTests {
    private let ownPID: pid_t = 9999

    private func makeWindow(
        id: CGWindowID,
        title: String = "Document",
        owner: String = "Safari",
        pid: pid_t = 1234,
        bundleID: String? = "com.apple.Safari",
        bounds: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        layer: Int = 0,
        isOnScreen: Bool = true,
        sharingState: Int = 1,
        alpha: Double = 1.0
    ) -> WindowInfo {
        WindowInfo(
            windowID: id,
            title: title,
            ownerName: owner,
            ownerPID: pid,
            bundleIdentifier: bundleID,
            cgBounds: bounds,
            layer: layer,
            isOnScreen: isOnScreen,
            sharingState: sharingState,
            alpha: alpha
        )
    }

    @Test("Excludes own PID, system processes, non-zero layers, tiny windows, and unshareable windows")
    func filtersNonPinnableWindows() {
        let valid = makeWindow(id: 1, title: "Docs", owner: "Safari", pid: 100)
        let own = makeWindow(id: 2, title: "KeepyToppy", owner: "KeepyToppy", pid: ownPID)
        let dock = makeWindow(id: 3, title: "", owner: "Dock", pid: 200, bundleID: "com.apple.dock")
        let controlCenter = makeWindow(id: 4, title: "Clock", owner: "Control Center", pid: 201)
        let elevatedLayer = makeWindow(id: 5, title: "Overlay", owner: "Safari", pid: 100, layer: 25)
        let tiny = makeWindow(id: 6, title: "Tooltip", owner: "Safari", pid: 100, bounds: CGRect(x: 0, y: 0, width: 30, height: 20))
        let unshareable = makeWindow(id: 7, title: "Private", owner: "1Password", pid: 300, sharingState: 0)
        let duplicate = makeWindow(id: 1, title: "Docs Duplicate", owner: "Safari", pid: 100)
        let secondValid = makeWindow(id: 8, title: "Terminal", owner: "Terminal", pid: 101, bundleID: "com.apple.Terminal")

        let filtered = WindowDiscoveryFilter.filterPinnable(
            [valid, own, dock, controlCenter, elevatedLayer, tiny, unshareable, duplicate, secondValid],
            excludingPID: ownPID
        )

        #expect(filtered.map(\.windowID) == [1, 8])
    }

    @Test("Search matches window title and owner name case-insensitively")
    func searchFiltering() {
        let w1 = makeWindow(id: 1, title: "Release Notes", owner: "Notes")
        let w2 = makeWindow(id: 2, title: "zsh — keepy-toppy", owner: "Terminal")
        let w3 = makeWindow(id: 3, title: "GitHub", owner: "Safari")
        let all = [w1, w2, w3]

        #expect(WindowDiscoveryFilter.search(all, query: "   ").count == 3)
        #expect(WindowDiscoveryFilter.search(all, query: "TERM").map(\.windowID) == [2])
        #expect(WindowDiscoveryFilter.search(all, query: "release").map(\.windowID) == [1])
        #expect(WindowDiscoveryFilter.search(all, query: "nonexistent").isEmpty)
    }

    @Test("Topmost hit-testing respects front-to-back order and ignores off-screen windows")
    func topmostWindowHitTest() {
        let offScreenFront = makeWindow(
            id: 1,
            bounds: CGRect(x: 0, y: 0, width: 500, height: 500),
            isOnScreen: false
        )
        let front = makeWindow(
            id: 2,
            bounds: CGRect(x: 100, y: 100, width: 400, height: 400),
            isOnScreen: true
        )
        let back = makeWindow(
            id: 3,
            bounds: CGRect(x: 0, y: 0, width: 800, height: 800),
            isOnScreen: true
        )

        let ordered = [offScreenFront, front, back]

        // Inside both front and back -> front wins
        #expect(WindowDiscoveryFilter.topmostWindow(at: CGPoint(x: 200, y: 200), in: ordered)?.windowID == 2)
        // Inside back only (offScreenFront ignored) -> back wins
        #expect(WindowDiscoveryFilter.topmostWindow(at: CGPoint(x: 50, y: 50), in: ordered)?.windowID == 3)
        // Outside all windows -> nil
        #expect(WindowDiscoveryFilter.topmostWindow(at: CGPoint(x: 900, y: 900), in: ordered) == nil)
    }

    @Test("WindowInfo display labels handle empty and matching titles cleanly")
    func windowInfoLabels() {
        let emptyTitle = makeWindow(id: 1, title: "   ", owner: "Calculator")
        #expect(emptyTitle.displayTitle == "Calculator")
        #expect(emptyTitle.fullLabel == "Calculator")

        let matchingTitle = makeWindow(id: 2, title: "Finder", owner: "Finder")
        #expect(matchingTitle.fullLabel == "Finder")

        let distinct = makeWindow(id: 3, title: "main.swift", owner: "Xcode")
        #expect(distinct.displayTitle == "main.swift")
        #expect(distinct.fullLabel == "Xcode — main.swift")
    }

    @Test("Excludes transparent alpha-0 windows and off-screen untitled ghost windows while keeping on-screen untitled windows")
    func filtersInvisibleAndOffScreenGhostWindows() {
        let invisible = makeWindow(id: 1, title: "Helper", owner: "Chrome", alpha: 0.0)
        let nanAlpha = makeWindow(id: 2, title: "Broken", owner: "Chrome", alpha: .nan)
        let offScreenUntitled = makeWindow(id: 3, title: "   ", owner: "Finder", isOnScreen: false)
        let onScreenUntitled = makeWindow(id: 4, title: "", owner: "Safari", isOnScreen: true)
        let offScreenTitled = makeWindow(id: 5, title: "Quarterly Report", owner: "Preview", isOnScreen: false)

        let filtered = WindowDiscoveryFilter.filterPinnable(
            [invisible, nanAlpha, offScreenUntitled, onScreenUntitled, offScreenTitled],
            excludingPID: ownPID
        )

        #expect(filtered.map(\.windowID) == [4, 5])
    }
}
