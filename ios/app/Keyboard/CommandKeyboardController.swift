import UIKit

// What both keyboards share: the engine on its one thread, the document proxy,
// memory marks, and a command channel through the text field so runs need no one
// at the phone. A subclass only supplies the keys and draws the candidates:
//   Keyboard/KeyboardViewController.swift          plain UIKit, the floor
//   KeyboardSwiftUI/KeyboardViewController.swift   言泉, in the style of iOS's pinyin keyboard

/// One thread that outlives the engine, as cassotis_core.h demands. A serial
/// DispatchQueue would hop between pool threads.
///
/// Besides the jobs, one idle job: the poll that brings the character LM's
/// ranking for the last key (char_lm_deferred). It runs only when no job
/// waits, so keys typed quickly never wait for the model, and a newer one
/// replaces it.
final class EngineThread {
  private let condition = NSCondition()
  // Store work items rather than converting escaping closures on each dequeue.
  // The latter retained a Swift closure context per key in release builds.
  private var jobs: [DispatchWorkItem] = []
  private var idle: DispatchWorkItem?
  private var later: [DispatchWorkItem] = []
  private var idleTicket: UInt64 = 0
  private var inputVersion: UInt64 = 0
  private var idleInterrupted = false
  private var thread: Thread?

  init() {
    let thread = Thread { [unowned self] in self.loop() }
    thread.stackSize = 4 << 20
    thread.qualityOfService = .userInteractive
    thread.name = "cassotis.engine"
    self.thread = thread
    thread.start()
  }

  /// interruptsPoll: a key that edits the composition cuts a running poll
  /// short (cassotis_core_interrupt), since it will rebuild the candidates
  /// anyway. Other work, a commit above all, waits for the poll, so that what
  /// it commits is what the model ranked.
  func run(interruptsPoll: Bool = false, _ job: @escaping () -> Void) {
    condition.lock()
    jobs.append(DispatchWorkItem(block: job))
    let ticket = idleTicket
    let interrupt = interruptsPoll && ticket != 0 && !idleInterrupted
    if interrupt { idleInterrupted = true }
    condition.signal()
    condition.unlock()
    if interrupt { EngineBridge.interruptPoll(ticket) }
  }

  func nextInput() -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    inputVersion &+= 1
    idle = nil
    return inputVersion
  }

  func invalidateInput(_ version: UInt64) {
    condition.lock()
    if inputVersion == version { inputVersion &+= 1; idle = nil }
    condition.unlock()
  }

  func isCurrent(_ version: UInt64) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return inputVersion == version
  }

  func runWhenIdle(_ version: UInt64, _ job: @escaping () -> Void) {
    condition.lock()
    guard inputVersion == version else { condition.unlock(); return }
    idle = DispatchWorkItem(block: job)
    condition.signal()
    condition.unlock()
  }

  /// Lowest priority, after the poll: reading more candidates for a list the user
  /// scrolls, so that neither keys nor the model's ranking wait for it.
  func runAfterIdle(_ job: @escaping () -> Void) {
    condition.lock()
    later.append(DispatchWorkItem(block: job))
    condition.signal()
    condition.unlock()
  }

  /// Forgets a poll that has not started; one that runs is interrupted instead.
  func dropIdle() {
    condition.lock()
    idle = nil
    condition.unlock()
  }

  /// On the engine thread, in the idle job: whether a key interrupted it.
  func idleWasInterrupted() -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return idleInterrupted
  }

  private func loop() {
    while true {
      condition.lock()
      while jobs.isEmpty && idle == nil && later.isEmpty { condition.wait() }
      let job: DispatchWorkItem
      var isIdle = false
      if !jobs.isEmpty {
        job = jobs.removeFirst()
      } else if let poll = idle {
        job = poll
        idle = nil
        isIdle = true
        idleTicket = EngineBridge.beginPoll()
        idleInterrupted = false
      } else {
        job = later.removeFirst()
      }
      condition.unlock()
      autoreleasepool { job.perform() }
      if isIdle {
        condition.lock()
        EngineBridge.endPoll(idleTicket)
        idleTicket = 0
        condition.unlock()
      }
    }
  }
}

private struct Mark {
  let name: String
  let footprint: UInt64
  let peak: UInt64
  let available: UInt64
}

class CommandKeyboardController: UIInputViewController {
  static let thread = EngineThread()
  static let engine = EngineBridge()
  private static var engineState = 0  // 0 closed, 1 opening, 2 open, 3 failed
  private static var engineError = ""
  private static var openUserDictionary = ""
  private static var isolatedLearning = false
  private static var marks: [Mark] = []

  private var pollTimer: Timer?
  private var running = false
  private(set) var preedit = ""
  /// The last result drawn, for mode=type's report.
  private var lastResult = CassotisKeyResult()
  /// The list on screen: the result's candidates, then what scrolling read.
  private(set) var shownCandidates: [String] = []
  private var shownChoices: [CassotisCandidateChoice] = []
  private var drawnInputSequence: UInt64 = 0
  private(set) var candidateGeneration = 0
  private static let predictionContextLimit = 64
  private var predictionEpoch: UInt64 = 1
  private var inputSequence: UInt64 = 1
  private var predictionToken: UInt64 = 0
  private var pendingChoice: UInt64 = 0
  private var appendAfterHostRefresh: (() -> Void)?
  private var refreshWillChange = false
  private var refreshReplies = 0
  private var confirmingSingleReply = false
  // A web editor has a UI process and a page process. Its first reply can be
  // the UI process's old context; qualify the active document before a choice.
  private var sampledDocument: String?
  private enum HostReplyPattern { case unknown, single, deferred }
  private var hostReplies: HostReplyPattern = .unknown
  private var sample: ContextSample?
  private final class ContextSample {
    let document: String
    let body: String
    let mayRetry: Bool
    let completion: () -> Void
    var sawWill = false
    var sawProjectedStart = false
    var replies = 0

    init(document: String, body: String, mayRetry: Bool, completion: @escaping () -> Void) {
      self.document = document
      self.body = body
      self.mayRetry = mayRetry
      self.completion = completion
    }
  }
  private var afterChoice: [() -> Void] = []
  // Capture both sides before the first marked character. Notes keeps the
  // preceding paragraph and its newline in the same text input document.
  private struct PredictionField {
    let document: String
    var before: String
    let after: String
    // Notes varies the number of preceding sentences it exposes. Retain the
    // longest known prefix and the shortest one confirmed by the editor.
    var visibleBefore: String
    var committed = ""

    func precedingText(in left: String, body: String) -> Substring? {
      guard left.hasSuffix(body) else { return nil }
      let preceding = left.dropLast(body.count)
      return before.hasSuffix(preceding) ? preceding : nil
    }

    func isProjectedStart(_ proxy: UITextDocumentProxy, body: String) -> Bool {
      guard (proxy.documentContextBeforeInput ?? "").isEmpty else { return false }
      let right = proxy.documentContextAfterInput ?? ""
      let whole = before + body + after
      if right == whole { return true }
      // At the projected start, Notes can expose only the first paragraph.
      // An empty first paragraph also reports an empty document at that point.
      guard let newline = whole.firstIndex(where: \.isNewline) else { return false }
      return right == whole[..<newline] && (!right.isEmpty || !proxy.hasText)
    }
  }
  private var predictionField: PredictionField?
  private var predictionMutating = false
  // The first key can arrive before the engine has read its preference.
  // Capture its field before composition so the first word can start a chain.
  private static var predictionEnabled: Bool?
  var showingPrediction: Bool { lastResult.predictionMode == 2 }

  func updatePredictionSetting(_ on: Bool) {
    Self.predictionEnabled = on
    if !on { abandonPrediction() }
  }

  // Read the nullable Objective-C result without bridging a disappearing field to UUID.
  func predictionDocumentID() -> String? {
    let selector = NSSelectorFromString("documentIdentifier")
    guard let proxy = textDocumentProxy as? NSObject, proxy.responds(to: selector),
      let id = proxy.perform(selector)?.takeUnretainedValue() as? NSUUID else { return nil }
    return id.uuidString
  }

  private func capturePredictionField() -> PredictionField? {
    let proxy = textDocumentProxy
    guard let id = predictionDocumentID(), (proxy.selectedText ?? "").isEmpty else { return nil }
    let before = proxy.documentContextBeforeInput ?? ""
    let after = proxy.documentContextAfterInput ?? ""
    guard !proxy.hasText || !before.isEmpty || !after.isEmpty else { return nil }
    let blankLine = (before.isEmpty || before.last?.isNewline == true)
      && (after.isEmpty || after.first?.isNewline == true)
    guard blankLine || before.utf16.count + after.utf16.count <= Self.predictionContextLimit else { return nil }
    return PredictionField(document: id, before: before, after: after, visibleBefore: before)
  }

