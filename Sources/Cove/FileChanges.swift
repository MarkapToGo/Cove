import AppKit
import CoveCore

/// Runs file operations for all windows, remembers how to undo them and reports what went wrong.
final class FileChanges {
    static let shared = FileChanges()
    static let didFinish = Notification.Name("CoveFileChangesDidFinish")
    static let historyChanged = Notification.Name("CoveHistoryChanged")
    static let activityChanged = Notification.Name("CoveActivityChanged")

    /// An operation that is still running, or waiting for its turn.
    final class Activity: Identifiable {
        let title: String
        let count: Int
        let cancellation = FileOperations.Cancellation()
        /// Quick operations finish before this turns true, so nothing flickers.
        fileprivate(set) var isVisible = false
        fileprivate(set) var current = ""
        fileprivate(set) var index = 0
        /// Another copy is still running. This one starts after it, or when the user says so.
        fileprivate(set) var isWaiting = false
        /// Copied bytes over the last seconds, for the time that is left.
        private var samples: [(time: Date, bytes: Int64)] = []

        init(_ title: String, count: Int) { self.title = title; self.count = count }

        var isPaused: Bool {
            get { cancellation.isPaused }
            set { cancellation.isPaused = newValue; samples = []; NotificationCenter.default.post(name: FileChanges.activityChanged, object: nil) }
        }

        func startNow() { isWaiting = false }

        /// Between 0 and 1, if it is known how much there is to copy.
        var fraction: Double? {
            let (done, total) = cancellation.progress
            guard let total, total > 0 else { return nil }
            return Double(done) / Double(total)
        }

        fileprivate func sample(at time: Date = .now) {
            guard !isPaused, !isWaiting else { return }
            samples.append((time, cancellation.progress.done))
            samples.removeAll { time.timeIntervalSince($0.time) > 10 }
        }

        /// Nil until the speed can be told.
        var secondsLeft: Double? {
            let (done, total) = cancellation.progress
            guard let total, let first = samples.first, let last = samples.last else { return nil }
            let time = last.time.timeIntervalSince(first.time), bytes = Double(last.bytes - first.bytes)
            return time >= 1.5 && bytes > 0 ? Double(max(0, total - done)) * time / bytes : nil
        }

        /// What it does, and with what.
        var heading: String { current.isEmpty ? title : "\(title): \(current)" }

        /// "1,2 GB of 4 GB, about 2 minutes left"
        var detail: String {
            if isWaiting { return text("Waiting for the copy before it") }
            let (done, total) = cancellation.progress
            var parts: [String] = []
            if let total, total > 0 { parts.append(text("%@ of %@", done.formatted(.byteCount(style: .file)), total.formatted(.byteCount(style: .file)))) }
            if isPaused { parts.append(text("paused")) }
            else if let seconds = secondsLeft { parts.append(text("about %@ left", Self.duration(seconds))) }
            return parts.isEmpty ? current : parts.joined(separator: ", ")
        }

        static func duration(_ seconds: Double) -> String {
            // Rounded, because nobody can know it to the second.
            let rounded = seconds < 60 ? max(5, (seconds / 5).rounded(.up) * 5) : (seconds / 60).rounded(.up) * 60
            let units: Set<Duration.UnitsFormatStyle.Unit> = rounded < 60 ? [.seconds] : [.hours, .minutes]
            return Duration.seconds(rounded).formatted(.units(allowed: units, width: .wide))
        }

        var summary: String {
            if isWaiting { return "\(title): \(detail)" }
            let name = count > 1 ? text("%@ (%lld of %lld): %@", title, Int64(index + 1), Int64(count), current) : "\(title): \(current)"
            return detail == current ? name : "\(title): \(detail)"
        }
    }

    /// Something that was done and can be reversed, back and forth.
    final class Operation {
        let name: String, detail: String, date = Date()
        fileprivate var steps: [FileOperations.Step]
        fileprivate(set) var isUndone = false

