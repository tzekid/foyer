// The generated enums and table share one ordering. No transition logic lives in Swift.
extension Phase {
    mutating func receive(_ event: Event, current: Bool) -> Report {
        let step = foyer_advance(rawValue, event.rawValue, current)
        self = Phase(rawValue: step.phase) ?? .closed
        return Report(rawValue: step.report) ?? .none
    }
}

extension Surface {
    var previous: Surface { Surface(rawValue: foyer_back(rawValue)) ?? .system }
}