  private func positionMatches(_ body: String) -> Bool {
    let proxy = textDocumentProxy
    guard body.utf16.count <= Self.predictionContextLimit, let field = predictionField,
      field.document == predictionDocumentID(), (proxy.selectedText ?? "").isEmpty else { return false }
    guard (proxy.documentContextAfterInput ?? "") == field.after,
      let preceding = field.precedingText(in: proxy.documentContextBeforeInput ?? "", body: body),
      preceding.hasSuffix(field.visibleBefore) else { return false }
    return !field.before.isEmpty || !body.isEmpty || !field.after.isEmpty || !proxy.hasText
  }

  private func observeCommittedPosition(_ body: String, hostReply: Bool = false) -> Bool {
    if positionMatches(body) { return true }
    let proxy = textDocumentProxy
    guard !body.isEmpty, let field = predictionField, field.before.last?.isNewline == true,
      field.document == predictionDocumentID(), (proxy.selectedText ?? "").isEmpty,
      (proxy.documentContextAfterInput ?? "") == field.after,
      let left = proxy.documentContextBeforeInput, left.hasSuffix(body) else { return false }
    let prefix = left.dropLast(body.count)
    if field.visibleBefore.hasSuffix(prefix) {
      if hostReply { predictionField?.visibleBefore = String(prefix) }
      return true
    }
    // Switching keyboards on an empty line can initially expose only the
    // newline. After our next write Notes may reveal complete earlier lines.
    guard prefix.hasSuffix(field.before) else { return false }
    if hostReply { predictionField?.before = String(prefix) }
    return true
  }

  private func cancelToken(_ token: UInt64) {
    guard token != 0, Self.engineState == 2 else { return }
    let epoch = predictionEpoch, sequence = inputSequence
    Self.thread.run { Self.engine.cancelPrediction(token, epoch: epoch, sequence: sequence) }
  }

  private func hidePrediction() {
    cancelToken(predictionToken)
    predictionToken = 0
    if showingPrediction {
      lastResult = CassotisKeyResult()
      candidateGeneration &+= 1
      shownCandidates = []
      shownChoices = []
      showCandidates([], preedit: "", selected: -1, more: false)
    }
  }

  func abandonPrediction() {
    Self.thread.invalidateInput(pollVersion)
    sample = nil
    hidePrediction()
    predictionEpoch &+= 1
    predictionField = nil
    finishChoice()
  }

  private func finishChoice() {
    appendAfterHostRefresh = nil
    refreshWillChange = false
    refreshReplies = 0
    confirmingSingleReply = false
    pendingChoice = 0
    let events = afterChoice
    afterChoice.removeAll()
    for event in events { event() }
  }

  private func deferForChoice(_ event: @escaping () -> Void) -> Bool {
    guard pendingChoice != 0 else { return false }
    let id = predictionDocumentID()
    afterChoice.append { [weak self] in
      guard let self, let id, id == self.predictionDocumentID(), self.viewIfLoaded?.window != nil else { return }
      event()
    }
    return true
  }

  @discardableResult
  private func beginPredictionInput() -> UInt64 {
    sample = nil
    pollVersion = Self.thread.nextInput()
    inputSequence &+= 1
    hidePrediction()
    if Self.predictionEnabled != false && preedit.isEmpty && speculations.isEmpty {
      if let field = predictionField, !positionMatches(field.committed) { predictionField = nil }
      if predictionField == nil { predictionField = capturePredictionField() }
    }
    return inputSequence
  }

  private func checkPredictionPosition() {
    guard !predictionMutating, predictionToken != 0 || pendingChoice != 0 else { return }
    // While UIKit awaits the host, the proxy can temporarily project the requested cursor move.
    if (sample != nil || appendAfterHostRefresh != nil),
      let field = predictionField, field.document == predictionDocumentID() { return }
    if let field = predictionField, positionMatches(field.committed) { return }
    abandonPrediction()
  }

  override func textWillChange(_ textInput: UITextInput?) {
    super.textWillChange(textInput)
    if !predictionMutating, let sample {
      guard !sample.sawWill else { abandonPrediction(); return }
      sample.sawWill = true
      if sample.replies == 0, let field = predictionField {
        sample.sawProjectedStart = field.isProjectedStart(textDocumentProxy, body: sample.body)
      }
      return
    }
    if !predictionMutating, appendAfterHostRefresh != nil {
      if refreshWillChange { abandonPrediction() } else { refreshWillChange = true }
      return
    }
    // At "will change" the proxy can still report the old, perfectly matching
    // text. A published list must be invalidated before an external edit.
    if !predictionMutating && (showingPrediction || pendingChoice != 0) { abandonPrediction() }
  }

  override func selectionWillChange(_ textInput: UITextInput?) {
    super.selectionWillChange(textInput)
    if !predictionMutating && (showingPrediction || pendingChoice != 0 || sample != nil) { abandonPrediction() }
  }

  override func textDidChange(_ textInput: UITextInput?) {
    super.textDidChange(textInput)
    if !predictionMutating, let sample {
      guard sample.sawWill, sample.document == predictionDocumentID(),
        (textDocumentProxy.selectedText ?? "").isEmpty else { abandonPrediction(); return }
      sample.sawWill = false
      sample.replies += 1
      let count = sample.replies
      let matches = observeCommittedPosition(sample.body, hostReply: true)
      if count >= 2 || !matches {
        // Some hosts return the UI's pre-commit snapshot before the page replies.
        hostReplies = .deferred
      }
      let quiet: DispatchTimeInterval = count >= 2 ? .milliseconds(9) : .milliseconds(26)
      DispatchQueue.main.asyncAfter(deadline: .now() + quiet) { [weak self] in
        if sample.replies == count { self?.finishSample(sample) }
      }
      return
    }
    if !predictionMutating, let append = appendAfterHostRefresh {
      // UIKit can still expose the previous snapshot in textWillChange.
      guard refreshWillChange, let field = predictionField, positionMatches(field.committed) else {
        abandonPrediction()
        return
      }
      refreshWillChange = false
      refreshReplies += 1
      if hostReplies != .single {
        guard refreshReplies >= 2 else { return }
        hostReplies = .deferred
      } else if !confirmingSingleReply && refreshReplies == 1 {
        // A single-reply field must independently confirm the same snapshot twice.
        // Additional replies to the first request reveal a deferred editor.
        let token = pendingChoice
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { [weak self] in
          guard let self, self.pendingChoice == token, self.appendAfterHostRefresh != nil,
            !self.refreshWillChange, self.refreshReplies == 1 else { return }
          self.confirmingSingleReply = true
          self.refreshReplies = 0
          self.requestHostContext()
        }
        return
      } else if !confirmingSingleReply {
        hostReplies = .deferred
      }
      appendAfterHostRefresh = nil
      DispatchQueue.main.async(execute: append)
      return
    }
    if !predictionMutating && (showingPrediction || pendingChoice != 0) { abandonPrediction() }
    else { checkPredictionPosition() }
  }

  override func selectionDidChange(_ textInput: UITextInput?) {
    super.selectionDidChange(textInput)
    if !predictionMutating && (showingPrediction || pendingChoice != 0 || sample != nil) { abandonPrediction() }
    else { checkPredictionPosition() }
  }

  private func requestHostContext() {
    // A zero displacement can be answered by the extension's own cached proxy.
    // Reject an out-of-bounds position even after an unreported long replacement.
    textDocumentProxy.adjustTextPosition(byCharacterOffset: -Int(Int32.max))
  }