        fileprivate init(_ name: String, _ steps: [FileOperations.Step]) {
            self.name = name
            self.steps = steps
            let words = steps.map { step in
                switch step {
                case .created(let url), .changed(let url, _, _): url.lastPathComponent
                case .trashed(let original, _): original.lastPathComponent
                case .moved(let from, let to):
                    from.deletingLastPathComponent().path == to.deletingLastPathComponent().path
                        ? "\(from.lastPathComponent) → \(to.lastPathComponent)"
                        : "\(from.lastPathComponent) → \(to.deletingLastPathComponent().lastPathComponent)"
                }
            }
            detail = words.prefix(3).joined(separator: ", ") + (words.count > 3 ? " " + text("and %lld more", Int64(words.count - 3)) : "")
        }
    }

    /// Oldest first. Empty when switched off in the settings.
    private(set) var history: [Operation] = [] { didSet { NotificationCenter.default.post(name: Self.historyChanged, object: nil) } }

    func clearHistory() { history = [] }

    /// Tests swap this for one with its own Trash.
    var files = FileOperations()
    private(set) var activities: [Activity] = []
    private var undoable: [Operation] = []
    private var redoable: [Operation] = []

    var undoName: String? { undoable.last?.name }
    var redoName: String? { redoable.last?.name }

    // MARK: Operations

    func createFolder(in folder: URL, window: NSWindow?) async -> [URL] {
        let files = files, name = text("New Folder")
        return await change(name, count: 1, window) { _, _ in files.createFolder(in: folder, named: name) }.results
    }

    func makeFile(_ kind: NewFile, in folder: URL, window: NSWindow?) async -> [URL] {
        let files = files, name = text("New File"), contents = kind.contents, file = "\(name).\(kind.ending)"
        return await change(name, count: 1, window) { _, _ in files.makeFile(in: folder, named: file, contents: contents) }.results
    }

    func rename(_ url: URL, to name: String, window: NSWindow?) async -> [URL] {
        let files = files
        return await change(text("Rename"), count: 1, window) { _, _ in files.rename(url, to: name) }.results
    }

    func rename(_ changes: [(url: URL, name: String)], window: NSWindow?) async -> [URL] {
        let files = files
        return await change(text("Rename"), count: changes.count, window) { _, _ in files.rename(changes) }.results
    }

    func moveToTrash(_ urls: [URL], window: NSWindow?) async {
        let files = files
        _ = await change(text("Move to Trash"), count: urls.count, window) { stop, _ in files.moveToTrash(urls, cancellation: stop) }
    }

    /// Puts things from the Trash back where they were. If a name is taken there by now, it asks first and replaces nothing.
    func putBack(_ items: [(trash: URL, original: URL)], window: NSWindow?) async {
        var seen = Set<String>()
        let taken = Set(items.filter { !seen.insert($0.original.path).inserted || FileManager.default.fileExists(atPath: $0.original.path) }.map(\.trash))
        var chosen = items
        if let first = items.first(where: { taken.contains($0.trash) }) {
            let goOn = await confirm(
                taken.count == 1 ? text("“%@” already exists in “%@”.", shown(first.original), FileManager.default.displayName(atPath: first.original.deletingLastPathComponent().path))
                    : text("%lld names are taken by now.", Int64(taken.count)),
                text("Cove can put it back under a new name. The existing item stays as it is."), yes: text("Keep Both"), no: text("Skip"), window: window
            )
            if !goOn { chosen.removeAll { taken.contains($0.trash) } }
        }
        guard !chosen.isEmpty else { return }
        let files = files, list = chosen
        _ = await change(text("Put Back"), count: list.count, window) { stop, _ in files.putBack(list, renaming: !taken.isEmpty, cancellation: stop) }
    }

