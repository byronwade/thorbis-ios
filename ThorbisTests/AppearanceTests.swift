import XCTest
import SwiftUI
import UIKit
@testable import Thorbis

@MainActor
final class AppearanceTests: XCTestCase {
    // Catches a hard-coded dark palette that ignores the device appearance.
    func testSurfacesFollowTheSystemAppearance() {
        for color in [Theme.background, Theme.surface, Theme.chrome, Theme.card, Theme.fill] {
            XCTAssertGreaterThan(luminance(resolve(color, style: .light)), 0.8)
            XCTAssertLessThan(luminance(resolve(color, style: .dark)), 0.1)
        }
    }

    // The commit is ink (MA-08): inverse type on it stays readable in every appearance.
    func testInkCommitTypeIsReadable() {
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                let ink = luminance(resolve(Theme.ink, style: style, contrast: contrast))
                let type = luminance(resolve(Theme.onInk, style: style, contrast: contrast))
                XCTAssertGreaterThanOrEqual((max(ink, type) + 0.05) / (min(ink, type) + 0.05), 7,
                    "Ink commit unreadable in style \(style.rawValue), contrast \(contrast.rawValue)")
            }
        }
    }

    // White type on the accent (a count) and on red (a badge, a destructive commit) holds 4.5:1 in
    // every appearance, Increase Contrast included.
    func testWhiteTypeOnColouredFillsIsReadable() {
        let white = luminance(UIColor(red: 1, green: 1, blue: 1, alpha: 1))
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                for fill in [Theme.brandFill, Theme.destructiveFill, Theme.successFill] {
                    let ground = luminance(resolve(fill, style: style, contrast: contrast))
                    XCTAssertGreaterThanOrEqual((max(white, ground) + 0.05) / (min(white, ground) + 0.05), 4.5,
                        "White on a coloured fill unreadable in style \(style.rawValue), contrast \(contrast.rawValue)")
                }
            }
        }
    }

    // MA-09: Inter 400 and 500 only, and nothing under 12.
    func testTypeUsesTwoWeightsAndAFloor() {
        for weight: Font.Weight in [.medium, .semibold, .bold, .heavy, .black] {
            XCTAssertEqual(Theme.allowed(weight), .medium)
        }
        for light: Font.Weight in [.ultraLight, .thin, .light, .regular] {
            XCTAssertEqual(Theme.allowed(light), .regular)
        }
        XCTAssertEqual(Theme.minimumSize, 12)
    }

    // One accent across the products: the site's blue at each theme's lightness.
    func testBrandIsTheSiteAccent() {
        for (style, hex) in [(UIUserInterfaceStyle.light, 0x3561C9), (.dark, 0x4E7DE8)] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(resolve(Theme.brand, style: style).getRed(&r, green: &g, blue: &b, alpha: &a))
            XCTAssertEqual(Int((r * 255).rounded()), (hex >> 16) & 0xFF)
            XCTAssertEqual(Int((g * 255).rounded()), (hex >> 8) & 0xFF)
            XCTAssertEqual(Int((b * 255).rounded()), hex & 0xFF)
        }
    }

    // MA-10: a chosen row, chip or place is a neutral step, never a blue wash; a notice's ground
    // carries no hue either.
    func testChosenAndNoticeGroundsAreNeutral() {
        for ground in [Theme.chosen, Theme.fill, Theme.successSurface, Theme.warningSurface, Theme.destructiveSurface] {
            for style: UIUserInterfaceStyle in [.light, .dark] {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                XCTAssertTrue(resolve(ground, style: style).getRed(&r, green: &g, blue: &b, alpha: &a))
                XCTAssertLessThan(max(r, g, b) - min(r, g, b), 0.08)
            }
        }
    }

    // MA-09's ramp: 12, 13, 15, 17, 20, 24, 30; customer-facing presentation keeps its 17pt floor.
    func testEverySizeLandsOnTheRamp() {
        let ramp: Set<CGFloat> = [12, 13, 15, 17, 20, 24, 30]
        for size in stride(from: CGFloat(8), through: 40, by: 1) {
            XCTAssertTrue(ramp.contains(Theme.onRamp(size)), "\(size) snapped to \(Theme.onRamp(size))")
        }
        for size in ramp { XCTAssertEqual(Theme.onRamp(size), size) }
        XCTAssertEqual(Theme.customerRamp(17), 17)
        XCTAssertEqual(Theme.customerRamp(34), 34)
    }

    // Catches unreadable labels on cards/fields, including Increase Contrast.
    func testInformationalTextIsReadableOnEverySurface() {
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                for foreground in [Theme.foreground, Theme.muted, Theme.subtle] {
                    for background in [Theme.background, Theme.surface, Theme.chrome, Theme.card, Theme.fill, Theme.field] {
                        let text = luminance(resolve(foreground, style: style, contrast: contrast))
                        let surface = luminance(resolve(background, style: style, contrast: contrast))
                        XCTAssertGreaterThanOrEqual((max(text, surface) + 0.05) / (min(text, surface) + 0.05), 4.5,
                            "Unreadable text in style \(style.rawValue), contrast \(contrast.rawValue)")
                    }
                }
            }
        }
    }

    // Status words stay readable on the ground, the well and their own chip.
    func testStatusTextIsReadableOnItsGrounds() {
        let pairs: [(Color, Color)] = [
            (Theme.statusScheduledText, Theme.statusScheduledSurface), (Theme.statusDispatchedText, Theme.statusDispatchedSurface),
            (Theme.statusLiveText, Theme.statusLiveSurface), (Theme.statusPausedText, Theme.statusPausedSurface), (Theme.statusDoneText, Theme.statusDoneSurface),
            (Theme.statusAttentionText, Theme.statusAttentionSurface), (Theme.statusInvoicedText, Theme.statusInvoicedSurface)
        ]
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for contrast: UIAccessibilityContrast in [.normal, .high] {
                for (text, tint) in pairs {
                    for ground in [Theme.background, Theme.card, tint] {
                        let a = luminance(resolve(text, style: style, contrast: contrast))
                        let b = luminance(resolve(ground, style: style, contrast: contrast))
                        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5,
                            "Unreadable status text in style \(style.rawValue), contrast \(contrast.rawValue)")
                    }
                }
            }
        }
    }

    private func resolve(_ color: Color, style: UIUserInterfaceStyle,
                         contrast: UIAccessibilityContrast = .normal) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: style),
            UITraitCollection(accessibilityContrast: contrast)
        ]))
    }

    private func luminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
        func linear(_ value: CGFloat) -> Double {
            let c = Double(value)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
