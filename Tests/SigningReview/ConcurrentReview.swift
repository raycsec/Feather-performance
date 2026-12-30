import Foundation

@MainActor private final class SingleLaneScheduler {
    var slots=JobAdmission()
    var waiters=[UUID:CheckedContinuation<Void,Never>]()
    func take(_ id:UUID,_ lane:SigningJobPhases.Lane) async {
        precondition(slots.enqueue(id,resource:lane == .prepare ? .io:.sign))
        await withCheckedContinuation { waiters[id]=$0; drain() }
    }
    func release(_ id:UUID) { slots.release(id); drain() }
    private func drain() { for id in slots.admit(constrained:true) { waiters.removeValue(forKey:id)?.resume() } }
}

@MainActor func concurrentReviewFixture(_ folder:URL,_ report:SignatureReview) async throws {
    let scheduler=SingleLaneScheduler(), gates=[SigningConsent(),SigningConsent()]
    var waiting=[false,false], signed=[Int]()
    enum Rejected:Error {case changed, declined}
    let key=folder.appendingPathComponent("local.p12"), original=folder.appendingPathComponent("live.mobileprovision")
    let active=folder.appendingPathComponent("selected.mobileprovision"); try Data(contentsOf:original).write(to:active)
    func current()->ReviewedSigningMaterial? { ReviewedSigningMaterial(PublicSigningInputs.inspect(active,key:key,password:"")) }
    func attempt(_ i:Int) async throws {
        let id=UUID()
        try await SigningJobPhases.run(acquire:{lane in await scheduler.take(id,lane)},release:{scheduler.release(id)},prepare:{
            guard let binding=current() else {throw Rejected.changed}; return binding
        },consent:{_ in
            if i < 2 {
                guard await gates[i].ask(report,cancelled:{false},publish:{ waiting[i] = $0 != nil }) else {throw Rejected.declined}
            }
        },sign:{ binding in
            guard current()==binding else {throw Rejected.changed}; signed.append(i)
        })
    }
    let a=Task {try await attempt(0)}, b=Task {try await attempt(1)}
    let deadline=ProcessInfo.processInfo.systemUptime+5
    while !waiting.allSatisfy({$0}) && ProcessInfo.processInfo.systemUptime<deadline { try await Task.sleep(nanoseconds:1_000_000) }
    precondition(waiting==[true,true] && scheduler.slots.active.isEmpty)
    try await attempt(2) // Proceed while both humans have their original reviews open.
    precondition(signed==[2])
    try Data(contentsOf:folder.appendingPathComponent("mismatch.mobileprovision")).write(to:active,options:.atomic)
    gates[0].decide(true); gates[1].decide(false)
    do { try await a.value; preconditionFailure("stale profile") } catch Rejected.changed {}
    do { try await b.value; preconditionFailure("declined") } catch Rejected.declined {}
    precondition(signed==[2] && scheduler.slots.active.isEmpty && scheduler.slots.pending.isEmpty)
    print("PASS: two concurrent waiting reviews hold no admission slot, independent work completes, swapped profile and cancellation never reach the sink.")
}
