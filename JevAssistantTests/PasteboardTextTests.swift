import XCTest
import UniformTypeIdentifiers
@testable import JevAssistant

/// `UIPasteboard.general.string` returns only the FIRST item. Copying several
/// messages at once (WeChat multi-select) puts one item per message on the
/// pasteboard, so reading `.string` analysed the first message and dropped the
/// rest. These tests pin the "read them all, in order" behaviour.
final class PasteboardTextTests: XCTestCase {

    override func tearDown() {
        UIPasteboard.general.items = []
        super.tearDown()
    }

    func testSingleItem() {
        UIPasteboard.general.string = "张三：明天几点？"
        XCTAssertEqual(PasteboardText.joined(), "张三：明天几点？")
    }

    func testSeveralItemsKeepOrder() {
        UIPasteboard.general.items = [
            [UTType.utf8PlainText.identifier: "张三：明天几点？"],
            [UTType.utf8PlainText.identifier: "我：十点吧"],
            [UTType.utf8PlainText.identifier: "张三：好"],
        ]
        XCTAssertEqual(PasteboardText.joined(),
                       "张三：明天几点？\n我：十点吧\n张三：好")
    }

    func testDataEncodedItemIsDecoded() {
        let data = Data("我：收到".utf8)
        UIPasteboard.general.items = [[UTType.plainText.identifier: data]]
        XCTAssertEqual(PasteboardText.items(), ["我：收到"])
    }

    func testImageOnlyHasNoText() {
        UIPasteboard.general.items = [[UTType.png.identifier: Data([0x89, 0x50])]]
        XCTAssertNil(PasteboardText.joined())
    }
}
