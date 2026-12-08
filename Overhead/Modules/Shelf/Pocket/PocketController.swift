import CoreGraphics

/// The Pocket's side of the drag watcher: the switch, the shake and its veto.
/// `SystemDragWatcher` in the app, a fake in tests.
@MainActor
protocol ShakeWatching: AnyObject {
    /// Off: no fast polling and no shake.
    var pocketEnabled: Bool { get set }
    /// A file drag was shaken, at this point (global AppKit coordinates, y up).
    var onShake: ((CGPoint) -> Void)? { get set }
    /// True swallows a shake.
    var suppressShake: () -> Bool { get set }
}

extension SystemDragWatcher: ShakeWatching {}

/// Where the pocket shows: `PocketWindow` in the app, a recorder in tests.
@MainActor
protocol PocketPresenting: AnyObject {
    /// Shows the pocket with its hold area under `point` (global AppKit coordinates), on the
    /// display the point is on; moves it there when it already shows.
    func show(under point: CGPoint)
    func hide()
}

/// Ties the pocket together: a shake opens the one pocket under the pointer
/// (a later shake moves it there and expands a collapsed one), a drag that started in the
/// pocket never opens it, and closing it takes the window away. Built once, when the Shelf
/// attaches; the window is built with it and kept.
@MainActor
final class PocketController {
    let model: PocketModel
    private let shakes: any ShakeWatching
    private let presenter: (any PocketPresenting)?

    init(model: PocketModel, shakes: any ShakeWatching, presenter: (any PocketPresenting)?) {
        self.model = model
        self.shakes = shakes
        self.presenter = presenter
        shakes.onShake = { [weak self] in self?.shook(at: $0) }
        shakes.suppressShake = { [weak model] in model?.isDraggingOut ?? false }
        model.onClosed = { [weak presenter] in presenter?.hide() }
    }

    /// A shake at `point`: open (or expand) the pocket and put it under the pointer.
    func shook(at point: CGPoint) {
        model.open()
        presenter?.show(under: point)
    }
}
