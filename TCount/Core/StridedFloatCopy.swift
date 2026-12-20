import Foundation

/// Copies a dense or strided numeric tensor into a contiguous `[Float]` without per-element boxing.
public enum StridedFloatCopy {
    public static func isContiguous(shape: [Int], strides: [Int]) -> Bool {
        guard shape.count == strides.count else { return false }
        if shape.isEmpty { return true }
        var expected = 1
        for i in stride(from: shape.count - 1, through: 0, by: -1) {
            if strides[i] != expected { return false }
            expected *= max(shape[i], 0)
        }
        return true
    }

    public static func elementCount(shape: [Int]) -> Int {
        guard !shape.isEmpty else { return 0 }
        return shape.reduce(1) { $0 * max($1, 0) }
    }

    /// Row-major linear index → storage offset for the given strides.
    public static func storageOffset(linear: Int, shape: [Int], strides: [Int]) -> Int {
        guard shape.count == strides.count, !shape.isEmpty else { return linear }
        var remaining = linear
        var offset = 0
        for i in stride(from: shape.count - 1, through: 0, by: -1) {
            let dim = max(shape[i], 1)
            let coord = remaining % dim
            remaining /= dim
            offset += coord * strides[i]
        }
        return offset
    }

    public static func copyFloat32(
        count: Int,
        shape: [Int],
        strides: [Int],
        base: UnsafePointer<Float>
    ) -> [Float] {
        guard count > 0 else { return [] }
        if isContiguous(shape: shape, strides: strides) {
            return Array(UnsafeBufferPointer(start: base, count: count))
        }
        var out = Array(repeating: Float(0), count: count)
        for i in 0..<count {
            out[i] = base[storageOffset(linear: i, shape: shape, strides: strides)]
        }
        return out
    }
}
