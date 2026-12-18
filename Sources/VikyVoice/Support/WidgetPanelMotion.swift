import AppKit

struct WidgetPanelMotion {
    private static let response = 36.0
    private static let restDistance = 0.5

    private var edges = SIMD4<Double>.zero
    private var goal = SIMD4<Double>.zero
    private var velocity = SIMD4<Double>.zero

    var frame: NSRect { Self.rect(edges) }
    var target: NSRect { Self.rect(goal) }
    var isMoving: Bool { edges != goal }

    mutating func jump(to frame: NSRect) {
        edges = Self.edges(frame)
        goal = edges
        velocity = .zero
    }

    mutating func head(to target: NSRect) {
        goal = Self.edges(target)
        for index in goal.indices {
            let fastest = (goal[index] - edges[index]) * Self.response
            velocity[index] =
                fastest == 0 ? 0 : fastest > 0 ? min(velocity[index], fastest) : max(velocity[index], fastest)
        }
        settleIfClose()
    }

    mutating func translate(by offset: CGVector) {
        let shift = SIMD4<Double>(offset.dx, offset.dy, offset.dx, offset.dy)
        edges += shift
        goal += shift
    }

    mutating func advance(by elapsed: Double) {
        let decay = exp(-Self.response * elapsed)
        let distance = edges - goal
        let drive = velocity + distance * Self.response
        edges = goal + (distance + drive * elapsed) * decay
        velocity = (velocity - drive * (Self.response * elapsed)) * decay
        settleIfClose()
    }

    private mutating func settleIfClose() {
        let distance = edges - goal
        guard max(distance.max(), -distance.min()) < Self.restDistance else { return }
        edges = goal
        velocity = .zero
    }

    private static func edges(_ rect: NSRect) -> SIMD4<Double> {
        SIMD4<Double>(rect.minX, rect.minY, rect.maxX, rect.maxY)
    }

    private static func rect(_ edges: SIMD4<Double>) -> NSRect {
        NSRect(x: edges.x, y: edges.y, width: edges.z - edges.x, height: edges.w - edges.y)
    }
}
