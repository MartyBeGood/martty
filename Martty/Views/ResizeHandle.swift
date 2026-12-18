import AppKit
import MarttyCore
import SwiftUI

/// A divider's grab area. AppKit keeps its resize cursor through cursor rects and cursor updates (SwiftUI hover push/pop lost it next to terminal surfaces), and it reports how far a drag has moved along `axis`: right or down is positive.
struct ResizeHandle: NSViewRepresentable {
    let axis: MarttyCore.Axis
    let onDrag: (Double) -> Void
    var onEnd: () -> Void = {}

    func makeNSView(context: Context) -> HandleView {
        HandleView()
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.axis = axis
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    final class HandleView: NSView {
        var axis = MarttyCore.Axis.horizontal {
            didSet { if axis != oldValue { window?.invalidateCursorRects(for: self) } }
        }
        var onDrag: (Double) -> Void = { _ in }
        var onEnd: () -> Void = {}
        private var start: NSPoint?

        private var cursor: NSCursor { axis == .horizontal ? .resizeLeftRight : .resizeUpDown }

        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        override func updateTrackingAreas() {
            trackingAreas.forEach { removeTrackingArea($0) }
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
            super.updateTrackingAreas()
        }

        override func cursorUpdate(with event: NSEvent) {
            cursor.set()
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            cursor.set()
            let point = event.locationInWindow
            // Window coordinates grow upwards.
            onDrag(axis == .horizontal ? point.x - start.x : start.y - point.y)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            onEnd()
        }
    }
}
