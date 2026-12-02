/// Selects which screen canvas receives input when Guides and Draw on Screen are both active.
public struct ScreenCanvasInputRouter {
    public enum Tool: Equatable {
        case guides
        case drawing
    }

    public struct Route: Equatable {
        public let selectedTool: Tool?
        public let isCoexisting: Bool
        public let guidesCanReceiveInput: Bool
        public let drawingCanReceiveInput: Bool
    }

    public private(set) var selectedTool: Tool?

    public init() {}

    /// Keeps the current owner while both tools remain open; a requested tool takes ownership, and exit falls back to the remaining tool.
    public mutating func route(guidesActive: Bool, drawingActive: Bool, selecting requested: Tool? = nil) -> Route {
        updateSelection(guidesActive: guidesActive, drawingActive: drawingActive, selecting: requested)

        let isCoexisting = guidesActive && drawingActive
        return Route(
            selectedTool: selectedTool,
            isCoexisting: isCoexisting,
            guidesCanReceiveInput: guidesActive && (!isCoexisting || selectedTool == .guides),
            drawingCanReceiveInput: drawingActive && (!isCoexisting || selectedTool == .drawing)
        )
    }

    private mutating func updateSelection(guidesActive: Bool, drawingActive: Bool, selecting requested: Tool?) {
        switch (guidesActive, drawingActive) {
        case (false, false):
            selectedTool = nil
        case (true, false):
            selectedTool = .guides
        case (false, true):
            selectedTool = .drawing
        case (true, true):
            selectedTool = requested ?? selectedTool ?? .guides
        }
    }
}