  private func sampleHost(body: String, retry: Bool = true, completion: @escaping () -> Void) {
    guard let doc = predictionField?.document, doc == predictionDocumentID() else { return }
    if sampledDocument != doc {
      sampledDocument = doc
      hostReplies = .unknown
    }
    let next = ContextSample(document: doc, body: body, mayRetry: retry, completion: completion)
    sample = next
    requestHostContext()
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(130)) { [weak self] in
      guard let self, self.sample === next else { return }
      self.finishSample(next)
    }
  }

  private func finishSample(_ done: ContextSample) {
    guard sample === done else { return }
    sample = nil
    guard done.document == predictionDocumentID(), !done.sawWill else { abandonPrediction(); return }
    guard done.replies > 0, positionMatches(done.body) else {
      if done.mayRetry { sampleHost(body: done.body, retry: false, completion: done.completion) }
      else { abandonPrediction() }
      return
    }
    if hostReplies != .deferred, done.replies == 1, done.sawProjectedStart { hostReplies = .single }
    done.completion()
  }

  private func observe(_ result: CassotisKeyResult, sequence: UInt64, retry: Bool = true) {
    guard Self.predictionEnabled == true, sequence == inputSequence, predictionToken == result.predictionToken,
      let body = predictionField?.committed else { return }
    guard observeCommittedPosition(body) else {
      if retry {
        DispatchQueue.main.async { self.observe(result, sequence: sequence, retry: false) }
      } else { abandonPrediction() }
      return
    }
    let epoch = predictionEpoch, token = predictionToken
    let observedAt = measuring ? ProcessInfo.processInfo.systemUptime : 0
    Self.thread.run {
      let list = Self.engine.observePrediction(token, epoch: epoch, sequence: sequence, leftText: body)
      DispatchQueue.main.async {
        guard self.predictionEpoch == epoch, self.predictionToken == token, self.inputSequence == sequence,
          self.observeCommittedPosition(body) else { return }
        guard list.predictionMode == 2 else { self.hidePrediction(); return }
        // With surrounding text, the proxy can still show our optimistic
        // insertion until the editor replies with its new paragraph window.
        if let field = self.predictionField, field.before.isEmpty && field.after.isEmpty,
          self.sampledDocument == field.document && self.hostReplies == .single {
          self.publishPrediction(list, observedAt: observedAt)
          return
        }
        // Let the ordinary marked-text commit reach the editor before sampling it.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15)) {
          guard self.predictionEpoch == epoch, self.predictionToken == token, self.inputSequence == sequence else { return }
          self.sampleHost(body: body) { [weak self] in
            guard let self, self.predictionEpoch == epoch, self.predictionToken == token,
              self.inputSequence == sequence, self.positionMatches(body) else { return }
            self.publishPrediction(list, observedAt: observedAt)
          }
        }
      }
    }
  }

  private func publishPrediction(_ list: CassotisKeyResult, observedAt: Double) {
    apply(list)
    if measuring {
      let now = ProcessInfo.processInfo.systemUptime
      predictionObserveTimes.append((now - observedAt) * 1000)
      if let tap = predictionTapTime { predictionDrawTimes.append((now - tap) * 1000) }
      predictionTapTime = nil
    }
  }

  private func choosePrediction(_ index: Int) {
    guard pendingChoice == 0, showingPrediction, shownCandidates.indices.contains(index),
      let body = predictionField?.committed, positionMatches(body) else { abandonPrediction(); return }
    let item = shownCandidates[index], token = lastResult.predictionToken, revision = lastResult.revision
    let epoch = predictionEpoch
    pollVersion = Self.thread.nextInput()
    inputSequence &+= 1
    let sequence = inputSequence
    if measuring { predictionTapTime = ProcessInfo.processInfo.systemUptime }
    let deadline = DispatchTime.now() + .milliseconds(100)
    pendingChoice = token
    // Consume the displayed list before dispatch. Repeated taps cannot select another item.
    predictionToken = 0
    hidePrediction()
    DispatchQueue.main.asyncAfter(deadline: deadline) {
      if self.pendingChoice == token { self.cancelToken(token); self.abandonPrediction() }
    }
    Self.thread.run {
      let choice = Self.engine.choosePrediction(token, epoch: epoch, sequence: sequence,
        revision: revision, slot: Int32(index), expected: item)
      DispatchQueue.main.async {
        guard self.pendingChoice == token, self.predictionEpoch == epoch else {
          self.cancelToken(choice.predictionToken)
          return
        }
        guard DispatchTime.now() < deadline, choice.predictionMode == 3, choice.commit == item,
          self.positionMatches(body) else {
          self.cancelToken(choice.predictionToken)
          self.abandonPrediction()
          return
        }
        self.predictionToken = choice.predictionToken
        self.appendAfterHostRefresh = { [weak self] in
          guard let self, self.pendingChoice == token, self.predictionEpoch == epoch else { return }
          guard DispatchTime.now() < deadline, self.positionMatches(body) else {
            self.abandonPrediction()
            return
          }
          self.appendConfirmedPrediction(choice, after: body, sequence: sequence)
        }
        self.requestHostContext()
      }
    }
  }

  private func appendConfirmedPrediction(_ choice: CassotisKeyResult, after body: String, sequence: UInt64) {
    let token = pendingChoice
    predictionMutating = true
    predictionField?.committed = body + choice.commit
    textDocumentProxy.insertText(choice.commit)
    predictionMutating = false
    documentDidChange()
    observe(choice, sequence: sequence)
    // Keep a following key behind this write until the host can be read back.
    if predictionField.map({ positionMatches($0.committed) }) == true { finishChoice() }
    else { DispatchQueue.main.async { if self.pendingChoice == token { self.finishChoice() } } }
  }

  /// Where dict_sc.db, schema.sql and corpus.tsv live for this extension.
  var resourceDirectory: String { Bundle.main.resourcePath ?? "" }
  /// Whether the engine has opened (it opens with the first key).
  var engineIsOpen: Bool { Self.engineState == 2 }

  func buildKeyboard() {}
  func learningDictionaryOpened() {}
  /// more: further pages follow, which loadCandidates reads when the list scrolls.
  /// selected: the highlighted one, which space takes (-1 for none).
  func showCandidates(_ candidates: [String], preedit: String, selected: Int, more: Bool) {}
  /// The next part of the list on screen; end: there is nothing after it.
  func appendCandidates(_ candidates: [String], end: Bool) {}
  /// The engine's one Tab completion for what is composed, or "" (acceptCompletion
  /// takes it). predicted: text the engine guessed, drawn in the accent colour.
  func showCompletion(_ text: String, predicted: Bool) {}
  /// The keyboard just changed the document (committed, deleted, inserted): the
  /// SwiftUI keyboard records it for undo.
  func documentDidChange() {}
  /// A cursor key the engine left alone: move in the document (ArrowLeft, ArrowRight,
  /// ArrowUp, ArrowDown, Home, End). The plain keyboard has no such keys.
  func moveCursor(_ code: String) {}
  /// mode=type's {…} tokens that only a subclass can carry out; true when handled.
  func typeCommand(_ token: String) -> Bool { false }
  /// What a subclass adds to mode=type's report.
  func typeReport() -> [String: Any] { [:] }
  static func mark(_ name: String) {
    marks.append(
      Mark(
        name: name, footprint: EngineBridge.footprint(), peak: EngineBridge.footprintPeak(),
        available: EngineBridge.available()))
  }

  static var dataDirectory: String {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let folder = base.appendingPathComponent("Cassotis", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.path
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    Self.mark("viewDidLoad")
    buildKeyboard()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    Self.mark("viewDidAppear")
    pollTimer?.invalidate()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      self?.checkPredictionPosition()
      self?.pollCommand()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    sampledDocument = nil
    afterChoice.removeAll()
    abandonPrediction()
    super.viewWillDisappear(animated)
    pollTimer?.invalidate()
    pollTimer = nil
  }

  override func didReceiveMemoryWarning() {
    super.didReceiveMemoryWarning()
    Self.mark("memoryWarning")
    Self.thread.run { Self.engine.trim(1) }
  }

  /// The engine opens with the first key, not with the view: selecting a keyboard
  /// starts the extension before the user types, and a run must set its policy first.
  /// Typing learns (user_dict.db in this extension's container, which needs no Full
  /// Access); a measurement run opens the engine first and decides for itself.
  func withEngine(options: [String: String] = [:], learning: Bool = true,
    interruptsPoll: Bool = false, _ work: @escaping () -> Void)
  {
    if Self.engineState == 2 {
      Self.thread.run(interruptsPoll: interruptsPoll, work)
      return
    }
    guard Self.engineState == 0 else {
      Self.thread.run { if Self.engineState == 2 { work() } }
      return
    }
    Self.engineState = 1
    EngineBridge.applyMemoryPolicy(options)
    let resources = resourceDirectory
    let isolated = options["testdata"] == "isolated"
    let data = isolated
      ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
      : Self.dataDirectory
    // Typing opens with no options and gets the mode it left; a run starts in
    // Chinese, whatever the phone was last used for.
    let mode = options.isEmpty ? Self.rememberedMode : 0
    Self.thread.run {
      if isolated {
        do { try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true) }
        catch { Self.engineError = error.localizedDescription; Self.engineState = 3; return }
      }
      let dictionary = resources + "/dict_sc.db"
      let user = learning ? data + "/user_dict.db" : ""
      if let error = Self.engine.openDictionary(
        dictionary, userDictionary: user, resources: resources, data: data)
      {
        Self.engineError = error
        Self.engineState = 3
        NSLog("engine open failed: %@", error)
        return
      }
      Self.openUserDictionary = user
      Self.isolatedLearning = isolated
      Self.engineState = 2
      if let settings = Self.engine.settings() {
        DispatchQueue.main.async { self.updatePredictionSetting(settings.predictionEnabled) }
      }
      if learning && !isolated { DispatchQueue.main.async { self.learningDictionaryOpened() } }
      if mode != 0 { Self.engine.setInputMode(Int32(mode)) }
      Self.mark("engineOpen")
      NSLog("cassotis engine open, footprint %.1f MB", Double(EngineBridge.footprint()) / 1_048_576)
      work()
    }
  }

  // MARK: - Typing

  /// The text before the caret as the engine wants it: the last 1024 UTF-16 units,
  /// as on macOS, without half a surrogate pair. Read only while nothing is marked,
  /// so the composition is not part of it; nil when the host reports nothing.
  private func leftContext() -> String? {
    guard let text = textDocumentProxy.documentContextBeforeInput else { return nil }
    let units = text as NSString
    guard units.length > 1024 else { return text }
    var start = units.length - 1024
    if CFStringIsSurrogateLowCharacter(units.character(at: start)) { start += 1 }
    return units.substring(from: start)
  }

  /// What a key sends before itself: the left context, when this key may start a
  /// composition. The engine thread checks again, since keys still queued there
  /// may have opened one that the main thread has not drawn yet.
  private func contextForKey() -> (sync: Bool, text: String?) {
    preedit.isEmpty ? (true, leftContext()) : (false, nil)
  }

  private static func syncContext(_ context: (sync: Bool, text: String?)) {
    if context.sync && !engine.composing { engine.setLeftContext(context.text) }
  }

  func pressText(_ text: String) {
    if deferForChoice({ self.pressText(text) }) { return }
    let sequence = beginPredictionInput()
    let version = pollVersion
    // A pinyin letter edits the composition; punctuation commits.
    let edits = text.count == 1 && text.unicodeScalars.allSatisfy {
      ("a"..."z").contains($0) || $0 == "'"
    }
    let digit = text.count == 1 && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    let context = contextForKey()
    let preceding = text == "." && preedit.isEmpty ? precedingDigit() : 0
    let sentAt = ProcessInfo.processInfo.systemUptime  // the key's release, for mode=type's measure
    let measure = measuring && Self.isPinyinLetter(text)
    withEngine(interruptsPoll: edits) {
      Self.syncContext(context)
      // A digit typed on screen is a digit: the composition is committed first
      // instead of the digit picking a candidate as on a hardware keyboard.
      if digit && Self.engine.digitsSelect, let committed = Self.engine.commitComposition() {
        DispatchQueue.main.async { self.apply(committed) }
      }
      var result = Self.engine.pressText(text, precedingDigit: preceding)
      // What the engine passes on (English mode, say) the keyboard types itself,
      // as macOS leaves it to the application; anything composed goes first.
      let passThrough = !result.handled && result.commit.isEmpty
      if passThrough && Self.engine.composing, let committed = Self.engine.commitComposition() {
        result = committed
      }
      DispatchQueue.main.async {
        self.apply(result, sequence: sequence)
        if passThrough {
          self.textDocumentProxy.insertText(text)
          self.documentDidChange()
        }
        if measure { self.recordRelease(sentAt, sequence: sequence) }
      }
      if result.pending { self.pollWhenIdle(version) }
    }
  }

  /// The ASCII digit right before the caret, for '.' after a number; full-width
  /// digits count as theirs. 0 when there is none.
  private func precedingDigit() -> UInt16 {
    guard let last = textDocumentProxy.documentContextBeforeInput?.unicodeScalars.last else {
      return 0
    }
    if ("0"..."9").contains(last) { return UInt16(last.value) }
    if (0xFF10...0xFF19).contains(last.value) { return UInt16(last.value - 0xFF10 + 0x30) }
    return 0
  }

  /// Decide from the list visible at the tap, before a space might have to wait
  /// for an earlier candidate selection to finish.
  func pressSpace() {
    if showingPrediction {
      choosePrediction(0)
    } else {
      pressSpecial(5, fallback: " ")
    }
  }

  /// otherwise: what to do on the main thread when the engine passes the key on and
  /// there is no fallback text (backspace deletes from the field).
  func pressSpecial(_ code: UInt16, fallback: String?, otherwise: (() -> Void)? = nil) {
    if deferForChoice({ self.pressSpecial(code, fallback: fallback, otherwise: otherwise) }) { return }
    let sequence = beginPredictionInput()
    let version = pollVersion
    if measuring && code == 5 { predictionTapTime = ProcessInfo.processInfo.systemUptime }
    let context = contextForKey()
    withEngine(interruptsPoll: code == 1) {  // 1: backspace
      Self.syncContext(context)
      let result = Self.engine.pressSpecial(code)
      // Space or return with nothing composed: the engine leaves it to the field.
      let passThrough = !result.handled && result.commit.isEmpty && result.preedit.isEmpty
      DispatchQueue.main.async {
        self.apply(result, sequence: sequence)
        if passThrough {
          if let fallback {
            self.textDocumentProxy.insertText(fallback)
            self.documentDidChange()
          } else {
            otherwise?()
          }
        }
      }
      if result.pending { self.pollWhenIdle(version) }
    }
  }

  /// A cursor key (special 7–12): it moves within the composition while there is
  /// one and the engine takes it; otherwise it moves the caret in the document.
  func pressCursorKey(_ code: String) {
    abandonPrediction()
    let specials: [String: UInt16] = [
      "ArrowLeft": 7, "ArrowRight": 8, "ArrowUp": 9, "ArrowDown": 10, "Home": 11, "End": 12,
    ]
    guard let special = specials[code], !preedit.isEmpty, Self.engineState == 2 else {
      moveCursor(code)
      return
    }
    withEngine {
      let result = Self.engine.pressSpecial(special)
      DispatchQueue.main.async {
        if result.handled { self.apply(result) } else { self.moveCursor(code) }
      }
    }
  }

  /// Forgets the composition without touching the document, which may no longer be
  /// the one it was typed in (another field has focus).
  func forgetComposition() {
    abandonPrediction()
    if !preedit.isEmpty {
      preedit = ""
      lastResult = CassotisKeyResult()
      candidateGeneration &+= 1
      shownCandidates = []
      shownChoices = []
      showCandidates([], preedit: "", selected: -1, more: false)
      showCompletion("", predicted: false)
    }
    guard Self.engineState == 2 else { return }
    Self.thread.run { Self.engine.resetComposition() }
  }

  /// Commits the composition before the keyboard goes away (another keyboard, or
  /// dismissed), as macOS commits on deactivation. Waits a moment for the engine;
  /// if it is busy, UIKit keeps the marked text as it is.
  func commitCompositionNow() {
    guard !preedit.isEmpty, Self.engineState == 2 else { return }
    let done = DispatchSemaphore(value: 0)
    let box = ResultBox()
    Self.thread.run {
      box.result = Self.engine.commitComposition()
      done.signal()
    }
    if done.wait(timeout: .now() + 0.3) == .success, let result = box.result {
      apply(result)
    }
  }

  private final class ResultBox: @unchecked Sendable { var result: CassotisKeyResult? }

  /// Commits what is composed with its first candidates, as macOS does when focus
  /// moves: before a symbol from the panel, a switch of mode, and the like.
  func commitComposition() {
    if deferForChoice({ self.commitComposition() }) { return }
    abandonPrediction()
    guard Self.engineState != 0 else { return }
    withEngine {
      guard let result = Self.engine.commitComposition() else { return }
      DispatchQueue.main.async { self.apply(result) }
    }
  }

  /// Text from outside the engine (a symbol, a forwarded key), after every key and
  /// commit already queued, so it lands in the order it was typed.
  func insertAfterKeys(_ text: String) {
    if deferForChoice({ self.insertAfterKeys(text) }) { return }
    abandonPrediction()
    guard Self.engineState != 0 else {
      textDocumentProxy.insertText(text)
      documentDidChange()
      return
    }
    Self.thread.run {
      DispatchQueue.main.async {
        self.textDocumentProxy.insertText(text)
        self.documentDidChange()
      }
    }
  }

  // MARK: - Input mode

  /// 0 Chinese, 1 English. The engine does not save it (macOS remembers it per
  /// application), so the keyboard does, in its own defaults.
  static var rememberedMode: Int {
    get { UserDefaults.standard.integer(forKey: "cassotis.inputMode") }
    set { UserDefaults.standard.set(newValue, forKey: "cassotis.inputMode") }
  }

  /// The mode changed or is known: subclasses show it (the space bar's label).
  func showInputMode(_ mode: Int) {}

  func setInputMode(_ mode: Int) {
    abandonPrediction()
    Self.rememberedMode = mode
    showInputMode(mode)
    guard Self.engineState != 0 else { return }  // applied when the engine opens
    withEngine {
      if let committed = Self.engine.commitComposition() {
        DispatchQueue.main.async { self.apply(committed) }
      }
      Self.engine.setInputMode(Int32(mode))
      DispatchQueue.main.async { self.apply(CassotisKeyResult()) }
    }
  }

  /// The model's ranking for the last key, once the engine thread is free, and
  /// after it the Tab completion's background work (char_lm_async), which the
  /// engine hands over only when polled: while what is drawn is still pending, poll
  /// again every 30 ms, for 3 s at most, as macOS does on its 25 ms timer.
  /// A poll a key interrupted is dropped: that key's own result follows. A poll
  /// answers for the engine's latest key, and a letter taken at touch-down may be
  /// ahead of the screen, so only a result for what is drawn (same query) applies.
  private func pollWhenIdle(_ version: UInt64, attempt: Int = 0) {
    Self.thread.runWhenIdle(version) { [weak self] in
      guard Self.thread.isCurrent(version) else { return }
      let result = Self.engine.poll()
      guard !Self.thread.idleWasInterrupted() else { return }
      DispatchQueue.main.async {
        guard let self, self.pollVersion == version, Self.thread.isCurrent(version) else { return }
        guard result.handled else {
          if self.lastResult.pending { self.pollAgain(version, attempt) }  // nothing new yet
          return
        }
        guard !self.showingPrediction, self.pendingChoice == 0, result.query == self.lastResult.query else {
          self.pollsDropped += 1
          return
        }
        if self.measuring { self.measuredPollSequence = self.inputSequence }
        self.pollsApplied += 1
        self.apply(result)
        if result.pending { self.pollAgain(version, attempt) }
      }
    }
  }

  /// The next poll of a chain, unless a newer result has been drawn (it polls for
  /// itself) or a letter is down: the engine already has that letter, and a poll
  /// would take its model ranking before the screen shows it, so it would be dropped.
  private func pollAgain(_ version: UInt64, _ attempt: Int) {
    guard attempt < 100 else { return }
    let drawn = lastResult
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
      guard let self, self.lastResult === drawn, self.speculations.isEmpty else { return }
      self.pollWhenIdle(version, attempt: attempt + 1)
    }
  }

  /// The completion row was tapped: the engine takes its completion, as macOS does
  /// on Tab. Like space, it waits for a running poll.
  func acceptCompletion() {
    guard !shownCompletion.isEmpty else { return }
    pollVersion = Self.thread.nextInput()
    let version = pollVersion
    withEngine {
      let result = Self.engine.acceptCompletion()
      DispatchQueue.main.async { self.apply(result) }
      if result.pending { self.pollWhenIdle(version) }
    }
  }

  /// Backspace goes through the engine whenever it is open, so that it lands after
  /// any key still on its way there (a letter taken at touch-down, a fast tap); with
  /// nothing composed the engine passes it on and the field loses a character.
  func pressDelete() {
    guard Self.engineState != 0 else {
      textDocumentProxy.deleteBackward()
      documentDidChange()
      return
    }
    pressSpecial(1, fallback: nil) {
      self.textDocumentProxy.deleteBackward()
      self.documentDidChange()
    }
  }

  // MARK: - Compute on key-down

  /// A pinyin letter the engine took at touch-down. The panel sends the key when the
  /// finger lifts, and then its result, already computed, is drawn. A long press or a
  /// swipe drops the press: backspace takes the letter back out of the engine, and
  /// nothing of it was ever drawn.
  private final class Speculation {
    let text: String
    let sequence, version: UInt64
    var result: CassotisKeyResult?
    var passThrough = false
    var released = false
    var releasedAt: TimeInterval = 0
    init(text: String, sequence: UInt64, version: UInt64) {
      self.text = text; self.sequence = sequence; self.version = version
    }
  }
  private var speculations: [Speculation] = []
  /// Off for a run that measures the plain path (spec=0).
  static var speculates = true
  /// mode=type's measurements: release-to-drawn times of letters, and polls.
  private var measuring = false
  private var pollVersion: UInt64 = 0
  private var releaseTimes: [Double] = []
  private var frameSamples: [Double] = [], measuredModelFrames: [Double] = [], measuredTabFrames: [Double] = []
  private var frameReplacements = 0
  private var pendingFrame: (sequence: UInt64, released: Double)?
  private var keyOrigin: (sequence: UInt64, released: Double)?
  private var modelSampleSequence: UInt64?, tabSampleSequence: UInt64?
  private var measuredPollSequence: UInt64?

  private func recordRelease(_ released: Double, sequence: UInt64) {
    releaseTimes.append((ProcessInfo.processInfo.systemUptime - released) * 1000)
    guard sequence == inputSequence else { frameReplacements += 1; return }
    if pendingFrame != nil { frameReplacements += 1 }
    pendingFrame = (sequence, released)
    keyOrigin = pendingFrame
  }

  @objc private func measureDisplayFrame() {
    guard measuring, let keyOrigin, keyOrigin.sequence == inputSequence else {
      if pendingFrame != nil { pendingFrame = nil; frameReplacements += 1 }
      return
    }
    if pendingFrame != nil || modelSampleSequence != inputSequence || tabSampleSequence != inputSequence {
      view.layoutIfNeeded()
    }
    let now = ProcessInfo.processInfo.systemUptime
    if let sample = pendingFrame {
      frameSamples.append((now - sample.released) * 1000)
      pendingFrame = nil
    }
    if measuredPollSequence == inputSequence, modelSampleSequence != inputSequence, !shownCandidates.isEmpty {
      measuredModelFrames.append((now - keyOrigin.released) * 1000)
      modelSampleSequence = inputSequence
    }
    if tabSampleSequence != inputSequence, !shownCompletion.isEmpty {
      measuredTabFrames.append((now - keyOrigin.released) * 1000)
      tabSampleSequence = inputSequence
    }
  }
  private var predictionTapTime: TimeInterval?
  private var predictionDrawTimes: [Double] = []
  private var predictionObserveTimes: [Double] = []
  private var pollsApplied = 0
  private var pollsDropped = 0

  private static func isPinyinLetter(_ text: String) -> Bool {
    text.count == 1 && text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
  }

  /// The panel's touch-down for a key (keyDownHook). Only a lowercase letter in
  /// Chinese mode starts early: backspace undoes it exactly. Punctuation, space and
  /// the like can commit, so they wait for the finger to lift.
  func keyDown(_ text: String, forward: Bool) {
    // With a selection in flight, defer the complete key to its release. A cancelled
    // touch has no corresponding speculative edit to undo.
    if pendingChoice != 0 { return }
    beginPredictionInput()
    guard Self.speculates, !forward, Self.engineState == 2, Self.rememberedMode == 0,
      Self.isPinyinLetter(text)
    else { return }
    let speculation = Speculation(text: text, sequence: inputSequence, version: pollVersion)
    speculations.append(speculation)
    let context = contextForKey()
    Self.thread.run(interruptsPoll: true) {
      Self.thread.dropIdle()  // a queued poll would answer for this letter before it shows
      Self.syncContext(context)
      var result = Self.engine.pressText(text)
      let passThrough = !result.handled && result.commit.isEmpty
      if passThrough && Self.engine.composing, let committed = Self.engine.commitComposition() {
        result = committed
      }
      DispatchQueue.main.async {
        speculation.result = result
        speculation.passThrough = passThrough
        if speculation.released { self.finishSpeculation(speculation) }
      }
    }
  }

  /// A letter's touch-up: draws what keyDown computed, or sends the key as usual
  /// when nothing started early.
  func letterReleased(_ text: String) {
    guard let speculation = speculations.first(where: { !$0.released }),
      speculation.text == text
    else {
      pressText(text)
      return
    }
    speculation.released = true
    speculation.releasedAt = ProcessInfo.processInfo.systemUptime
    if speculation.result != nil { finishSpeculation(speculation) }
  }

  private func finishSpeculation(_ speculation: Speculation) {
    guard let result = speculation.result else { return }
    speculations.removeAll { $0 === speculation }
    apply(result)
    if speculation.passThrough {
      textDocumentProxy.insertText(speculation.text)
      documentDidChange()
    }
    if measuring {
      recordRelease(speculation.releasedAt, sequence: speculation.sequence)
    }
    if result.pending { pollWhenIdle(speculation.version) }
  }

  /// The panel dropped the press keyDown started (keyCancelHook): take the letter
  /// back out of the engine. A long press then sends the character it chose.
  func keyCancelled() {
    guard let index = speculations.lastIndex(where: { !$0.released }) else { return }
    speculations.remove(at: index)
    pollVersion = Self.thread.nextInput()
    let version = pollVersion
    Self.thread.run(interruptsPoll: true) {
      let result = Self.engine.pressSpecial(1)  // backspace removes exactly that letter
      if result.pending { self.pollWhenIdle(version) }
    }
  }

  /// Capture the displayed row at touch-down. A poll can change its slot while
  /// the finger is down or while the selection waits on the engine thread.
  func selectionForCandidate(at index: Int) -> (() -> Void)? {
    guard pendingChoice == 0, shownCandidates.indices.contains(index) else { return nil }
    let input = inputSequence
    if showingPrediction {
      let generation = candidateGeneration
      return { [weak self] in
        guard let self, self.inputSequence == input, self.candidateGeneration == generation,
          self.showingPrediction else { return }
        self.choosePrediction(index)
      }
    }
    guard shownChoices.indices.contains(index), !preedit.isEmpty else { return nil }
    let choice = shownChoices[index], composition = preedit
    return { [weak self] in
      guard let self, self.inputSequence == input, self.preedit == composition,
        !self.showingPrediction else { return }
      let sequence = self.beginPredictionInput()
      let version = self.pollVersion
      self.withEngine {
        guard let result = Self.engine.select(choice) else { return }
        DispatchQueue.main.async { self.apply(result, sequence: sequence) }
        if result.pending { self.pollWhenIdle(version) }
      }
    }
  }

  func pickCandidate(_ index: Int) { selectionForCandidate(at: index)?() }

  /// The list on screen scrolled near its end: candidates from start on. Read when
  /// the engine thread has nothing else to do; dropped if the list changed.
  func loadCandidates(_ start: Int, _ count: Int) {
    guard !showingPrediction else { return }
    guard Self.engineState == 2 else { return }
    let generation = candidateGeneration, revision = lastResult.revision
    Self.thread.runAfterIdle { [weak self] in
      var end = ObjCBool(false)
      let more = Self.engine.candidates(from: Int32(start), count: Int32(count), revision: revision, end: &end)
      DispatchQueue.main.async {
        guard let self, generation == self.candidateGeneration,
          start == self.shownCandidates.count
        else { return }
        let words = more.map(\.text)
        self.shownChoices.append(contentsOf: more)
        self.shownCandidates.append(contentsOf: words)
        self.appendCandidates(words, end: end.boolValue || more.isEmpty)
      }
    }
  }

  func resetComposition() {
    abandonPrediction()
    withEngine {
      Self.engine.resetComposition()
      DispatchQueue.main.async { self.apply(CassotisKeyResult()) }
    }
  }

  func apply(_ result: CassotisKeyResult, sequence: UInt64? = nil) {
    // A poll that brings only the Tab completion leaves the list as it is drawn,
    // scrolled pages and all.
    let sameList = drawnInputSequence == inputSequence && result.commit.isEmpty && result.preedit == preedit
      && result.predictionMode == lastResult.predictionMode && result.predictionToken == lastResult.predictionToken
      && result.revision == lastResult.revision && result.candidates == lastResult.candidates && result.page == lastResult.page
      && result.pages == lastResult.pages && result.selected == lastResult.selected
    lastResult = result
    if !result.commit.isEmpty {
      predictionMutating = true
      // Consume the current mark once. An empty mark after insertText would
      // start another edit at the new caret, possibly before a closing delimiter.
      if !preedit.isEmpty {
        textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        textDocumentProxy.unmarkText()
        preedit = ""
      }
      textDocumentProxy.insertText(result.commit)
    }
    if result.preedit != preedit {
      preedit = result.preedit
      textDocumentProxy.setMarkedText(
        preedit, selectedRange: NSRange(location: (preedit as NSString).length, length: 0))
      if preedit.isEmpty { textDocumentProxy.unmarkText() }
    }
    if !sameList {
      drawnInputSequence = inputSequence
      candidateGeneration &+= 1
      shownCandidates = result.candidates
      shownChoices = result.choices
      showCandidates(
        result.candidates, preedit: preedit, selected: Int(result.selected),
        more: result.pages > result.page + 1)
    }
    showCompletion(shownCompletion, predicted: result.completionPredicted)
    if !result.commit.isEmpty {
      predictionMutating = false
      documentDidChange()
      if Self.predictionEnabled == true, result.predictionMode == 1, let sequence, sequence == inputSequence,
        let field = predictionField, field.document == predictionDocumentID(),
        (field.committed + result.commit).utf16.count <= Self.predictionContextLimit {
        predictionField?.committed = field.committed + result.commit
        predictionToken = result.predictionToken
        observe(result, sequence: sequence)
      } else {
        cancelToken(result.predictionToken)
        predictionField = nil
      }
    }
  }

  /// The completion on screen: only while something is composed, as macOS hides its
  /// candidate window, completion row and all, once nothing is.
  var shownCompletion: String { preedit.isEmpty ? "" : lastResult.completion }

  // MARK: - Commands from the host

  private func pollCommand() {
    guard !running, let context = textDocumentProxy.documentContextBeforeInput,
      let start = context.range(of: "@@run "),
      let end = context.range(of: "@@", range: start.upperBound..<context.endIndex)
    else { return }
    let text = String(context[start.upperBound..<end.lowerBound])
    for _ in 0..<context.distance(from: start.lowerBound, to: context.endIndex) {
      textDocumentProxy.deleteBackward()
    }
    var options: [String: String] = [:]
    for pair in text.split(separator: " ") {
      let parts = pair.split(separator: "=", maxSplits: 1)
      if parts.count == 2 { options[String(parts[0])] = String(parts[1]) }
    }
    run(options)
  }

  private func run(_ options: [String: String]) {
    running = true
    let number: (String, Int) -> Int = { name, fallback in
      options[name].flatMap(Int.init) ?? fallback
    }
    if options["mode"] == "exit" { exit(0) }
    if options["mode"] == "next" {
      running = false
      advanceToNextInputMode()
      return
    }
    if options["mode"] == "migrate" {
      withEngine {
        let count = Self.engine.phraseCount()
        DispatchQueue.main.async {
          self.report("{\"migration_checked\":true,\"phrases\":\(count)}")
          self.running = false
        }
      }
      return
    }
    if options["mode"] == "whoami" {
      report(
        "{\"bundle\":\"\(Bundle.main.bundleIdentifier ?? "")\",\"full_access\":\(hasFullAccess),"
          + "\"footprint_mb\":\(Self.megabytes(EngineBridge.footprint())),"
          + "\"available_mb\":\(Self.megabytes(EngineBridge.available()))}")
      running = false
      return
    }
    if options["mode"] == "probe" {
      report(probe())
      running = false
      return
    }
    if options["mode"] == "limit" {
      findLimit(step: number("step", 8), label: options["label"] ?? "limit")
      return
    }
    if options["mode"] == "mltest" {
      mlTest(
        lengths: (options["lengths"] ?? "64,128,256").split(separator: ",").compactMap {
          Int($0)
        }, units: options["units"] ?? "ne", label: options["label"] ?? "mltest")
      return
    }
    if options["mode"] == "idle" {
      idle(seconds: number("seconds", 600), label: options["label"] ?? "idle", options: options)
      return
    }
    if options["mode"] == "type" {
      typeKeys(options)
      return
    }
    let learning = number("learning", 0) == 1
    let label = options["label"] ?? "run"
    let keys = number("keys", 10000)
    let seconds = number("seconds", 0)
    let pace = number("pace", 0)
    let every = number("every", 500)
    let context = number("context", 0) == 1
    let loop = number("loop", 0) == 1
    let ui = number("ui", 1) == 1
    let corpus = resourceDirectory + "/corpus.tsv"
    let digest = Self.dataDirectory + "/digest-\(label).txt"
    let model = number("lm", 1) == 1
    let wait = number("wait", 180)
    withEngine(options: options, learning: learning) {
      if model {
        // The model loads on its own thread; a run measures it ready.
        let state = Self.engine.wait(forModel: UInt32(wait * 1000))
        Self.mark("model")
        NSLog(
          "cassotis model state %d, footprint %.1f MB %@", state,
          Double(EngineBridge.footprint()) / 1_048_576, Self.engine.modelError())
      }
      var firstKey = true
      var firstCommit = true
      let onKey: ((CassotisKeyResult) -> Void)? =
        ui
        ? { result in
          DispatchQueue.main.sync {
            self.apply(result)
            self.view.layoutIfNeeded()
          }
          if firstKey {
            firstKey = false
            Self.mark("firstKey")
          }
          if firstCommit, !result.commit.isEmpty {
            firstCommit = false
            Self.mark("firstCommit")
          }
        }
        : nil
      let json = Self.engine.replayCorpus(
        corpus, label: label, maxKeys: UInt32(keys), maxSeconds: UInt64(seconds),
        paceMicros: UInt32(pace), sampleEvery: UInt32(every), useContext: context, loop: loop,
        poll: model && number("defer", 1) == 1, digestPath: digest, onKey: onKey,
        onSample: { keys, seconds, footprint, available in
          NSLog(
            "replay keys=%u t=%.0f footprint=%.1fMB available=%.1fMB", keys, seconds,
            Double(footprint) / 1_048_576, Double(available) / 1_048_576)
          return true
        })
      DispatchQueue.main.async {
        self.apply(CassotisKeyResult())
        self.report(self.envelope(json))
        self.running = false
      }
    }
  }

  /// The limit os_proc_available_memory() implies, checked the hard way: dirty memory
  /// until the system kills this process. Each step is reported before the next, so
  /// the last line in the host is the largest footprint that survived.
  private func findLimit(step: Int, label: String) {
    Self.thread.run {
      var blocks: [UnsafeMutableRawPointer] = []
      var total = 0
      while true {
        let size = step << 20
        guard let block = malloc(size) else { break }
        memset(block, 0x5a, size)
        blocks.append(block)
        total += step
        let line =
          "{\"label\":\"\(label)\",\"dirtied_mb\":\(total),"
          + "\"footprint_mb\":\(Self.megabytes(EngineBridge.footprint())),"
          + "\"available_mb\":\(Self.megabytes(EngineBridge.available()))}"
        DispatchQueue.main.sync { self.report(line) }
        Thread.sleep(forTimeInterval: 0.4)
      }
    }
  }

  /// Loads the Core ML character LM one function (sequence length) at a time and
  /// reports what each costs this process (ModelProbe).
  private func mlTest(lengths: [Int], units: String, label: String) {
    let url = URL(fileURLWithPath: resourceDirectory).appendingPathComponent("char_lm/char_lm.mlmodelc")
    Self.thread.run {
      let json = ModelProbe.run(url: url, lengths: lengths, units: units, label: label)
      DispatchQueue.main.async {
        self.report(self.envelope(json))
        self.running = false
      }
    }
  }

  /// Types keys through the same calls as the keys on screen and reports what a user
  /// would see: the document, the composition and candidates left at the end, the
  /// user dictionary, how many custom phrases the engine has, and with debug=1 the left
  /// context the engine ranked with.
  ///   keys    a–z, digits, ' and punctuation as typed; _ space, < backspace,
  ///           ~ return, #N the Nth candidate of the list (scrolled part included),
  ///           + scroll the list to its end so that it reads the next page,
  ///           {en} {zh} switch the mode, {reset} the panel's resetInput,
  ///           {sym:X} X from the panel's symbol grid
  ///   prefix  text inserted first, as if typed earlier (no spaces)
  ///   pace    milliseconds between keys (default 300, enough for the model's poll)
  ///   learning=0 opens the engine without the user dictionary
  private func typeKeys(_ options: [String: String]) {
    let label = options["label"] ?? "type"
    let pace = Double(options["pace"].flatMap(Int.init) ?? 300) / 1000
    let savedMode = Self.rememberedMode
    var previousPredictionSettings: CassotisSettings?
    let clock = ProcessInfo.processInfo
    let started = clock.systemUptime
    let cycles = max(1, min(10000, Int(options["cycles"] ?? "") ?? 1))
    let testField = textDocumentProxy.hasText ? nil : predictionDocumentID()
    let minDuration = max(0, min(3600, Double(options["soak"] ?? "") ?? 0))
    var completed = 0, mismatches = 0, dispatched = 0
    var firstKeyTime: Double?, lastHostCheck: Double?
    var energyAtFirstKey: UInt64 = 0, energyAtLastCheck: UInt64 = 0
    var highestThermalState = clock.thermalState.rawValue
    var modelAtStart: Int32 = -2
    var modelErrorAtStart = ""
    let expectedModel = Int32(options["expect_model"] ?? "") ?? 1
    var minAvailable = EngineBridge.available()
    var footprintSamples: [Double] = []
    var lastSample = started - 60
    predictionTapTime = nil
    predictionDrawTimes = []
    predictionObserveTimes = []
    // taps=1: each letter is a touch held for hold ms, as the panel sends it (down
    // computes early, up draws); spec=0 turns compute-on-key-down off to compare.
    let taps = options["taps"] == "1"
    let hold = Double(options["hold"].flatMap(Int.init) ?? 80) / 1000
    let savedSpeculates = Self.speculates
    Self.speculates = options["spec"] != "0"
    measuring = true
    releaseTimes = []
    frameSamples = []
    pendingFrame = nil
    frameReplacements = 0
    measuredModelFrames = []
    measuredTabFrames = []
    keyOrigin = nil
    modelSampleSequence = nil
    measuredPollSequence = nil
    tabSampleSequence = nil
    let link = CADisplayLink(target: self, selector: #selector(measureDisplayFrame))
    link.add(to: .main, forMode: .common)
    pollsApplied = 0
    pollsDropped = 0
    let debug = options["debug"] == "1"
    var tokens: [String] = []
    let characters = Array(options["keys"] ?? "")
    var index = 0
    while index < characters.count {
      if characters[index] == "{", let close = characters[index...].firstIndex(of: "}") {
        tokens.append(String(characters[index...close]))
        index = close + 1
      } else if characters[index] == "#", index + 1 < characters.count, characters[index + 1].isNumber {
        var end = index + 1
        while end < characters.count, characters[end].isNumber { end += 1 }
        tokens.append("#" + String(characters[(index + 1)..<end]))
        index = end
      } else {
        tokens.append(String(characters[index]))
        index += 1
      }
    }
    func step(_ position: Int) {
      guard position < tokens.count else {
        completed += 1
        if let expected = options["expect"], !expected.isEmpty {
          let matches = textDocumentProxy.documentContextBeforeInput == expected
            && (textDocumentProxy.documentContextAfterInput ?? "").isEmpty && preedit.isEmpty
          lastHostCheck = clock.systemUptime
          if !matches { mismatches += 1 }
          if clock.systemUptime - lastSample >= 60 {
            minAvailable = min(minAvailable, EngineBridge.available())
            highestThermalState = max(highestThermalState, clock.thermalState.rawValue)
            footprintSamples.append(Double(EngineBridge.footprint()) / 1_048_576)
            lastSample = clock.systemUptime
          }
          if matches && (completed < cycles || clock.systemUptime - (firstKeyTime ?? clock.systemUptime) < minDuration) {
            // The benchmark owns exactly these characters in its empty test field.
            guard let testField, testField == predictionDocumentID(),
              (textDocumentProxy.selectedText ?? "").isEmpty else { finish(); return }
            abandonPrediction()
            for _ in expected { textDocumentProxy.deleteBackward() }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.03, pace)) {
              if self.textDocumentProxy.hasText { mismatches += 1; finish() } else { step(0) }
            }
            return
          }
          energyAtLastCheck = EngineBridge.taskEnergyNanojoules()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { finish() }
        return
      }
      if firstKeyTime == nil {
        energyAtFirstKey = EngineBridge.taskEnergyNanojoules()
        firstKeyTime = clock.systemUptime
      }
      dispatched += 1
      let token = tokens[position]
      let cursorKeys = [
        "{left}": "ArrowLeft", "{right}": "ArrowRight", "{up}": "ArrowUp", "{down}": "ArrowDown",
        "{home}": "Home", "{end}": "End",
      ]
      if token.hasPrefix("{") && typeCommand(token) {
        DispatchQueue.main.asyncAfter(deadline: .now() + pace) { step(position + 1) }
        return
      }
      if taps && Self.isPinyinLetter(token) {
        keyDown(token, forward: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
          self.letterReleased(token)
          DispatchQueue.main.asyncAfter(deadline: .now() + pace) { step(position + 1) }
        }
        return
      }
      if token.hasPrefix("{cancel:") {  // a press a long press or a swipe takes over
        let letter = String(token.dropFirst(8).dropLast())
        keyDown(letter, forward: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
          self.keyCancelled()
          DispatchQueue.main.asyncAfter(deadline: .now() + pace) { step(position + 1) }
        }
        return
      }
      switch token {
      case let key where cursorKeys[key] != nil: pressCursorKey(cursorKeys[key]!)
      case "_": pressSpace()
      case "<": pressDelete()
      case "~": pressSpecial(3, fallback: "\n")
      case "+": loadCandidates(shownCandidates.count, 9)  // the list scrolled to its end
      case "{latepick}":
        Self.thread.run { Thread.sleep(forTimeInterval: 0.18) }
        pickCandidate(0)
        keyDown("m", forward: false)
        letterReleased("m")
      case "{picktype}":
        pickCandidate(0)
        keyDown("m", forward: false)
        letterReleased("m")
      case "{doublepick}": pickCandidate(0); pickCandidate(0)
      case "{tab}": acceptCompletion()  // a tap on the completion row
      case "{en}": setInputMode(1)
      case "{zh}": setInputMode(0)
      case "{reset}": commitComposition()  // what the panel's resetInput does
      case let symbol where symbol.hasPrefix("{sym:"):  // a symbol from the panel's grid
        commitComposition()
        insertAfterKeys(String(symbol.dropFirst(5).dropLast()))
      default:
        if token.hasPrefix("#"), let number = Int(token.dropFirst()), number > 0 {
          pickCandidate(number - 1)
        } else {
          pressText(token)
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + pace) { step(position + 1) }
    }
    func finish() {
      link.invalidate()
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: Self.openUserDictionary)
      let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
      let result = lastResult
      var report: [String: Any] = [
        "measurement_version": 2, "label": label, "keys": tokens.count,
        "dispatched_tokens": dispatched, "requested_cycles": cycles,
        "learning_enabled": !Self.openUserDictionary.isEmpty, "isolated_test_data": Self.isolatedLearning,
        "model_state_at_first_key": modelAtStart, "model_error_at_first_key": modelErrorAtStart,
        "ready_to_last_host_check_s": lastHostCheck.map { $0 - (firstKeyTime ?? $0) } ?? 0,
        "available_min_mb": Double(minAvailable) / 1_048_576, "thermal_state": clock.thermalState.rawValue,
        "low_power": clock.isLowPowerModeEnabled, "frame_replaced": frameReplacements,
        "frame_pending_at_end": pendingFrame != nil,
        "cycles": completed, "mismatches": mismatches, "elapsed_s": clock.systemUptime - started,
        "footprint_samples_mb": footprintSamples,
        "prediction_mode": result.predictionMode, "candidate_revision": result.revision, "input_sequence": inputSequence,
        "document": (textDocumentProxy.documentContextBeforeInput ?? "")
          + (textDocumentProxy.documentContextAfterInput ?? ""),
        "preedit": preedit, "candidates": shownCandidates, "selected": result.selected,
        "pages": result.pages, "user_dict_bytes": size,
        "completion": shownCompletion, "completion_predicted": result.completionPredicted,
        "view_height": view.bounds.height,
        "footprint_mb": Double(EngineBridge.footprint()) / 1_048_576,
        "peak_mb": Double(EngineBridge.footprintPeak()) / 1_048_576,
      ]
      if debug {
        report["debug_context"] = result.debugContext
        report["debug_context_reported"] = result.debugContextReported
      }
      if energyAtFirstKey > 0 && energyAtLastCheck > energyAtFirstKey {
        report["process_energy_nj"] = energyAtLastCheck - energyAtFirstKey
      }
      report["thermal_state_sampled_max"] = max(highestThermalState, clock.thermalState.rawValue)
      for (name, samples) in [("observation_to_draw_ms", predictionObserveTimes), ("selection_to_draw_ms", predictionDrawTimes)] {
        let values = samples.sorted()
        if !values.isEmpty {
          report[name] = ["n": values.count, "cold": samples[0], "p95": values[(values.count - 1) * 95 / 100]]
        }
      }
      for (name, samples) in [("release_to_next_layout_frame_ms", frameSamples),
                              ("edit_to_model_layout_frame_ms", measuredModelFrames),
                              ("edit_to_tab_layout_frame_ms", measuredTabFrames)] {
        let xs = samples.sorted()
        report[name] = ["n": xs.count, "p50": xs.isEmpty ? 0 : xs[(xs.count - 1) / 2],
                        "p95": xs.isEmpty ? 0 : xs[(xs.count - 1) * 95 / 100],
                        "p99": xs.isEmpty ? 0 : xs[(xs.count - 1) * 99 / 100]]
      }
      let times = releaseTimes.sorted()
      if !times.isEmpty {
        let at = { (q: Double) in times[min(times.count - 1, Int(Double(times.count) * q))] }
        report["release_ms"] = [
          "count": times.count, "p50": at(0.5), "p95": at(0.95), "p99": at(0.99), "max": times.last!,
        ]
      }
      report.merge(typeReport()) { _, added in added }
      report["speculates"] = Self.speculates
      report["polls_applied"] = pollsApplied
      report["polls_dropped"] = pollsDropped
      measuring = false
      Self.speculates = savedSpeculates
      Self.rememberedMode = savedMode  // {en} and {zh} must not change the phone's keyboard
      Self.thread.run {
        if debug { Self.engine.setDebugMode(false) }
        let state = Self.engine.wait(forModel: 0)
        report["model_state"] = state
        report["model_error"] = Self.engine.modelError()
        report["model_metrics_v1"] = Self.engine.endModelCounters()
        report["mode"] = Self.engine.inputMode()
        report["phrases"] = Self.engine.phraseCount()
        if let s = Self.engine.settings() {
          report["settings"] = [
            "full_width": s.fullWidth,
            "chinese_punctuation": s.chinesePunctuation, "auto_english": s.autoEnglish,
            "scheme": s.scheme, "fuzzy_rules": s.fuzzyRules, "prediction_enabled": s.predictionEnabled,
          ]
        }
        if let previousPredictionSettings {
          _ = Self.engine.applySettings(previousPredictionSettings)
          DispatchQueue.main.async { self.updatePredictionSetting(previousPredictionSettings.predictionEnabled) }
        }
        DispatchQueue.main.async {
          let data = (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])) ?? Data()
          self.report(self.envelope(String(data: data, encoding: .utf8) ?? "{}"))
          self.running = false
        }
      }
    }
    if let prefix = options["prefix"] {
      let repeats = min(128, max(1, Int(options["repeatprefix"] ?? "") ?? 1))
      textDocumentProxy.insertText(String(repeating: prefix, count: repeats))
    }
    withEngine(options: options, learning: options["learning"] != "0") {
      if let override = options["prediction"], let settings = Self.engine.settings() {
        previousPredictionSettings = Self.engine.settings()
        settings.predictionEnabled = override == "1"
        if let scheme = Int32(options["scheme"] ?? ""), (0...6).contains(scheme) { settings.scheme = scheme }
        _ = Self.engine.applySettings(settings)
        DispatchQueue.main.async { self.updatePredictionSetting(settings.predictionEnabled) }
      }
      if debug { Self.engine.setDebugMode(true) }
      if options["lm"] != "0" {
        modelAtStart = Self.engine.wait(forModel: 180_000)
        modelErrorAtStart = Self.engine.modelError()
      }
      Self.engine.beginModelCounters()
      DispatchQueue.main.async {
        if options["lm"] != "0", modelAtStart != expectedModel { finish(); return }
        if options["hostedit"]?.hasPrefix("note-") == true {
          // Removing the in-band test command can leave a cached empty paragraph.
          // Read the fixture's real insertion point before replaying its first key.
          self.requestHostContext()
          DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { step(0) }
        } else { step(0) }
      }
    }
  }

  /// docs/memory.md of fcitx5-ios: the visible keyboard, left alone, must not grow.
  private func idle(seconds: Int, label: String, options: [String: String]) {
    withEngine(options: options, learning: false) {
      Self.mark("idleStart")
      let began = Date()
      var samples: [String] = []
      while Date().timeIntervalSince(began) < Double(seconds) {
        Thread.sleep(forTimeInterval: 30)
        samples.append(
          "[\(Int(Date().timeIntervalSince(began))),"
            + "\(Self.megabytes(EngineBridge.footprint())),"
            + "\(Self.megabytes(EngineBridge.available()))]")
      }
      Self.mark("idleEnd")
      let json = "{\"label\":\"\(label)\",\"idle_samples\":[\(samples.joined(separator: ","))]}"
      DispatchQueue.main.async {
        self.report(self.envelope(json))
        self.running = false
      }
    }
  }

  private func envelope(_ json: String) -> String {
    var marks = ""
    for mark in Self.marks {
      marks +=
        "{\"name\":\"\(mark.name)\",\"mb\":\(Self.megabytes(mark.footprint)),"
        + "\"peak_mb\":\(Self.megabytes(mark.peak)),"
        + "\"available_mb\":\(Self.megabytes(mark.available))},"
    }
    if !marks.isEmpty { marks.removeLast() }
    return "{\"device\":\"\(Self.deviceModel())\",\"os\":\"\(UIDevice.current.systemVersion)\","
      + "\"full_access\":\(hasFullAccess),\"marks\":[\(marks)],\"run\":\(json)}"
  }

  private static func megabytes(_ value: UInt64) -> String {
    String(format: "%.1f", Double(value) / 1_048_576)
  }

  private static func deviceModel() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { buffer in
      String(cString: buffer.bindMemory(to: CChar.self).baseAddress!)
    }
  }

  /// What this process may touch, with and without Full Access.
  private func probe() -> String {
    var lines: [String] = ["\"full_access\":\(hasFullAccess)"]
    let manager = FileManager.default
    let data = URL(fileURLWithPath: Self.dataDirectory).appendingPathComponent("probe.txt")
    let wrote = (try? "x".write(to: data, atomically: true, encoding: .utf8)) != nil
    lines.append("\"private_container_write\":\(wrote)")
    let group = "group.com.hustmobile.cassotis"
    if let url = manager.containerURL(forSecurityApplicationGroupIdentifier: group) {
      lines.append("\"group_url\":\"\(url.path)\"")
      let marker = url.appendingPathComponent("host-marker.txt")
      lines.append("\"group_read\":\(manager.isReadableFile(atPath: marker.path))")
      let content = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
      lines.append("\"group_read_content\":\"\(content)\"")
      let write = url.appendingPathComponent("keyboard-marker.txt")
      let ok = (try? "from keyboard".write(to: write, atomically: true, encoding: .utf8)) != nil
      lines.append("\"group_write\":\(ok)")
    } else {
      lines.append("\"group_url\":null")
    }
    return "{" + lines.joined(separator: ",") + "}"
  }

  private func report(_ text: String) {
    textDocumentProxy.insertText("@@report \(text)@@end@@")
  }
}
