import Testing
import ThrushCore
import ThrushFixtures

@Test func aProgramShapesThePointerByItsCSSNameUntilItGivesItBack() {
    var terminal = Terminal(columns: 8, rows: 2)
    func shape(_ payload: String) -> String {
        #expect(terminal.write("\(esc)]22;\(payload)\(esc)\\").isEmpty)
        return terminal.pointerShape
    }
    // What toy sends as the pointer reaches a pane's edge and leaves it.
    #expect(shape("ew-resize") == "ew-resize")
    #expect(shape("") == "")

    // A view draws only a new generation, so a new shape takes one, and the same shape again takes none.
    let generation = terminal.generation
    #expect(shape("not-allowed") == "not-allowed" && terminal.generation != generation)
    let shaped = terminal.generation
    #expect(shape("not-allowed") == "not-allowed" && terminal.generation == shaped)

    // kitty's stack, X11's names, a CSS image and anything else that can't be a CSS name change nothing.
    for payload in [">pointer", "<", "?__current__", "left_ptr", "url(https://a.io/c.png),auto", "Pointer",
                    String(repeating: "a", count: 33)] {
        #expect(shape(payload) == "not-allowed", "\(payload)")
    }

    // DECSTR keeps the shape, and RIS gives the view back its pointer.
    terminal.write("\(esc)[!p")
    #expect(terminal.pointerShape == "not-allowed")
    terminal.write("\(esc)c")
    #expect(terminal.pointerShape.isEmpty)
}
