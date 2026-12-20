import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class StridedFloatCopyTests: XCTestCase {
    func testContiguousCopyMatchesSource() {
        let source: [Float] = [1, 2, 3, 4, 5, 6]
        let copied = source.withUnsafeBufferPointer { buf in
            StridedFloatCopy.copyFloat32(
                count: source.count,
                shape: [2, 3],
                strides: [3, 1],
                base: buf.baseAddress!
            )
        }
        XCTAssertEqual(copied, source)
        XCTAssertTrue(StridedFloatCopy.isContiguous(shape: [2, 3], strides: [3, 1]))
    }

    func testStridedCopyHonorsNonUnitStride() {
        // Logical [2, 2] stored with stride 3: values 1 2 x / 3 4 x
        let source: [Float] = [1, 2, 99, 3, 4, 99]
        let copied = source.withUnsafeBufferPointer { buf in
            StridedFloatCopy.copyFloat32(
                count: 4,
                shape: [2, 2],
                strides: [3, 1],
                base: buf.baseAddress!
            )
        }
        XCTAssertEqual(copied, [1, 2, 3, 4])
        XCTAssertFalse(StridedFloatCopy.isContiguous(shape: [2, 2], strides: [3, 1]))
        XCTAssertEqual(StridedFloatCopy.storageOffset(linear: 3, shape: [2, 2], strides: [3, 1]), 4)
    }
}
