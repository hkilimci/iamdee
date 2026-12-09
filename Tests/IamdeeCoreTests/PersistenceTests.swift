import IamdeeCore
import Foundation
import Testing

/// A seeded generator, so a failing simulation can be replayed from its seed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Runs `Persistence` against a simulated editor, file and clock, the way
/// `Document` drives it, and records what happened.
struct Simulation {
    enum Action { case edit, revertEdits, agentWrite, saveFinish(version: Int, fails: Bool), checkFinish, wake }

    let policy = Persistence.Policy()
    var machine: Persistence
    var rng: SplitMix64
    var failureRate: Double

    var now: TimeInterval = 0
    var queue: [(at: TimeInterval, seq: Int, action: Action)] = []
    var seq = 0
    var wakeAt: TimeInterval?

    /// Edits are numbered; the file holds `saved`, the editor `version`.
    var version = 0
    var saved = 0
    var saving = false
    var checking = false
    var editTimes: [Int: TimeInterval] = [:]
    var saveStarts: [(at: TimeInterval, version: Int)] = []
    var diskChanges: [TimeInterval] = []
    var diskChecks: [TimeInterval] = []
    var failedSaves = 0
    var lastLabel: SaveLabel = .none
    var violations: [String] = []

    init(seed: UInt64, failureRate: Double = 0, autosaves: Bool = true) {
        machine = Persistence()
        rng = SplitMix64(state: seed)
        self.failureRate = failureRate
        send(.autosaves(autosaves))
    }

    var dirty: Bool { version != saved }

    mutating func schedule(_ at: TimeInterval, _ action: Action) {
        seq += 1
        queue.append((at, seq, action))
    }

    /// Typing in bursts, an occasional undo back to the saved text, and agent writes.
    mutating func plan(duration: TimeInterval) {
        var t = 0.0
        while t < duration {
            let burst = Int.random(in: 1...20, using: &rng)
            for _ in 0..<burst {
                t += Double.random(in: 0.02...0.4, using: &rng)
                schedule(t, .edit)
            }
            if Double.random(in: 0...1, using: &rng) < 0.1 { schedule(t + 0.05, .revertEdits) }
            t += Double.random(in: 0...8, using: &rng)
        }
        for _ in 0..<Int.random(in: 0...6, using: &rng) {
            schedule(Double.random(in: 0...duration, using: &rng), .agentWrite)
        }
    }

    mutating func run() {
        while let next = queue.enumerated().min(by: { ($0.element.at, $0.element.seq) < ($1.element.at, $1.element.seq) }) {
            queue.remove(at: next.offset)
            now = max(now, next.element.at)
            perform(next.element.action)
        }
    }

    mutating func perform(_ action: Action) {
        switch action {
        case .edit:
            version += 1
            editTimes[version] = now
            send(.changed(dirty: dirty))
        case .revertEdits:
            // Undo back to the saved text, which the editor reports as clean.
            if !saving {
                version = saved
                send(.changed(dirty: false))
            }
        case .agentWrite:
            diskChanges.append(now)
            send(.diskChanged)
        case .saveFinish(let captured, let fails):
            saving = false
            if fails {
                failedSaves += 1
                send(.saveFinished(error: "disk full"))
            } else {
                saved = captured
                send(.saveFinished(error: nil))
                // The page then reports whether edits arrived during the save.
                send(.changed(dirty: dirty))
            }
        case .checkFinish:
            checking = false
            diskChecks.append(now)
            send(.diskChecked)
        case .wake:
            if let wakeAt, wakeAt <= now + 1e-9 { send(.tick) }
        }
    }

    mutating func send(_ event: Persistence.Event) {
        let decision = machine.handle(event, at: now)
        lastLabel = decision.label
        if decision.save {
            if saving { violations.append("save started at \(now) while another was in flight") }
            if checking { violations.append("save started at \(now) during a disk check") }
            if !dirty { violations.append("saved a clean document at \(now)") }
            saveStarts.append((now, version))
            saving = true
            let fails = Double.random(in: 0...1, using: &rng) < failureRate
            let finish = now + Double.random(in: 0.01...0.5, using: &rng)
            _ = machine.handle(.saveStarted, at: now)
            schedule(finish, .saveFinish(version: version, fails: fails))
        }
        if decision.checkDisk {
            if saving { violations.append("disk check at \(now) during a save") }
            if checking { violations.append("disk check at \(now) during another check") }
            checking = true
            schedule(now + Double.random(in: 0.001...0.2, using: &rng), .checkFinish)
        }
        if dirty, case .none = decision.label { violations.append("unsaved changes at \(now) but no label") }
        wakeAt = decision.wake
        if let wake = decision.wake {
            if wake < now - 1e-9 { violations.append("wake in the past at \(now)") }
            schedule(wake, .wake)
        }
    }
}

@Suite struct PersistenceSimulation {
    static let seeds: [UInt64] = Array(1...400)

