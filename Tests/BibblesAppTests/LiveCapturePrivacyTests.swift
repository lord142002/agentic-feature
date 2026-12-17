#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import CoreGraphics
import CoreVideo
import XCTest
@testable import BibblesApp

final class LiveCapturePrivacyTests: XCTestCase {
    private typealias Privacy = LiveCapturePrivacy
    private let window = CGRect(x: -840, y: -120, width: 800, height: 600)
    private let pixels = CGSize(width: 1600, height: 1200)

    func testSecureRoleOrSubroleAndUnreadableFocus() {
        XCTAssertEqual(Privacy.classify(role: "AXTextField", subrole: "AXSecureTextField"), .password)
        XCTAssertEqual(Privacy.classify(role: "AXSecureTextField", subrole: nil), .password)
        XCTAssertEqual(Privacy.classify(role: nil, subrole: nil), .unknown)
        XCTAssertEqual(Privacy.classify(role: "AXUnknown", subrole: nil), .unknown)
        XCTAssertEqual(Privacy.classify(role: "AXButton", subrole: nil), .ordinary)
        for focus in [Privacy.Focus.password, .unknown] {
            let plan = Privacy.plan(focus: focus, fields: [], window: window, pixels: pixels)
            XCTAssertEqual(plan, .hidden(focus))
            XCTAssertNotNil(plan.message)
        }
    }

    func testGlobalPointsMapToOutwardRoundedTopLeftPixelsAcrossDisplays() {
        let fields = [CGRect(x: -800.75, y: -80.2, width: 200.5, height: 30.75),
                      CGRect(x: -850, y: -130, width: 20, height: 20),
                      CGRect(x: -42, y: 478, width: 70, height: 60),
                      CGRect(x: 100, y: 100, width: 90, height: 10)]
        XCTAssertEqual(Privacy.plan(focus: .ordinary, fields: fields, window: window, pixels: pixels),
                       .fields([CGRect(x: 68, y: 69, width: 422, height: 83),
                                CGRect(x: 0, y: 0, width: 30, height: 30),
                                CGRect(x: 1586, y: 1186, width: 14, height: 14)]))
    }

    func testUnusableGeometryFailsClosed() {
        for field in [CGRect.zero, CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1),
                      CGRect(x: 0, y: 0, width: -10, height: 20)] {
            XCTAssertEqual(Privacy.plan(focus: .ordinary, fields: [field], window: window, pixels: pixels), .hidden(.unknown))
        }
        XCTAssertEqual(Privacy.plan(focus: .ordinary, fields: [], window: .zero, pixels: pixels), .hidden(.unknown))
        XCTAssertEqual(Privacy.plan(focus: .ordinary, fields: [], window: window, pixels: CGSize(width: 500, height: 900)),
                       .hidden(.unknown))
        XCTAssertEqual(Privacy.plan(focus: .ordinary, fields: [], window: window, pixels: pixels), .visible)
    }

    func testCleanFrameIsZeroCopyAndWebRTCOnlyReceivesProtectedPixels() throws {
        let source = try makeBuffer()
        let white: UInt32 = 0xffffffff, black: UInt32 = 0xff000000
        XCTAssertTrue(try XCTUnwrap(Privacy.render(.visible, over: source)) === source)
        let region = CGRect(x: 3, y: 1, width: 2, height: 1)
        let masked = try XCTUnwrap(Privacy.render(.fields([region]), over: source))
        let blank = try XCTUnwrap(Privacy.render(.hidden(.unknown), over: source))
        for y in 0..<5 {
            for x in 0..<7 {
                XCTAssertEqual(pixel(source, x: x, y: y), white)
                XCTAssertEqual(pixel(blank, x: x, y: y), black)
                XCTAssertEqual(pixel(masked, x: x, y: y), y == 1 && (x == 3 || x == 4) ? black : white)
            }
        }
        XCTAssertNil(Privacy.render(.fields([]), over: source))
        XCTAssertNil(Privacy.render(.fields([CGRect(x: -1, y: 0, width: 8, height: 1)]), over: source))
    }

    func testPlannerMasksTheSameTopLeftRegionAndNeverUsesAHiddenImage() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 7, height: 5, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 7, height: 5))
        let source = try XCTUnwrap(context.makeImage())
        XCTAssertThrowsError(try Privacy.render(.hidden(.password), over: source))
        XCTAssertThrowsError(try Privacy.render(.hidden(.unknown), over: source))
        let result = try Privacy.render(.fields([CGRect(x: 3, y: 1, width: 2, height: 1)]), over: source)
        let data = try XCTUnwrap(result.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        XCTAssertEqual(bytes[result.bytesPerRow + 3 * 4], 0)
        XCTAssertEqual(bytes[result.bytesPerRow + 2 * 4], 255)
        XCTAssertEqual(bytes[3 * result.bytesPerRow + 3 * 4], 255)
    }

    private func makeBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 7, 5, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let source = try XCTUnwrap(buffer)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(source, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(source, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(source))
        memset(base, 255, CVPixelBufferGetBytesPerRow(source) * 5)
        return source
    }

    private func pixel(_ source: CVPixelBuffer, x: Int, y: Int) -> UInt32 {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        return CVPixelBufferGetBaseAddress(source)!.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(source) + x * 4,
                                                        as: UInt32.self)
    }
}
#endif
