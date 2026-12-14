//
//  TerminalPointerDragRecognizer.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/14.
//

import UIKit
import UIKit.UIGestureRecognizerSubclass

// ポインタの座標は押下時に保存する。クリックだけなら失敗にして、通常のタップや右クリックに操作を渡す。
final class TerminalPointerDragRecognizer: UIGestureRecognizer {
    private var initialWindowPoint: CGPoint?
    private var latestWindowPoint: CGPoint?
    private weak var activeTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .indirectPointer,
              event.buttonMask.isEmpty || event.buttonMask == .primary else {
            state = .failed
            return
        }
        activeTouch = touch
        let point = touch.location(in: nil)
        initialWindowPoint = point
        latestWindowPoint = point
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let activeTouch, touches.contains(activeTouch), let initialWindowPoint else { return }
        let point = activeTouch.location(in: nil)
        latestWindowPoint = point
        if state == .possible {
            if hypot(point.x - initialWindowPoint.x, point.y - initialWindowPoint.y) >= 2 {
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let activeTouch { latestWindowPoint = activeTouch.location(in: nil) }
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        initialWindowPoint = nil
        latestWindowPoint = nil
        activeTouch = nil
    }

    func startLocation(in view: UIView) -> CGPoint? {
        initialWindowPoint.map { view.convert($0, from: nil) }
    }

    override func location(in view: UIView?) -> CGPoint {
        guard let latestWindowPoint else { return super.location(in: view) }
        return view?.convert(latestWindowPoint, from: nil) ?? latestWindowPoint
    }
}