    /// Moves items to the Trash. Cloud drives have none: there it asks each time, then deletes for good.
    func delete(_ urls: [URL], window: NSWindow?) async {
        let cloud = urls.filter(CloudDrives.holds), others = urls.filter { !CloudDrives.holds($0) }
        if !others.isEmpty { await moveToTrash(others, window: window) }
        guard let first = cloud.first else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = cloud.count == 1 ? text("Permanently delete “%@”?", shown(first)) : text("Permanently delete %lld items?", Int64(cloud.count))
        alert.informativeText = text("Cloud drives have no Trash. Cove can't undo this. Folders are deleted with everything in them.")
        // Escape cancels. No key deletes, that takes a deliberate click.
        alert.addButton(withTitle: text("Cancel")).keyEquivalent = "\u{1b}"
        let delete = alert.addButton(withTitle: text("Delete Permanently"))
        delete.keyEquivalent = ""
        delete.hasDestructiveAction = true
        guard await show(alert, window) == .alertSecondButtonReturn else { return }
        let files = files
        _ = await change(text("Delete Permanently"), count: cloud.count, window) { stop, progress in
            files.deleteForGood(cloud, drives: CloudDrives.place, cancellation: stop, progress: progress)
        }
    }

    func duplicate(_ urls: [URL], window: NSWindow?) async -> [URL] {
        let files = files, word = text("copy")
        return await change(text("Duplicate"), count: urls.count, window) { stop, progress in
            files.duplicate(urls, copyWord: word, cancellation: stop, progress: progress)
        }.results
    }

    /// Copies or moves items into a folder, after asking about every name that is already taken.
    func transfer(_ urls: [URL], to folder: URL, move: Bool, window: NSWindow?) async -> [URL] { await carry(urls, to: folder, move: move, window: window)?.results ?? [] }

    /// Nil if the user cancelled at the question. Skipping everything is an outcome too, only without results.
    func carry(_ urls: [URL], to folder: URL, move: Bool, window: NSWindow?) async -> FileOperations.Outcome? {
        let conflicts = await Background.run { FileOperations.conflicts(urls, in: folder) }
        guard let choices = await ask(about: conflicts, in: folder, window) else { return nil }
        let files = files, word = text("copy")
        let isSlow = await Background.run { FileOperations.takesTime(urls, to: folder, move: move) }
        return await change(text(move ? "Move" : "Copy"), count: urls.count, window, inLine: isSlow) { stop, progress in
            files.transfer(urls, to: folder, move: move, choices: choices, copyWord: word, cancellation: stop, progress: progress)
        }
    }

    // MARK: Archives, tags and permissions

    func compress(_ urls: [URL], window: NSWindow?) async -> [URL] {
        guard let first = urls.first else { return [] }
        let files = files, folder = first.deletingLastPathComponent(), name = urls.count == 1 ? shown(first) : text("Archive")
        // Items from search results may come from several folders. Each folder gets its own archive.
        let here = urls.filter { $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }, others = urls.filter { !here.contains($0) }
        let made = await change(text("Compress"), count: 1, window) { stop, progress in
            progress(0, first)
            return files.compress(here, in: folder, named: name.replacing("/", with: ":"), cancellation: stop)
        }.results
        return others.isEmpty ? made : made + (await compress(others, window: window))
    }

    func extract(_ archives: [URL], window: NSWindow?) async -> [URL] {
        let files = files
        return await change(text("Unpack"), count: archives.count, window) { stop, progress in files.extract(archives, cancellation: stop, progress: progress) }.results
    }

    static let attributesChanged = Notification.Name("CoveAttributesChanged")

    /// Adds a tag to all items, or takes it away if all have it.
    func toggle(_ tag: Tag, on urls: [URL], window: NSWindow?) async {
        let files = files
        _ = await change(text("Tags"), count: urls.count, window) { _, _ in
            let isOnAll = urls.allSatisfy { Tag.of($0).contains(tag) }
            return files.change(urls) { url in
                let tags = Tag.of(url)
                if isOnAll { return .tags(tags.filter { $0 != tag }) }
                return tags.contains(tag) ? nil : .tags(tags + [tag])
            }
        }
    }

