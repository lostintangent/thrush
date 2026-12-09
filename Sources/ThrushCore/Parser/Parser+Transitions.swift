// Maps a parser state and an input byte to a next state and an operation. The state diagram by
// Paul Williams describes DEC parser transitions, and each row here reads as one line of it.
// https://vt100.net/emu/dec_ansi_parser

extension Parser {
    /// The diagram's states, with its `osc_string` split three ways: `oscIdentifier` reads the number
    /// that names an OSC, `oscPayload` its text, and `invalidOSC` swallows an OSC without a number.
    /// `ignoredString` is both the diagram's `sos_pm_apc_string` and its `dcs_ignore`, which read alike. An APC
    /// whose first byte names one Thrush performs, as `G` names kitty's graphics, keeps its text in `apcPayload`.
    /// The strings come last, those Thrush performs first, so the parser tells a string's text, and text it keeps,
    /// with one comparison each.
    enum State: UInt8, CaseIterable {
        case ground, escape, escapeIntermediate
        case csiEntry, csiParameters, csiIntermediate, csiIgnore
        case dcsEntry, dcsParameters, dcsIntermediate
        case oscIdentifier, apcEntry
        case oscPayload, dcsPayload, apcPayload, invalidOSC, ignoredString
    }

    /// The diagram's actions. Text never enters the state machine, so there is no `print`. `cancel`
    /// ends a string without performing it and clears the header for whatever interrupted it, so each
    /// step is one table load.
    enum Operation: UInt8 {
        case ignore, execute, collect, parameter, clear
        case escapeFinal, controlFinal, startDCS, startOSC, startAPC, oscDigit
        case put, finish, cancel
    }

    struct Transition {
        let nextState: State
        let operation: Operation

        init(_ next: State, _ operation: Operation = .ignore) {
            nextState = next
            self.operation = operation
        }
    }

    func transition(from state: State, scalar: UInt32) -> Transition {
        transitions[Int(state.rawValue) << 8 | Int(min(scalar, 0xA0))]
    }

    // Each state occupies one 256-entry row. Slot A0 stands for every Unicode scalar
    // beyond the C1 range. The two-byte entry gives both the next state and its operation.
    static let transitions: [Transition] = {
        var table = [Transition](repeating: Transition(.ground), count: State.allCases.count * 256)
        for state in State.allCases {
            let row = Int(state.rawValue) << 8
            func set(_ byte: Int, _ next: State, _ operation: Operation = .ignore) {
                set(byte...byte, next, operation)
            }
            // The table builds once, so its one writer stays out of line rather than copied into every call, which
            // keeps the browser's module smaller.
            @inline(never)
            func set(_ bytes: ClosedRange<Int>, _ next: State, _ operation: Operation = .ignore) {
                for byte in bytes { table[row + byte] = Transition(next, operation) }
            }

            switch state {
            case .ground:
                set(0...0x1F, .ground, .execute)
            case .escape, .escapeIntermediate:
                set(0...0x1F, state, .execute)
                set(0x20...0x2F, .escapeIntermediate, .collect)
                set(0x30...0x7E, .ground, .escapeFinal)
                set(0x7F, state)
                if state == .escape {
                    set(0x50, .dcsEntry, .clear)
                    set(0x5B, .csiEntry, .clear)
                    set(0x5D, .oscIdentifier, .clear)
                    for byte in [0x58, 0x5E] { set(byte, .ignoredString) }
                    set(0x5F, .apcEntry)
                }
            case .csiEntry, .csiParameters, .csiIntermediate, .dcsEntry, .dcsParameters, .dcsIntermediate:
                let dcs = state == .dcsEntry || state == .dcsParameters || state == .dcsIntermediate
                let parameters: State = dcs ? .dcsParameters : .csiParameters
                let intermediate: State = dcs ? .dcsIntermediate : .csiIntermediate
                let ignoring: State = dcs ? .ignoredString : .csiIgnore
                set(0...0x1F, state, dcs ? .ignore : .execute)
                set(0x20...0x2F, intermediate, .collect)
                set(0x30...0x3F, ignoring)
                if state != intermediate { set(0x30...0x3B, parameters, .parameter) }
                if state == .csiEntry || state == .dcsEntry { set(0x3C...0x3F, parameters, .collect) }
                set(0x40...0x7E, dcs ? .dcsPayload : .ground, dcs ? .startDCS : .controlFinal)
                set(0x7F, state)
            case .csiIgnore:
                set(0...0x1F, state, .execute)
                set(0x20...0x3F, state)
                set(0x7F, state)
                set(0xA0, state)
            case .oscIdentifier:
                set(0...0x1F, state)
                set(0x20...0xA0, .invalidOSC)
                set(0x30...0x39, state, .oscDigit)
                set(0x3B, .oscPayload, .startOSC)
            case .oscPayload:
                set(0...0x1F, state)
                set(0x20...0xA0, state, .put)
            case .invalidOSC:
                set(0...0xA0, state)
            case .dcsPayload:
                set(0...0xA0, state, .put)
                set(0x7F, state)
            case .ignoredString:
                set(0...0xA0, state)
            case .apcEntry:
                set(0...0xA0, .ignoredString)
                set(0x47, .apcPayload, .startAPC)
            case .apcPayload:
                set(0...0x1F, state)
                set(0x20...0xA0, state, .put)
                set(0x7F, state)
            }

            // A C1 control interrupts a string, and its introducers start a sequence from anywhere.
            let streaming = state == .oscPayload || state == .dcsPayload || state == .apcPayload
            set(0x80...0x9F, .ground, .execute)
            set(0x90, .dcsEntry, streaming ? .cancel : .clear)
            set(0x9B, .csiEntry, streaming ? .cancel : .clear)
            set(0x9D, .oscIdentifier, streaming ? .cancel : .clear)
            for byte in [0x98, 0x9E] { set(byte, .ignoredString, streaming ? .cancel : .ignore) }
            set(0x9F, .apcEntry, streaming ? .cancel : .ignore)

            // ST, ESC, BEL, CAN and SUB end a string, performing it or not. An OSC without a number
            // swallows them silently, and outside a string CAN and SUB execute.
            let (finish, cancel): (Operation, Operation) = switch state {
            case .oscIdentifier, .oscPayload, .dcsPayload, .apcPayload: (.finish, .cancel)
            case .invalidOSC: (.ignore, .ignore)
            default: (.ignore, .execute)
            }
            set(0x9C, .ground, finish) // ST
            set(0x1B, .escape, finish == .ignore ? .clear : finish)
            if state == .oscIdentifier || state == .oscPayload || state == .invalidOSC {
                set(0x07, .ground, finish) // BEL terminates only OSC.
            }
            set(0x18, .ground, cancel) // CAN
            set(0x1A, .ground, cancel) // SUB
        }
        return table
    }()
}
