package struct WindowRect: Equatable, Sendable {
  let left: Double
  let top: Double
  let right: Double
  let bottom: Double

  package init(x: Double, y: Double, width: Double, height: Double) {
    left = x
    top = y
    right = x + width
    bottom = y + height
  }

  private func clipped(to display: Self) -> Self? {
    let x = max(left, display.left)
    let y = max(top, display.top)
    let w = min(right, display.right) - x
    let h = min(bottom, display.bottom) - y
    guard w > 0, h > 0 else { return nil }
    return Self(x: x, y: y, width: w, height: h)
  }

  package func coverage(_ windows: [Self]) -> Double {
    let area = (right - left) * (bottom - top)
    guard area > 0 else { return 0 }
    let rects = windows.compactMap { $0.clipped(to: self) }.sorted { $0.top < $1.top }
    // Between consecutive x edges the same windows contribute to the vertical union.
    let edges = Set(rects.flatMap { [$0.left, $0.right] }).sorted()
    var covered = 0.0
    for (x, end) in zip(edges, edges.dropFirst()) {
      var cursor = top
      for rect in rects where rect.left <= x && rect.right > x && rect.bottom > cursor {
        covered += (end - x) * (rect.bottom - max(cursor, rect.top))
        cursor = rect.bottom
      }
    }
    return min(100, 100 * covered / area)
  }
}

package struct Coverage: Sendable {
  private var displays: [WindowRect] = []
  private var windows: [WindowRect] = []
  package private(set) var minimumPercent = 0.0

  package init() {}

  @discardableResult
  package mutating func update(displays: [WindowRect], windows: [WindowRect]) -> Bool {
    guard self.displays != displays || self.windows != windows else { return false }
    self.displays = displays
    self.windows = windows
    minimumPercent = displays.map { $0.coverage(windows) }.min() ?? 0
    return true
  }
}