    func set(_ attribute: FileOperations.Attribute, on url: URL, window: NSWindow?) async {
        let files = files, name = if case .tags = attribute { text("Tags") } else { text("Change Permissions") }
        _ = await change(name, count: 1, window) { _, _ in files.change([url]) { _ in attribute } }
    }

    func undo(window: NSWindow?) {
        if let operation = undoable.last { toggle(operation, window: window) }
    }

    func redo(window: NSWindow?) {
        if let operation = redoable.last { toggle(operation, window: window) }
    }

    /// Undoes an operation, or does it again if it was undone. Works in any order, and never overwrites anything.
    func toggle(_ operation: Operation, window: NSWindow?) {
        guard undoable.contains(where: { $0 === operation }) || redoable.contains(where: { $0 === operation }) else { return }
        undoable.removeAll { $0 === operation }
        redoable.removeAll { $0 === operation }
        let files = files, steps = operation.steps
        Task {
            let outcome = await run(operation.name, count: 1, window) { _, _ in files.reverse(steps) }
            if outcome.steps.isEmpty {
                // Nothing could be reversed. It stays in the history, but last in line, so it does not block Undo.
                if operation.isUndone { redoable.insert(operation, at: 0) } else { undoable.insert(operation, at: 0) }
            } else {
                operation.steps = outcome.steps
                operation.isUndone.toggle()
                if operation.isUndone { redoable.append(operation) } else { undoable.append(operation) }
            }
            NotificationCenter.default.post(name: Self.historyChanged, object: nil)
            await report(outcome.failures, of: operation.name, window)
        }
    }

    // MARK: Running

    typealias Work = @Sendable (FileOperations.Cancellation, @escaping @Sendable (Int, URL) -> Void) -> FileOperations.Outcome

    private func change(_ name: String, count: Int, _ window: NSWindow?, inLine: Bool = false, work: @escaping Work) async -> FileOperations.Outcome {
        let outcome = await run(name, count: count, window, inLine: inLine, work: work)
        if !outcome.steps.isEmpty {
            let operation = Operation(name, outcome.steps)
            undoable.append(operation)
            // What was undone and then replaced by something new cannot be redone, so it leaves the history too.
            let dropped = redoable
            redoable.removeAll()
            if Settings.keepsHistory { history = (history.filter { entry in !dropped.contains { $0 === entry } } + [operation]).suffix(200) }
        }
        await report(outcome.failures, of: name, window)
        return outcome
    }

    /// Big copies run one after another, because a disk is slower when it does several at once.
    private var line: [Activity] = []

