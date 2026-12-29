import AppKit

/// Fixed-size placeholder in the card row. The real card is attached only while the slot is near the visible area,
/// so a filter switch builds the handful of cards on screen instead of every card in the result.
final class ClipCardSlotView: NSView {
    var clipID: String
    private(set) var card: ClipCardView?

    init(clipID: String) {
        self.clipID = clipID
        super.init(frame: NSRect(origin: .zero, size: ClipCardView.cardSize))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: ClipCardView.cardSize.width),
            { let c = heightAnchor.constraint(equalToConstant: ClipCardView.cardSize.height); c.priority = .defaultLow; return c }()
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func attach(_ card: ClipCardView) {
        if self.card === card, card.superview === self { return }
        self.card?.removeFromSuperview()
        card.removeFromSuperview()
        self.card = card
        // Frame-based placement keeps attaching and detaching cheap during filter switches.
        card.translatesAutoresizingMaskIntoConstraints = true
        card.frame = bounds
        card.autoresizingMask = [.width, .height]
        addSubview(card)
    }

    /// Detaches the card so it can be cached and reused later.
    @discardableResult
    func detach() -> ClipCardView? {
        let detached = card
        detached?.removeFromSuperview()
        card = nil
        return detached
    }
}
