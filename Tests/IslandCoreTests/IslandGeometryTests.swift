import CoreGraphics
import XCTest
@testable import IslandCore

final class IslandGeometryTests: XCTestCase {
    private let notch = CGSize(width: 185, height: 32)

    func testShapeSizePerMode() {
        XCTAssertEqual(IslandGeometry.shapeSize(mode: .collapsed, notch: notch, rowCount: 3), CGSize(width: 245, height: 32))
        XCTAssertEqual(IslandGeometry.shapeSize(mode: .peek, notch: notch, rowCount: 3), CGSize(width: 385, height: 96))
        XCTAssertEqual(IslandGeometry.shapeSize(mode: .peek, notch: CGSize(width: 300, height: 38), rowCount: 0), CGSize(width: 500, height: 102))
        XCTAssertEqual(IslandGeometry.shapeSize(mode: .expanded, notch: notch, rowCount: 6), CGSize(width: 440, height: 32 + 36 + 6 * 44 + 30 + 10))
    }

    // The panel never resizes during a mode change, so it must already hold the largest shape.
    func testPanelIsTheSmallestSizeHoldingEveryMode() {
        for rows in [0, 1, 6, 12] {
            let panel = IslandGeometry.panelSize(notch: notch, rowCount: rows)
            let shapes = IslandMode.allCases.map { IslandGeometry.shapeSize(mode: $0, notch: notch, rowCount: rows) }
            XCTAssertEqual(panel.width, shapes.map(\.width).max())
            XCTAssertEqual(panel.height, shapes.map(\.height).max())
        }
        XCTAssertEqual(IslandGeometry.panelSize(notch: CGSize(width: 400, height: 32), rowCount: 0), CGSize(width: 600, height: 108))
    }

    // AppKit coordinates: origin bottom-left, so the shape hangs from the panel's top edge.
    func testShapeRectHangsFromTopCentreOfPanel() {
        let panel = CGRect(x: 100, y: 800, width: 580, height: 136)
        let collapsed = IslandGeometry.shapeRect(mode: .collapsed, notch: notch, rowCount: 0, in: panel)
        XCTAssertEqual(collapsed, CGRect(x: 267.5, y: 904, width: 245, height: 32))
        let expanded = IslandGeometry.shapeRect(mode: .expanded, notch: notch, rowCount: 0, in: panel)
        XCTAssertEqual(expanded.maxY, panel.maxY)
        XCTAssertEqual(expanded.midX, panel.midX)
        XCTAssertFalse(collapsed.contains(CGPoint(x: 300, y: 850)))
        XCTAssertTrue(expanded.contains(CGPoint(x: 300, y: 850)))
    }

    func testUsageExtraLinesAdjustsExpandedHeightOnlyWhenOpen() {
        let openBase = UsageLayout.make(open: true, claudeBars: 2, agyBars: 0)
        let openWithExtra = UsageLayout.make(open: true, claudeBars: 2, agyBars: 0, extraLines: 1)
        XCTAssertEqual(openWithExtra.extraLines, 1)
        XCTAssertEqual(IslandGeometry.usageSublineHeight, 14)

        let baseHeight = IslandGeometry.shapeSize(mode: .expanded, notch: notch, rowCount: 2, usage: openBase).height
        let extraHeight = IslandGeometry.shapeSize(mode: .expanded, notch: notch, rowCount: 2, usage: openWithExtra).height
        XCTAssertEqual(extraHeight, baseHeight + IslandGeometry.usageSublineHeight)

        let closedBase = UsageLayout.make(open: false, claudeBars: 2, agyBars: 0)
        let closedWithExtra = UsageLayout.make(open: false, claudeBars: 2, agyBars: 0, extraLines: 1)
        XCTAssertEqual(closedWithExtra.extraLines, 0)
        XCTAssertEqual(
            IslandGeometry.shapeSize(mode: .expanded, notch: notch, rowCount: 2, usage: closedWithExtra),
            IslandGeometry.shapeSize(mode: .expanded, notch: notch, rowCount: 2, usage: closedBase)
        )
    }
}
