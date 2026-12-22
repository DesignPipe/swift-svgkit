import Foundation
@testable import SVGKit
import XCTest
#if canImport(FoundationXML)
    import FoundationXML
#endif

/// Tests that `<use>` content reaches `elements`, which the Android generators read.
/// `SVGUseSymbolTests` covers `paths` and `groups` only.
final class SVGUseElementsTests: XCTestCase {
    // MARK: - Helpers

    private let gradientDef = """
    <linearGradient id="shade" x1="0" y1="0" x2="24" y2="24" gradientUnits="userSpaceOnUse">
        <stop stop-color="#FFFFFF"/><stop offset="1" stop-color="#00FF00"/>
    </linearGradient>
    """

    private func parse(defs: String, body: String) throws -> ParsedSVG {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
             width="24" height="24" viewBox="0 0 24 24">
            <defs>\(defs)</defs>
            \(body)
        </svg>
        """
        return try SVGParser().parse(Data(svg.utf8), normalize: false)
    }

    private func vectorXML(_ svg: ParsedSVG) throws -> String {
        let xml = VectorDrawableXMLGenerator().generate(from: svg)
        // A missing namespace declaration makes this parse fail, as it does in AAPT.
        XCTAssertNoThrow(try XMLDocument(xmlString: xml, options: []), "Generated XML must be valid:\n\(xml)")
        return xml
    }

    /// Returns path data in draw order, with groups flattened.
    private func drawOrder(_ elements: [SVGElement]) -> [String] {
        elements.flatMap { element -> [String] in
            switch element {
            case let .path(path): [path.pathData]
            case let .group(group):
                group.elements.isEmpty
                    ? group.paths.map(\.pathData) + drawOrder(group.children.map { .group($0) })
                    : drawOrder(group.elements)
            }
        }
    }

    // MARK: - Figma layer with multiple fills

    func testRootUsesWithDifferentFillsKeepOrder() throws {
        let svg = try parse(
            defs: #"<path id="a" d="M0,0 L10,10"/>"# + gradientDef,
            body: """
            <path d="M1,1 L2,2" fill="#0000FF"/>
            <use xlink:href="#a" fill="#FF0000"/>
            <use href="#a" fill="url(#shade)"/>
            <path d="M3,3 L4,4" fill="#000000"/>
            """
        )

        XCTAssertEqual(drawOrder(svg.elements), ["M1,1 L2,2", "M0,0 L10,10", "M0,0 L10,10", "M3,3 L4,4"])
        guard case let .path(solid) = svg.elements[1], case let .path(gradient) = svg.elements[2] else {
            return XCTFail("Expected paths")
        }
        XCTAssertEqual(solid.fill, SVGColor(red: 255, green: 0, blue: 0))
        guard case .linearGradient = gradient.fillType else { return XCTFail("Expected gradient fill") }

        let xml = try vectorXML(svg)
        XCTAssertTrue(xml.contains("#FF0000"))
        XCTAssertTrue(xml.contains("<gradient"))
    }

    func testUsesInsideGroupKeepOrderAndClipPath() throws {
        let svg = try parse(
            defs: """
            <path id="a" d="M0,0 L10,10"/>\(gradientDef)
            <clipPath id="clip"><path d="M0,0 H24 V24 H0 Z"/></clipPath>
            """,
            body: """
            <g clip-path="url(#clip)">
                <use href="#a" fill="#FF0000"/>
                <use href="#a" fill="url(#shade)"/>
                <path d="M3,3 L4,4" fill="#000000"/>
            </g>
            """
        )

        XCTAssertEqual(drawOrder(svg.elements), ["M0,0 L10,10", "M0,0 L10,10", "M3,3 L4,4"])
        let xml = try vectorXML(svg)
        XCTAssertTrue(xml.contains("<clip-path"))
        XCTAssertTrue(xml.contains("#FF0000"))
        XCTAssertTrue(xml.contains("<gradient"))
    }

    func testImageVectorContainsUsedPaths() throws {
        let svg = try parse(
            defs: #"<path id="a" d="M0,0 L10,10"/>"#,
            body: """
            <use href="#a" fill="#FF0000"/>
            <use href="#a" fill="#00FF00"/>
            <path d="M3,3 L4,4" fill="#000000"/>
            """
        )

        let code = ImageVectorGenerator(config: .init(packageName: "com.example"))
            .generate(name: "Coin", svg: svg)
        XCTAssertTrue(code.contains("0xFFFF0000"), code)
        XCTAssertTrue(code.contains("0xFF00FF00"), code)
    }

    // MARK: - Transforms

    func testTransformedUseInsideGroupDeclaresGradientNamespace() throws {
        let svg = try parse(
            defs: #"<path id="a" d="M0,0 L10,10"/>"# + gradientDef,
            body: ##"<g><use href="#a" x="2" y="3" fill="url(#shade)"/></g>"##
        )

        let xml = try vectorXML(svg)
        XCTAssertTrue(xml.contains("<gradient"))
        XCTAssertTrue(xml.contains("xmlns:aapt"))
        XCTAssertTrue(xml.contains("android:translateX=\"2\""))
    }

    func testReferencedShapeKeepsItsTransform() throws {
        let svg = try parse(
            defs: #"<rect id="r" width="4" height="4" transform="translate(5 6)"/>"#,
            body: ##"<use href="#r" fill="#FF0000"/>"##
        )

        guard case let .group(group)? = svg.elements.first else { return XCTFail("Expected transform group") }
        XCTAssertEqual(group.transform?.translateX, 5)
        XCTAssertEqual(group.transform?.translateY, 6)
        XCTAssertEqual(drawOrder(svg.elements).count, 1)
    }

    // MARK: - Referenced containers

    func testReferencedGroupKeepsAttributesAndOrder() throws {
        let svg = try parse(
            defs: """
            <g id="g" fill="#FF0000" transform="translate(5 6)">
                <g><path d="M1,1 L2,2"/></g>
                <path d="M3,3 L4,4"/>
            </g>
            """,
            body: ##"<use href="#g"/>"##
        )

        XCTAssertEqual(drawOrder(svg.elements), ["M1,1 L2,2", "M3,3 L4,4"])
        let xml = try vectorXML(svg)
        XCTAssertEqual(xml.components(separatedBy: "#FF0000").count - 1, 2)
        XCTAssertTrue(xml.contains("android:translateX=\"5\""))
    }

    func testReferencedSymbolReachesElements() throws {
        let svg = try parse(
            defs: ##"<symbol id="s"><path d="M1,1 L2,2" fill="#FF0000"/></symbol>"##,
            body: ##"<use href="#s"/>"##
        )
        XCTAssertEqual(drawOrder(svg.elements), ["M1,1 L2,2"])
    }

    // MARK: - Invalid references

    func testMissingReferenceAddsNoElement() throws {
        let svg = try parse(defs: "", body: ##"<use href="#none"/><path d="M1,1 L2,2"/>"##)
        XCTAssertEqual(drawOrder(svg.elements), ["M1,1 L2,2"])
    }

    func testCyclicReferenceStops() throws {
        let svg = try parse(
            defs: ##"<g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g>"##,
            body: ##"<use href="#a"/><g id="c"><use href="#c"/></g><path d="M1,1 L2,2"/>"##
        )
        XCTAssertEqual(drawOrder(svg.elements), ["M1,1 L2,2"])
    }
}
