#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import DazzleEngine
import Foundation
import Testing

struct PresetDefinitionTests {
    private static let presets = [
        "flowChartTerminator", "round2SameRect", "snip1Rect", "rtTriangle", "parallelogram",
        "flowChartInputOutput", "trapezoid", "pentagon", "chevron", "hexagon", "octagon",
        "star4", "star5", "star6", "star7", "star8", "star10", "star12", "star16", "star24", "star32",
        "plus", "mathPlus", "rightArrow", "leftArrow", "upArrow", "downArrow", "leftRightArrow",
        "heart", "wedgeRectCallout", "wedgeRoundRectCallout", "wedgeEllipseCallout", "can",
        "flowChartMagneticDisk", "arc", "leftBracket", "rightBracket", "wave", "doubleWave",
        "ellipseRibbon", "cloud", "cloudCallout",
    ]

    @Test("Preset outlines and text follow the generated guides", arguments: presets)
    func matchesDefinition(_ name: String) throws {
        let definition = try #require(PresetShapeDefinition.named(name))
        for size in [CGSize(width: 300, height: 140), CGSize(width: 130, height: 240)] {
            let frame = CGRect(origin: CGPoint(x: 10, y: 20), size: size)
            let parts = definition.draw(adjustments: [:], in: frame)
            let outline = PresetGeometry.outline(name, adjustments: [:], in: frame)
            let expected = CGMutablePath()
            for (part, path) in parts where definition.isOpen ? part.isStroked : part.fill == .norm {
                expected.addPath(path)
            }
            #if canImport(CoreGraphics)
            if name == "cloudCallout" {
                #expect(outline.fill == expected.normalized(using: .winding))
            } else {
                #expect(outline.fill == expected)
            }
            #else
            #expect(outline.fill.elements == expected.elements)
            #endif
            #expect(PresetGeometry.textRect(name, adjustments: [:], in: frame) == definition.textRect(adjustments: [:], in: frame))
        }
    }

    @Test("Heart cleft and cylinder cap use the specified proportions")
    func proportions() {
        let rect = CGRect(x: 0, y: 0, width: 480, height: 240)
        let heart = PresetGeometry.textRect("heart", adjustments: [:], in: rect)
        #expect(heart == CGRect(x: 80, y: 60, width: 320, height: 100))
        let can = PresetGeometry.textRect("can", adjustments: [:], in: rect)
        #expect(can == CGRect(x: 0, y: 60, width: 480, height: 150))
        let shallow = PresetGeometry.textRect("can", adjustments: ["adj": 10_000], in: rect)
        #expect(shallow == CGRect(x: 0, y: 24, width: 480, height: 204))
    }
}
