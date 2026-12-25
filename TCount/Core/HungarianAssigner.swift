import Foundation

/// Kuhn–Munkres assignment for a rectangular cost matrix. Lower cost is better.
public enum HungarianAssigner {
    /// Returns pairs `(row, column)` for a minimum-cost assignment.
    /// Unassigned rows/columns are omitted. `maxCost` rejects weak matches.
    public static func assign(cost: [[Float]], maxCost: Float) -> [(Int, Int)] {
        let rows = cost.count
        guard rows > 0 else { return [] }
        let cols = cost[0].count
        guard cols > 0 else { return [] }

        let n = max(rows, cols)
        let pad: Float = maxCost + 1_000
        var a = Array(repeating: Array(repeating: pad, count: n), count: n)
        for i in 0..<rows {
            for j in 0..<cols {
                a[i][j] = cost[i][j]
            }
        }

        var u = Array(repeating: Float(0), count: n + 1)
        var v = Array(repeating: Float(0), count: n + 1)
        var p = Array(repeating: 0, count: n + 1)
        var way = Array(repeating: 0, count: n + 1)

        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = Array(repeating: Float.greatestFiniteMagnitude, count: n + 1)
            var used = Array(repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Float.greatestFiniteMagnitude
                var j1 = 0
                for j in 1...n where !used[j] {
                    let cur = a[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j] {
                        minv[j] = cur
                        way[j] = j0
                    }
                    if minv[j] < delta {
                        delta = minv[j]
                        j1 = j
                    }
                }
                for j in 0...n {
                    if used[j] {
                        u[p[j]] += delta
                        v[j] -= delta
                    } else {
                        minv[j] -= delta
                    }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }

        var pairs: [(Int, Int)] = []
        for j in 1...n {
            let i = p[j]
            if i >= 1, i <= rows, j <= cols, cost[i - 1][j - 1] <= maxCost {
                pairs.append((i - 1, j - 1))
            }
        }
        return pairs
    }
}
