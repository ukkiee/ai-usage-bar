import AppKit
import Testing
import UsageCore

/// The Account Badge on a logo (spec 4.7 메뉴바 칸, 4.8 계정 블록 머리): a
/// circle half the logo wide at 32 points and at the menu bar's 16, with the
/// letter in the middle of the circle by its ink.
@Suite struct BadgeMetricsTests {
    @Test func theCircleIsHalfTheLogoWithItsLetterAndRingInProportion() {
        #expect(BadgeMetrics.diameterRatio == 0.5)
        #expect(BadgeMetrics.letterRatio == 0.78)
        #expect(BadgeMetrics.ringRatio == 0.115)
    }

    @Test(arguments: [
        (32.0, CGRect(x: 16, y: 0, width: 16, height: 16), 12.48, CGRect(x: 14.16, y: -1.84, width: 19.68, height: 19.68)),
        (16.0, CGRect(x: 8, y: 0, width: 8, height: 8), 6.24, CGRect(x: 7.08, y: -0.92, width: 9.84, height: 9.84)),
    ])
    func theBadgeBoxInThePanelHeadAndTheMenuBar(side: Double, circle: CGRect, letter: Double, box: CGRect) {
        let badge = BadgeMetrics(side: side)
        #expect(badge.circle == circle)
        #expect(abs(badge.letterSize - letter) < 0.0001)
        #expect(abs(badge.box.minX - box.minX) < 0.0001 && abs(badge.box.minY - box.minY) < 0.0001)
        #expect(abs(badge.box.width - box.width) < 0.0001 && abs(badge.box.height - box.height) < 0.0001)
    }

    /// Drawn as the badge draws it, with CoreText from `letterOrigin`, the
    /// letter's inked pixels centre on the circle to within half a pixel at
    /// 64 pixels, the menu bar's and the panel head's Retina size.
    @Test(arguments: ["S", "W", "2", "가"])
    func theLettersInkIsCentredOnTheCircle(letter: String) throws {
        let side = 64
        let badge = BadgeMetrics(side: Double(side))
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let font = NSFont.systemFont(ofSize: badge.letterSize, weight: .heavy)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [.font: font]))
        context.textMatrix = .identity
        context.textPosition = .zero
        let ink = CTLineGetImageBounds(line, context)
        context.textPosition = badge.letterOrigin(ink: ink)
        CTLineDraw(line, context)

        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var minX = side, maxX = -1, minY = side, maxY = -1
        for row in 0..<side {
            for x in 0..<side where data[row * side * 4 + x * 4 + 3] > 127 {
                // Row 0 is the top; the badge counts y up from the bottom.
                let y = side - 1 - row
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        try #require(maxX >= 0)
        let inkMiddle = (x: Double(minX + maxX + 1) / 2, y: Double(minY + maxY + 1) / 2)
        #expect(abs(inkMiddle.x - badge.circle.midX) <= 0.5, "x off by \(inkMiddle.x - badge.circle.midX)")
        #expect(abs(inkMiddle.y - badge.circle.midY) <= 0.5, "y off by \(inkMiddle.y - badge.circle.midY)")
    }
}
