import SwiftUI
import PulseCore

extension AppModel {
    /// Binding into the show by key path (every write goes through `show.didSet`).
    func binding<T>(_ keyPath: WritableKeyPath<Show, T>) -> Binding<T> {
        Binding(get: { self.show[keyPath: keyPath] }, set: { self.show[keyPath: keyPath] = $0 })
    }

    /// Binding to one layer field. Safe against index changes.
    func layerBinding<T>(_ index: Int, _ keyPath: WritableKeyPath<Layer, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { self.show.layers.indices.contains(index) ? self.show.layers[index][keyPath: keyPath] : fallback },
            set: { v in
                guard self.show.layers.indices.contains(index) else { return }
                self.show.layers[index][keyPath: keyPath] = v
            })
    }

    /// Binding to a field of the clip in a cell (no-op if the cell is empty).
    func clipBinding<T>(_ ref: CellRef, _ keyPath: WritableKeyPath<Clip, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { self.clip(at: ref)?[keyPath: keyPath] ?? fallback },
            set: { v in
                guard var c = self.clip(at: ref) else { return }
                c[keyPath: keyPath] = v
                self.show.layers[ref.layer].cells[ref.column] = c
            })
    }

    /// Binding to a field of a screen by id (survives reordering / removal).
    func screenBinding<T>(_ id: UUID, _ keyPath: WritableKeyPath<ScreenConfig, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { self.show.screens.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { v in self.updateScreen(id: id) { $0[keyPath: keyPath] = v } })
    }
}