    @Test(arguments: seeds) func savesEverythingSafelyAndPromptly(seed: UInt64) {
        var sim = Simulation(seed: seed)
        sim.plan(duration: 60)
        sim.run()
        #expect(sim.violations.isEmpty, "seed \(seed): \(sim.violations)")

        // Everything typed reaches the file, and the label settles.
        #expect(sim.saved == sim.version, "seed \(seed): unsaved edits at the end")
        #expect(sim.lastLabel == .none, "seed \(seed): label stuck at \(sim.lastLabel)")

        // Each edit is on disk within maxWait, plus a save and a check in the way.
        let bound = sim.policy.maxWait + 0.5 + 0.2 + 0.5 + 1e-6
        for (version, at) in sim.editTimes {
            guard let save = sim.saveStarts.first(where: { $0.version >= version }) else { continue }
            #expect(save.at - at <= bound, "seed \(seed): edit \(version) waited \(save.at - at)s")
        }

        // Saves wait for a pause in typing, unless changes have waited maxWait.
        for save in sim.saveStarts {
            let lastEdit = sim.editTimes.values.filter { $0 <= save.at }.max() ?? 0
            let oldestUnsaved = sim.editTimes.filter { $0.key > (sim.saveStarts.last { $0.at < save.at }?.version ?? 0) }.values.min() ?? 0
            let paused = save.at - lastEdit >= sim.policy.idle - 1e-9
            let overdue = save.at - oldestUnsaved >= sim.policy.maxWait - 1e-9
            #expect(paused || overdue, "seed \(seed): save at \(save.at) neither after a pause nor overdue")
        }

        // Every write by someone else is followed by a check of the file.
        if let lastChange = sim.diskChanges.max() {
            #expect(sim.diskChecks.contains { $0 >= lastChange }, "seed \(seed): missed a disk change")
        }
    }

    @Test(arguments: seeds.prefix(150)) func failuresShowAndRecover(seed: UInt64) {
        var sim = Simulation(seed: seed, failureRate: 0.3)
        sim.plan(duration: 60)
        sim.run()
        #expect(sim.violations.isEmpty, "seed \(seed): \(sim.violations)")
        // The label always ends saying whether the last save worked.
        if sim.saved != sim.version {
            #expect(sim.lastLabel == .failed("disk full"), "seed \(seed): unsaved but label \(sim.lastLabel)")
        } else {
            #expect(sim.lastLabel == .none, "seed \(seed): saved but label \(sim.lastLabel)")
        }
    }

    @Test(arguments: seeds.prefix(50)) func untitledDocumentsNeverAutosave(seed: UInt64) {
        var sim = Simulation(seed: seed, autosaves: false)
        sim.plan(duration: 30)
        sim.run()
        #expect(sim.saveStarts.isEmpty)
        #expect(sim.lastLabel == .none)
    }
}

@Suite struct PersistenceExamples {
    @Test func typingThenPausingSavesAfterTheIdleDelay() {
        var p = Persistence()
        _ = p.handle(.autosaves(true), at: 0)
        let typed = p.handle(.changed(dirty: true), at: 10)
        #expect(typed == .init(save: false, checkDisk: false, wake: 11, label: .saving))
        #expect(p.handle(.tick, at: 11).save)
        _ = p.handle(.saveStarted, at: 11)
        _ = p.handle(.saveFinished(error: nil), at: 11.1)
        let clean = p.handle(.changed(dirty: false), at: 11.1)
        #expect(clean.label == .saved)
        #expect(clean.wake == 13.1)
        #expect(p.handle(.tick, at: 13.1).label == .none)
    }

    @Test func aDiskChangeDuringASaveWaitsForIt() {
        var p = Persistence()
        _ = p.handle(.autosaves(true), at: 0)
        _ = p.handle(.saveStarted, at: 0)
        #expect(!p.handle(.diskChanged, at: 0.1).checkDisk)
        #expect(p.handle(.saveFinished(error: nil), at: 0.2).checkDisk)
    }

    @Test func aFailedSaveWaitsForTheNextEdit() {
        var p = Persistence()
        _ = p.handle(.autosaves(true), at: 0)
        _ = p.handle(.changed(dirty: true), at: 0)
        #expect(p.handle(.tick, at: 1).save)
        _ = p.handle(.saveStarted, at: 1)
        let failed = p.handle(.saveFinished(error: "nope"), at: 1.1)
        #expect(failed.label == .failed("nope"))
        #expect(failed.wake == nil)
        #expect(p.handle(.changed(dirty: true), at: 3).wake == 4)
    }

    @Test func undoingBackToTheFileClearsAFailure() {
        var p = Persistence()
        _ = p.handle(.autosaves(true), at: 0)
        _ = p.handle(.changed(dirty: true), at: 0)
        _ = p.handle(.tick, at: 1)
        _ = p.handle(.saveStarted, at: 1)
        _ = p.handle(.saveFinished(error: "nope"), at: 1.1)
        #expect(p.handle(.changed(dirty: false), at: 2).label == .none)
    }

    @Test func aRetryShowsSavingNotTheOldFailure() {
        var p = Persistence()
        _ = p.handle(.autosaves(true), at: 0)
        _ = p.handle(.changed(dirty: true), at: 0)
        _ = p.handle(.tick, at: 1)
        _ = p.handle(.saveStarted, at: 1)
        _ = p.handle(.saveFinished(error: "nope"), at: 1.1)
        #expect(p.handle(.saveStarted, at: 2).label == .saving)
    }

    @Test func labelText() {
        #expect(SaveLabel.saving.text == "Saving…")
        #expect(SaveLabel.saved.text == "Saved")
        #expect(SaveLabel.failed("x").detail == "x")
        #expect(SaveLabel.none.text.isEmpty)
    }
}
