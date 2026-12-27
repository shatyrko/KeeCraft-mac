#if os(macOS)
import ImageIO
import XCTest
@testable import KeeForge

@MainActor
final class IconLibraryTests: XCTestCase {
    func testEveryListedIconIsAPictureThatFitsInADatabase() throws {
        let library = IconLibrary.shared
        XCTAssertGreaterThan(library.icons(.general).count, 150)
        XCTAssertGreaterThan(library.icons(.logos).count, 3000)
        for kind in IconLibrary.Kind.allCases {
            let icons = library.icons(kind)
            XCTAssertEqual(Set(icons.map(\.id)).count, icons.count)
            for icon in icons {
                let image = CGImageSourceCreateWithData(try library.data(for: icon) as CFData, nil)
                    .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                XCTAssertEqual(image?.width, 128, icon.id)
            }
            for icon in icons.prefix(40) {
                XCTAssertNoThrow(try CustomIconImage.pngData(from: library.data(for: icon)), icon.id)
            }
        }
    }

    func testSearchFindsNamesAndOtherWords() {
        let library = IconLibrary.shared
        XCTAssertEqual(library.icons(.logos, matching: "GitHub").first?.file, "github")
        XCTAssertTrue(library.icons(.general, matching: "bank").contains { $0.file == "building-government" })
        XCTAssertEqual(library.icons(.general, matching: " multiple  building ").map(\.file), ["building-multiple"])
        XCTAssertTrue(library.icons(.general, matching: "zzzz").isEmpty)
        XCTAssertEqual(library.icons(.general, matching: " "), library.icons(.general))
    }

    func testWithoutItsFilesTheLibraryIsEmpty() {
        XCTAssertTrue(IconLibrary(directory: nil).icons(.general).isEmpty)
        XCTAssertTrue(IconLibrary(directory: URL(fileURLWithPath: "/nonexistent")).icons(.logos).isEmpty)
    }
}
#endif