    func run(_ name: String, count: Int, _ window: NSWindow?, inLine: Bool = false, work: @escaping Work) async -> FileOperations.Outcome {
        let activity = Activity(name, count: count)
        activities.append(activity)
        if inLine {
            activity.isWaiting = !line.isEmpty
            line.append(activity)
        }
        defer { line.removeAll { $0 === activity } }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard activities.contains(where: { $0 === activity }) else { return }
            activity.isVisible = true
            NotificationCenter.default.post(name: Self.activityChanged, object: nil)
            // Keeps the progress and the time left up to date.
            while activities.contains(where: { $0 === activity }) {
                activity.sample()
                try? await Task.sleep(for: .milliseconds(500))
                NotificationCenter.default.post(name: Self.activityChanged, object: nil)
            }
        }
        let stop = activity.cancellation
        while activity.isWaiting, !stop.isCancelled {
            if line.first === activity { activity.isWaiting = false } else { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let outcome = await Background.run {
            work(stop) { index, url in
                let current = url.lastPathComponent
                Task { @MainActor in
                    activity.index = index
                    activity.current = current
                    if activity.isVisible { NotificationCenter.default.post(name: Self.activityChanged, object: nil) }
                }
            }
        }
        activities.removeAll { $0 === activity }
        NotificationCenter.default.post(name: Self.activityChanged, object: nil)
        TrashNotes.add(outcome.steps)
        // The files are the same ones, only their looks changed.
        if outcome.steps.contains(where: { if case .changed = $0 { true } else { false } }) { NotificationCenter.default.post(name: Self.attributesChanged, object: nil) }
        NotificationCenter.default.post(name: Self.didFinish, object: nil)
        return outcome
    }

    // MARK: Talking to the user

    /// Returns nil if the user cancelled, in which case nothing happens at all.
    private func ask(about conflicts: [URL], in folder: URL, _ window: NSWindow?) async -> [URL: FileOperations.Choice]? {
        var choices: [URL: FileOperations.Choice] = [:]
        for (index, url) in conflicts.enumerated() {
            let left = conflicts.count - index - 1
            let alert = NSAlert()
            alert.messageText = text("“%@” already exists in “%@”.", shown(url), FileManager.default.displayName(atPath: folder.path))
            alert.informativeText = text("If you replace it, the existing item goes to the Trash.")
            alert.addButton(withTitle: text("Keep Both"))
            alert.addButton(withTitle: text("Replace"))
            alert.addButton(withTitle: text("Skip"))
            alert.addButton(withTitle: text("Cancel")).keyEquivalent = "\u{1b}"
            if left > 0 {
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = text("Do the same for all other items")
            }
            let choice: FileOperations.Choice
            switch await show(alert, window) {
            case .alertFirstButtonReturn: choice = .keepBoth
            case .alertSecondButtonReturn: choice = .replace
            case .alertThirdButtonReturn: choice = .skip
            default: return nil
            }
            if alert.suppressionButton?.state == .on, left > 0 {
                for other in conflicts[index...] { choices[other] = choice }
                return choices
            }
            choices[url] = choice
        }
        return choices
    }

    func confirm(_ question: String, _ detail: String, yes: String, no: String, window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = detail
        alert.addButton(withTitle: no)
        alert.addButton(withTitle: yes)
        return await show(alert, window) == .alertSecondButtonReturn
    }

    /// Says that something did not work, and why.
    func tell(_ problem: String, _ error: any Error, window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = problem
        alert.informativeText = explain(error)
        _ = await show(alert, window)
    }

    private func report(_ failures: [FileOperations.Failure], of name: String, _ window: NSWindow?) async {
        guard let first = failures.first else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if failures.count == 1 {
            alert.messageText = text("“%@” did not work for “%@”.", name, shown(first.url))
            alert.informativeText = explain(first.error)
        } else {
            alert.messageText = text("“%@” did not work for %lld items.", name, Int64(failures.count))
            var lines = failures.prefix(5).map { "\(shown($0.url)): \(explain($0.error))" }
            if failures.count > 5 { lines.append("…") }
            alert.informativeText = lines.joined(separator: "\n")
        }
        _ = await show(alert, window)
    }

    /// Tests answer here in place of the user.
    var answer: ((NSAlert) -> NSApplication.ModalResponse)?

    func show(_ alert: NSAlert, _ window: NSWindow?) async -> NSApplication.ModalResponse {
        if let answer { return answer(alert) }
        if let window, window.isVisible { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    private func shown(_ url: URL) -> String { url.lastPathComponent.replacing(":", with: "/") }

    private func explain(_ error: any Error) -> String {
        guard let problem = error as? FileOperations.Problem else { return error.localizedDescription }
        return switch problem {
        case .intoItself: text("A folder cannot be placed inside itself.")
        case .wouldReplaceItsOwnFolder: text("The item is inside the folder it would replace.")
        case .originalKept: text("It was copied, but the original could not be moved to the Trash and is still there.")
        case .nameTaken: text("That name is already taken.")
        case .nameEmpty: text("The name cannot be empty.")
        case .nameTooLong: text("The name is too long.")
        case .notOnCloudDrive: text("The item is not on a connected cloud drive, so it was not deleted.")
        case .changedMeanwhile: text("Another program has changed this file.")
        case .archiveUnreadable: text("The archive could not be read or written. It may be damaged or protected with a password, or the disk may be full.")
        case .nameNotAllowed: text("The name contains something that is not allowed, such as a colon.")
        }
    }
}
