import CoreGraphics

struct ScrollGesture {
    private var pending = CGSize.zero
    private var contact: CGPoint?

    mutating func move(anchor: (x: Int, y: Int), delta: CGSize, precise: Bool,
                       geometry: DisplayGeometry, dpi: Int = Profile.density) -> [TouchCommand] {
        let guest = geometry.guest
        let rect = geometry.contentRect
        guard !rect.isEmpty, delta.width.isFinite, delta.height.isFinite else { return finish() }
        let dp = CGFloat(dpi) / 160
        let scale = precise ? guest.width / rect.width : 48 * dp
        let dx = max(-guest.width / 2, min(guest.width / 2, delta.width * scale))
        let dy = max(-guest.height / 2, min(guest.height / 2, delta.height * scale))
        var commands = [TouchCommand]()
        if let contact {
            let next = CGPoint(x: contact.x + dx, y: contact.y + dy)
            if next.x < 0 || next.x > guest.width - 1 || next.y < 0 || next.y > guest.height - 1 {
                commands += finish()
            }
        }

        pending.width += dx
        pending.height += dy
        if contact == nil {
            // A down/up pair inside Android's touch slop can click the item under the cursor.
            let distance = max(abs(pending.width), abs(pending.height))
            guard distance >= 10 * dp else { return commands }
            // Leave enough travel after the first frame for games that sample touches once per frame.
            let gain = max(1, 40 * dp / distance)
            pending.width *= gain
            pending.height *= gain
            let start = CGPoint(x: Self.swipeStart(anchor.x, pending.width, guest.width),
                                y: Self.swipeStart(anchor.y, pending.height, guest.height))
            contact = start
            commands.append(Self.touch(start, down: true))
        }

        guard let start = contact else { return commands }
        let point = CGPoint(x: start.x + pending.width, y: start.y + pending.height)
        let next = Self.touch(point, down: true)
        if next != Self.touch(start, down: true) { commands.append(next) }
        contact = point
        pending = .zero
        return commands
    }

    mutating func finish() -> [TouchCommand] {
        pending = .zero
        guard let contact else { return [] }
        self.contact = nil
        return [Self.touch(contact, down: false)]
    }

    private static func swipeStart(_ anchor: Int, _ distance: CGFloat, _ size: CGFloat) -> CGFloat {
        let end = CGFloat(anchor) + distance
        if end >= 0 && end <= size - 1 { return CGFloat(anchor) }
        let room = max(abs(distance), size / 5)
        return distance > 0 ? size - 1 - room : room
    }

    private static func touch(_ point: CGPoint, down: Bool) -> TouchCommand {
        TouchCommand(id: 0, x: Int(point.x.rounded()), y: Int(point.y.rounded()), down: down)
    }
}
