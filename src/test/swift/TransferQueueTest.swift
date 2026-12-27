import AppKit

@MainActor func checkTransferQueue(in directory: URL) async throws {
    let suite = UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let pipe = Pipe()
    let model = DesktopModel(preferences: preferences, input: pipe.fileHandleForWriting)
    func connect(_ id: Int, _ key: String?) throws {
        var state = PhoneStatus()
        state.online = key != nil
        state.session = id
        state.deviceKey = key
        model.receive(try JSONEncoder().encode(state))
    }
    func until(_ condition: () -> Bool, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Missing transfer event", line: line)
            await Task.yield()
        }
    }
    func finish(_ id: Int, cancelled: Bool = false, conflict: Bool = false) {
        let ok = !cancelled && !conflict
        model.receive(Data("""
        {"id":\(id),"value":{"succeeded":\(ok ? 1 : 0),"total":1,"lastError":"\(ok ? "" : "stopped")","cancelled":\(cancelled),"conflict":\(conflict)}}
        """.utf8))
    }
    func run(_ names: String...) async {
        await model.download(names.map { PhoneFile(name: $0, directory: false, size: 120) }, from: "Docs", to: directory)
    }

    try connect(1, "queue-a")
    let session = model.cacheID
    model.pin("A/Books", session: session)
    model.pin("B/Books", session: session)
    precondition(model.favoriteTitle("B/Books").hasSuffix(" · B"))
    model.renameFavorite("A/Books", title: " Novels ")
    model.moveFavorite("A/Books", to: "B/Books", session: session)
    precondition(model.favorites.first == "A/Books" && model.favoriteTitle("A/Books") == "Novels")
    let work = Task { await run("a", "b") }
    await until { model.batch?.wireID == 1 }
    await run("c")
    await run("d")
    await run("e")
    let queue = model.transfers
    precondition(queue.waiting.count == 3)
    queue.remove(queue.waiting[0].id)
    queue.move(queue.waiting[1].id, by: -1)
    model.stopCurrent(model.batch!)
    precondition(model.batch?.interrupting == true)
    finish(1, cancelled: true)
    await until { model.batch?.wireID == 2 }
    precondition(model.batch?.currentName == "b")
    finish(2)
    await until { model.batch?.wireID == 3 }
    precondition(model.batch?.currentName == "e")
    let failure = queue.history[0]
    precondition(failure.retry?.request.paths == ["a"] && failure.location == .mac(directory.appendingPathComponent("b")))
    finish(3)
    await until { model.batch?.wireID == 4 }
    precondition(model.batch?.currentName == "d")
    finish(4)
    await work.value
    model.dismissBatch()
    precondition(queue.failureCount == 1 && !model.transferring)
    let retry = Task { await model.retryTransfer(failure.id) }
    await until { model.batch?.wireID == 5 }
    precondition(model.batch?.currentName == "a" && model.batch?.total == 1)
    finish(5)
    await retry.value
    precondition(queue.failureCount == 0 && queue.waiting.isEmpty)

    model.receive(Data(#"{"dropSession":1,"galleryDrop":true,"droppedPaths":["sample.jpg"]}"#.utf8))
    await until { model.batch?.wireID == 6 }
    finish(6, conflict: true)
    await until { model.batch?.conflict != nil }
    model.receive(Data(#"{"conflictToken":5,"choice":"stop"}"#.utf8))
    precondition(model.batch?.conflict != nil)
    model.receive(Data(#"{"conflictToken":6,"choice":"name:chosen.jpg"}"#.utf8))
    await until { model.batch?.wireID == 7 }
    model.receive(Data(#"{"conflictToken":6,"choice":"stop"}"#.utf8))
    finish(7)
    await until { !model.transferring }
    precondition(queue.history.first?.name == "chosen.jpg" && queue.history.first?.location == .album("ScreenMoor"))

    model.selectPage(.files)
    model.fileVisit.history.open("Docs")
    model.fileVisit.history.current.selection = ["sample"]
    let queued = Task { await run("f") }
    await until { model.batch?.wireID == 8 }
    await run("g")
    try connect(2, nil)
    await queued.value
    try connect(3, "queue-b")
    precondition(model.favorites.isEmpty && model.resumable == nil && queue.history.isEmpty)
    precondition(model.fileVisit.history.current.selection.isEmpty)
    try connect(4, "queue-a")
    precondition(model.fileVisit.history.current.selection == ["sample"] && model.page == .files)
    precondition(model.favoriteTitle("A/Books") == "Novels" && model.resumeCount == 2 && !model.transferring)
    let resumed = Task { await model.resume(model.resumable!) }
    await until { model.batch?.wireID == 9 }
    precondition(model.batch?.currentName == "f")
    finish(9)
    await until { model.batch?.wireID == 10 }
    precondition(model.batch?.currentName == "g")
    finish(10)
    await resumed.value
    let edit = Task {
        await model.editFiles(.rename(PhoneFile(name: "x", directory: false, size: 1), "y"),
                              in: "Docs", session: model.cacheID)
    }
    await until { model.transferring }
    model.receive(Data(#"{"id":11,"value":{"done":true,"undo":[{"sourceFolder":"Docs","sourceName":"x","destinationFolder":"Docs","destinationName":"y","version":"v1"}]}}"#.utf8))
    let renamed = await edit.value
    precondition(renamed && model.undoCount == 1)
    let undo = Task { await model.undoLastFileEdit() }
    await until { model.transferring }
    model.receive(Data(#"{"id":12,"value":true}"#.utf8))
    await undo.value
    precondition(model.undoCount == 0 && model.undoGeneration == 1)
    let resumedBatch = TransferBatch(total: 1, checkpoint: TransferCheckpoint(resolved: 3, fraction: 0.75, skipped: 1))
    await resumedBatch.perform(isCurrent: { true }, name: String.init) { _ in
        TransferReceipt(succeeded: 1, total: 1, lastError: "", cancelled: false)
    }
    precondition(resumedBatch.originalCount == 4 && resumedBatch.completedCount == 3)
    queue.record(failure)
    for _ in 0..<10_000 {
        queue.record(TransferRecord(id: UUID(), name: "sample", total: 1, succeeded: 1,
                                    location: .folder("Docs"), retry: nil, error: nil))
    }
    precondition(queue.history.count == TransferQueue.historyLimit && queue.failureCount == 1)
    for _ in 0..<TransferQueue.limit { precondition(queue.append(failure.retry!)) }
    precondition(!queue.append(failure.retry!) && !model.canEnqueueTransfer)
    print("Transfer queue, current stop, mirror conflict, retry, bounded history, undo and visits PASS")
}
