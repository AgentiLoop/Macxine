import M68K

/// The processor in the Quadra's socket: M68K's MC68040, or for the 68060 upgrade its
/// MC68060, which runs the same core with the MC68060's additions and keeps everything the
/// MC68040 has, so the Quadra's ROM and Mac OS find what they expect. Exactly one is present.
public struct QuadraCPU: Equatable, Sendable {
    @usableFromInline var mc68040: MC68040?
    @usableFromInline var mc68060: MC68060?

    public init(_ processor: Quadra700.Processor = .mc68040) {
        if processor == .mc68060 { mc68060 = MC68060() } else { mc68040 = MC68040() }
    }

    /// An MC68040 in a given state.
    public init(_ cpu: MC68040) { mc68040 = cpu }

    public var isMC68060: Bool { mc68060 != nil }
    /// The MC68040, when that is the processor fitted.
    public var asMC68040: MC68040? { mc68040 }

    @inlinable public var programCounter: UInt32 {
        get { mc68060?.programCounter ?? mc68040!.programCounter }
        set { if mc68060 != nil { mc68060!.programCounter = newValue } else { mc68040!.programCounter = newValue } }
    }
    @inlinable public var statusRegister: UInt16 {
        get { mc68060?.statusRegister ?? mc68040!.statusRegister }
        set { if mc68060 != nil { mc68060!.statusRegister = newValue } else { mc68040!.statusRegister = newValue } }
    }
    @inlinable public var interruptStackPointer: UInt32 { mc68060?.interruptStackPointer ?? mc68040!.interruptStackPointer }
    @inlinable public var vectorBaseRegister: UInt32 { mc68060?.vectorBaseRegister ?? mc68040!.vectorBaseRegister }
    @inlinable public var translationControlRegister: UInt32 {
        mc68060?.translationControlRegister ?? mc68040!.translationControlRegister
    }
    @inlinable public var isStopped: Bool { mc68060?.isStopped ?? mc68040!.isStopped }
    @inlinable public var stopsOnIllegalInstruction: Bool {
        get { mc68060?.stopsOnIllegalInstruction ?? mc68040!.stopsOnIllegalInstruction }
        set { if mc68060 != nil { mc68060!.stopsOnIllegalInstruction = newValue } else { mc68040!.stopsOnIllegalInstruction = newValue } }
    }
    @inlinable public var stopsOnAddressError: Bool {
        get { mc68060?.stopsOnAddressError ?? mc68040!.stopsOnAddressError }
        set { if mc68060 != nil { mc68060!.stopsOnAddressError = newValue } else { mc68040!.stopsOnAddressError = newValue } }
    }
    @inlinable public subscript(data index: Int) -> UInt32 {
        get { mc68060?[data: index] ?? mc68040![data: index] }
        set { if mc68060 != nil { mc68060![data: index] = newValue } else { mc68040![data: index] = newValue } }
    }
    @inlinable public subscript(address index: Int) -> UInt32 {
        get { mc68060?[address: index] ?? mc68040![address: index] }
        set { if mc68060 != nil { mc68060![address: index] = newValue } else { mc68040![address: index] = newValue } }
    }

    @inlinable public mutating func reset<Bus: M68KBus>(memory: inout Bus) throws {
        if mc68060 != nil { try mc68060!.reset(memory: &memory) } else { try mc68040!.reset(memory: &memory) }
    }
    @inlinable public mutating func step<Bus: M68KBus>(memory: inout Bus) throws {
        if mc68060 != nil { try mc68060!.step(memory: &memory) } else { try mc68040!.step(memory: &memory) }
    }
    @inlinable public mutating func run<Bus: M68KBus, Routines: M68KHostRoutines>(memory: inout Bus, instructions count: Int,
                                                                                 executed: inout Int, routines: Routines,
                                                                                 blocks: MC68040BlockCache?) throws {
        if mc68060 != nil {
            try mc68060!.run(memory: &memory, instructions: count, executed: &executed, routines: routines, blocks: blocks)
        } else {
            try mc68040!.run(memory: &memory, instructions: count, executed: &executed, routines: routines, blocks: blocks)
        }
    }
    @discardableResult
    @inlinable public mutating func interrupt<Bus: M68KBus>(level: Int, memory: inout Bus) throws -> Bool {
        if mc68060 != nil { return try mc68060!.interrupt(level: level, memory: &memory) }
        return try mc68040!.interrupt(level: level, memory: &memory)
    }
}
