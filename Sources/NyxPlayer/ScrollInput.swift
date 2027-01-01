import AppKit

@MainActor
final class ScrollInput {
    private let send: (TouchCommand) -> Void
    private var gesture = ScrollGesture()
    private var precise: Bool?
    private var pending = CGSize.zero
    private var flushWork: DispatchWorkItem?
    private var releaseWork: DispatchWorkItem?
    private var onsetWork: DispatchWorkItem?
    private var settleWork: DispatchWorkItem?

    init(send: @escaping (TouchCommand) -> Void) {
        self.send = send
    }

    func handle(_ event: NSEvent, at point: CGPoint, geometry: DisplayGeometry, dpi: Int) {
        // Android derives fling velocity from the touch stream on release.
        guard event.momentumPhase.isEmpty else { return }
        guard !event.phase.contains(.cancelled), let anchor = geometry.map(point) else {
            cancel()
            return
        }
        let continuous = event.hasPreciseScrollingDeltas
        if event.phase.contains(.began) || (precise != nil && precise != continuous) {
            cancel()
        }
        precise = continuous
        if !continuous && (pending.height * event.scrollingDeltaY < 0 || pending.width * event.scrollingDeltaX < 0) {
            pending = .zero
        }
        pending.width += event.scrollingDeltaX
        pending.height += event.scrollingDeltaY
        if event.phase.contains(.ended) {
            flush(anchor, geometry, dpi)
            if onsetWork == nil && settleWork == nil {
                cancel()
                return
            }
        } else if flushWork == nil && onsetWork == nil {
            let work = DispatchWorkItem { [weak self] in self?.flush(anchor, geometry, dpi) }
            flushWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120, execute: work)
        }
        releaseWork?.cancel()
        let release = DispatchWorkItem { [weak self] in self?.cancel() }
        releaseWork = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: release)
    }

    private func flush(_ anchor: (x: Int, y: Int), _ geometry: DisplayGeometry, _ dpi: Int) {
        flushWork?.cancel()
        flushWork = nil
        guard onsetWork == nil, let precise, pending != .zero else { return }
        let delta = pending
        pending = .zero
        let commands = gesture.move(anchor: anchor, delta: delta, precise: precise, geometry: geometry, dpi: dpi)
        guard !commands.isEmpty else { return }
        settleWork?.cancel()
        settleWork = nil
        guard commands.count >= 2 else { return commands.forEach(send) }
        commands.dropLast().forEach(send)
        beginDrag(from: commands[commands.count - 2], to: commands[commands.count - 1],
                  anchor: anchor, geometry: geometry, dpi: dpi)
    }

    private func beginDrag(from start: TouchCommand, to target: TouchCommand,
                           anchor: (x: Int, y: Int), geometry: DisplayGeometry, dpi: Int) {
        func position(_ percent: Int) -> TouchCommand {
            TouchCommand(id: start.id, x: start.x + (target.x - start.x) * percent / 100,
                         y: start.y + (target.y - start.y) * percent / 100, down: true)
        }
        // Android sees the first MOVE immediately. Unity must still see movement on a later frame.
        send(position(33))
        let drag = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.onsetWork = nil
            self.send(position(90))
            let settle = DispatchWorkItem { [weak self] in
                self?.settleWork = nil
                self?.send(target)
            }
            self.settleWork = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.065, execute: settle)
            self.flush(anchor, geometry, dpi)
        }
        onsetWork = drag
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: drag)
    }

    func cancel() {
        flushWork?.cancel()
        flushWork = nil
        onsetWork?.cancel()
        onsetWork = nil
        releaseWork?.cancel()
        releaseWork = nil
        settleWork?.cancel()
        settleWork = nil
        pending = .zero
        precise = nil
        gesture.finish().forEach(send)
    }
}
