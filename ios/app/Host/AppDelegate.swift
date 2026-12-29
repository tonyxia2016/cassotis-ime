import BackgroundTasks
import ObjectiveC
import UIKit
import WebKit

// The host exists to contain the keyboard, feed it commands and collect what it
// prints. Both travel through the text view, so a run needs neither an App Group
// nor Full Access:
//   launch argument  --command "<options>"   typed into the text view
//   keyboard         reads "@@run <options>@@" from documentContextBeforeInput,
//                    runs inside the extension, inserts "@@report ...@@end@@"
//   host             saves the report to Documents/reports/
//   launch argument  --pasteboard <file>      that file in Documents/ goes on the
//                    clipboard first, for the keyboard's phrase import (simctl
//                    pbcopy does not reach the iOS 27 simulator)
private let reportBegin = "@@report "
private let reportEnd = "@@end@@"

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  private static let refreshID = "com.hustmobile.cassotis.refresh"
  private var backgroundSync: CassotisCloudSync?

  func scheduleRefresh() {
    guard KeyboardCloud.relay != nil,
      UserDefaults(suiteName: KeyboardCloud.group)?.bool(forKey: "CassotisCloudSyncDisabled") != true else { return }
    let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
    try? BGTaskScheduler.shared.submit(request)
  }

  func transportIfDue(completion: @escaping (CassotisSyncReport?) -> Void = { _ in }) {
    guard let path = KeyboardCloud.relay?.path, FileManager.default.fileExists(atPath: path),
      let preferences = UserDefaults(suiteName: KeyboardCloud.group) else {
      completion(nil)
      return
    }
    let sync: CassotisCloudSync
    if let existing = backgroundSync { sync = existing }
    else {
      sync = KeyboardCloud.make(path: path)
      sync.preferences = preferences
      sync.transportOnly = true
      backgroundSync = sync
    }
    sync.syncIfDue(3600, completion: completion)
  }

  private func refresh(_ task: BGTask) {
    scheduleRefresh()
    task.expirationHandler = { [weak self] in self?.backgroundSync?.cancel() }
    transportIfDue { report in
      task.expirationHandler = nil
      task.setTaskCompleted(success: report?.ok ?? true)
    }
  }

  /// A developer can collect an isolated CloudKit round trip from Documents with devicectl.
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshID, using: .main) { [weak self] task in
      guard let self else { task.setTaskCompleted(success: false); return }
      self.refresh(task)
    }
    scheduleRefresh()
    let arguments = ProcessInfo.processInfo.arguments
    if arguments.contains("--sync-probe") {
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let destination = documents.appendingPathComponent("cassotis-sync-probe.txt")
      try? FileManager.default.removeItem(at: destination)
      CassotisCloudSync.probe { report, passed in
        let queueAvailable = KeyboardCloud.relay.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let result = (passed ? "PASS" : "FAIL") + "\n" + report + "\nbackground_queue=\(queueAvailable)"
        do { try result.write(to: destination, atomically: true, encoding: .utf8) }
        catch { NSLog("CloudKit diagnostic: %@", error.localizedDescription) }
      }
    }
    return true
  }

  func setSyncEnabled(_ enabled: Bool) {
    guard let preferences = UserDefaults(suiteName: KeyboardCloud.group) else { return }
    preferences.set(!enabled, forKey: "CassotisCloudSyncDisabled")
    if enabled { scheduleRefresh(); transportIfDue() }
    else {
      backgroundSync?.cancel()
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
    }
  }

  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

// iOS 27 traps a UIKit app built against its SDK if it has no scene lifecycle.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func sceneDidBecomeActive(_ scene: UIScene) {
    (UIApplication.shared.delegate as? AppDelegate)?.transportIfDue()
  }
  func sceneDidEnterBackground(_ scene: UIScene) {
    (UIApplication.shared.delegate as? AppDelegate)?.scheduleRefresh()
  }
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = HostViewController()
    window.makeKeyAndVisible()
    self.window = window
  }
}

/// UIKit remembers the keyboard last used for each context identifier, so each
/// field stays on its own keyboard once someone has picked it there.
final class KeyboardField: UITextView {
  var contextIdentifier = ""
  override var textInputContextIdentifier: String? { contextIdentifier }
}

final class HostViewController: UIViewController, UITextViewDelegate, WKNavigationDelegate, WKScriptMessageHandler {
  private let textView = KeyboardField()
  private let swiftUIView = KeyboardField()
  private let status = UILabel()
  private let syncSwitch = UISwitch()
  private var command: String?
  private var requestedKeyboard: String?
  private var field = "uikit"
  private var saved = 0
  private var predictionProbe: String?
  private var probeStarted = false
  private var webCommand: String?
  private static let notePrefix = "原有标题\n"
  private var noteSuffix: String {
    predictionProbe == "note-right" ? "右侧原文\n后续正文" : "\n后续正文"
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    syncSwitch.isOn = UserDefaults(suiteName: KeyboardCloud.group)?.bool(forKey: "CassotisCloudSyncDisabled") != true
  }

  private var activeField: KeyboardField { field == "swiftui" ? swiftUIView : textView }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    status.text = "上框选“言泉测试”，下框选“言泉”。"
    status.font = .preferredFont(forTextStyle: .footnote)
    status.numberOfLines = 0
    status.translatesAutoresizingMaskIntoConstraints = false
    textView.contextIdentifier = "com.hustmobile.cassotis.testkeyboard"
    swiftUIView.contextIdentifier = "com.hustmobile.cassotis.keyboard"
    for field in [textView, swiftUIView] {
      field.delegate = self
      field.font = .systemFont(ofSize: 15)
      field.layer.borderWidth = 1
      field.layer.borderColor = UIColor.separator.cgColor
      field.autocorrectionType = .no
      field.spellCheckingType = .no
      field.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(field)
    }
    view.addSubview(status)
    let syncLabel = UILabel()
    syncLabel.text = "iCloud 自动同步"
    syncLabel.font = .preferredFont(forTextStyle: .body)
    syncSwitch.accessibilityLabel = syncLabel.text
    syncSwitch.addTarget(self, action: #selector(changeCloud), for: .valueChanged)
    let cloudRow = UIStackView(arrangedSubviews: [syncLabel, syncSwitch])
    cloudRow.alignment = .center
    cloudRow.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(cloudRow)
    cloudRow.isHidden = KeyboardCloud.relay == nil
    syncSwitch.isOn = UserDefaults(suiteName: KeyboardCloud.group)?.bool(forKey: "CassotisCloudSyncDisabled") != true
    let guide = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      cloudRow.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
      cloudRow.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
      cloudRow.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
      status.topAnchor.constraint(equalTo: cloudRow.bottomAnchor, constant: 8),
      status.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
      status.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
      textView.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
      textView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
      textView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
      textView.heightAnchor.constraint(equalToConstant: 90),
      swiftUIView.topAnchor.constraint(equalTo: textView.bottomAnchor, constant: 8),
      swiftUIView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
      swiftUIView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
      swiftUIView.heightAnchor.constraint(equalToConstant: 90),
    ])
    let arguments = ProcessInfo.processInfo.arguments
    if let index = arguments.firstIndex(of: "--command"), index + 1 < arguments.count {
      command = arguments[index + 1]
      predictionProbe = command?.split(separator: " ").first(where: { $0.hasPrefix("hostedit=") })
        .map { String($0.dropFirst("hostedit=".count)) }
    }
    if let index = arguments.firstIndex(of: "--field"), index + 1 < arguments.count {
      field = arguments[index + 1]
    }
    if let index = arguments.firstIndex(of: "--keyboard"), index + 1 < arguments.count {
      requestedKeyboard = arguments[index + 1]
    }
    if let index = arguments.firstIndex(of: "--pasteboard"), index + 1 < arguments.count {
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let file = documents.appendingPathComponent(arguments[index + 1])
      UIPasteboard.general.string = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }
  }

  @objc private func changeCloud() {
    (UIApplication.shared.delegate as? AppDelegate)?.setSyncEnabled(syncSwitch.isOn)
  }

  /// What the globe key does, for a run started from the Mac. The classes are private;
  /// this is a test host for one person's phone. Settings are not touched: a keyboard
  /// that was never added there is not in the list.
  private func selectKeyboard(_ bundle: String) {
    guard
      let mode = UITextInputMode.activeInputModes.first(where: {
        ($0.value(forKey: "identifier") as? String)?.hasSuffix(bundle) == true
      }),
      let identifier = mode.value(forKey: "identifier") as? String
    else {
      appendDiagnostic("no input mode for \(bundle)")
      return
    }
    if let controller = NSClassFromString("UIKeyboardInputModeController") as? NSObject.Type,
      let shared = controller.perform(NSSelectorFromString("sharedInputModeController"))?
        .takeUnretainedValue() as? NSObject
    {
      shared.perform(NSSelectorFromString("setCurrentInputMode:"), with: mode)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      self.appendDiagnostic("after controller: \(self.currentIdentifier())")
      if self.currentIdentifier() == identifier { return }
      if let impl = NSClassFromString("UIKeyboardImpl") as? NSObject.Type,
        let active = impl.perform(NSSelectorFromString("activeInstance"))?
          .takeUnretainedValue() as? NSObject
      {
        let setter = NSSelectorFromString("setInputMode:")
        if active.responds(to: setter) { active.perform(setter, with: identifier) }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        self.appendDiagnostic("after impl: \(self.currentIdentifier())")
      }
    }
  }

  private func currentIdentifier() -> String {
    (activeField.textInputMode?.value(forKey: "identifier") as? String) ?? "?"
  }

  private func appendDiagnostic(_ line: String) {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let url = documents.appendingPathComponent("keyboard-diag.txt")
    let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    try? (previous + line + "\n").write(to: url, atomically: true, encoding: .utf8)
  }

  private func dumpInputModeMethods() {
    for name in ["UIKeyboardInputModeController", "UIKeyboardImpl"] {
      guard let cls = NSClassFromString(name) else { continue }
      var count: UInt32 = 0
      guard let methods = class_copyMethodList(cls, &count) else { continue }
      defer { free(methods) }
      var names: [String] = []
      for index in 0..<Int(count) {
        let selector = NSStringFromSelector(method_getName(methods[index]))
        if selector.lowercased().contains("inputmode") { names.append(selector) }
      }
      appendDiagnostic("\(name): \(names.sorted().joined(separator: " "))")
    }
  }

  private func writeKeyboardList() {
    let identifiers = UITextInputMode.activeInputModes.map {
      ($0.value(forKey: "identifier") as? String) ?? "?"
    }
    let current = (activeField.textInputMode?.value(forKey: "identifier") as? String) ?? "?"
    let text = "active: \(identifiers)\ncurrent: \(current)\n"
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    try? text.write(
      to: documents.appendingPathComponent("keyboards.txt"), atomically: true, encoding: .utf8)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    let arguments = ProcessInfo.processInfo.arguments
    writeKeyboardList()
    if arguments.contains("--sync-probe") { return }
    if let index = arguments.firstIndex(of: "--selftest"), index + 1 < arguments.count {
      selfTest(arguments[index + 1])
      return
    }
    // The proxy only learns of programmatic text when the field gains focus, so the
    // command has to be there first.
    if let command, predictionProbe?.hasPrefix("web-") == true,
      let page = Bundle.main.url(forResource: "PredictionField", withExtension: "html") {
      self.command = nil
      webCommand = command
      UIApplication.shared.isIdleTimerDisabled = true
      let web = WKWebView(frame: view.bounds)
      web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      web.navigationDelegate = self
      web.configuration.userContentController.add(self, name: "predictionReport")
      view.addSubview(web)
      web.loadFileURL(page, allowingReadAccessTo: page)
    } else if let command {
      self.command = nil
      status.text = "运行中：\(command)"
      UIApplication.shared.isIdleTimerDisabled = true  // a 30 minute run must not lock the phone
      let run = "@@run \(command)@@"
      if predictionProbe?.hasPrefix("note-") == true {
        activeField.text = Self.notePrefix + run + noteSuffix
        activeField.selectedRange = NSRange(location: (Self.notePrefix + run).utf16.count, length: 0)
      } else { activeField.text = run }
      activeField.becomeFirstResponder()
    } else {
      activeField.becomeFirstResponder()
    }
    if webCommand == nil, let requestedKeyboard {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.selectKeyboard(requestedKeyboard) }
    }
    if arguments.contains("--dump-input-modes") { dumpInputModeMethods() }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let command = webCommand, let edit = predictionProbe else { return }
    webCommand = nil
    // WebKit supplies a bounded window around the caret. The run label and edit
    // belong to the host, so keep just the keyboard's options in the text field.
    let keys = command.split(separator: " ").filter { !$0.hasPrefix("label=") && !$0.hasPrefix("hostedit=") }
    webView.callAsyncJavaScript("start(command, edit)", arguments: [
      "command": "@@run \(keys.joined(separator: " "))@@", "edit": String(edit.dropFirst(4)),
    ], in: nil, in: .page, completionHandler: nil)
    // A page can finish loading before its scene receives the keyboard.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.55) {
      webView.becomeFirstResponder()
      webView.evaluateJavaScript("focusCommand()") { pending, _ in
        // WebKit can finish loading after the native fields would already have switched.
        if pending as? Bool == true, let bundle = self.requestedKeyboard { self.selectKeyboard(bundle) }
      }
    }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.name == "predictionReport", message.frameInfo.isMainFrame,
      var report = message.body as? [String: Any], let edit = predictionProbe else { return }
    report["host_edit"] = edit
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
      let json = String(data: data, encoding: .utf8) { save(json) }
    controller.removeScriptMessageHandler(forName: "predictionReport")
  }

  /// Runs the engine inside this app: the same archive, corpus and replay as the
  /// keyboard, but no extension and no memory limit. It proves the runtime and the
  /// candidates on iOS; only the keyboard's numbers count against phase 0.
  private func selfTest(_ text: String) {
    var options: [String: String] = [:]
    for pair in text.split(separator: " ") {
      let parts = pair.split(separator: "=", maxSplits: 1)
      if parts.count == 2 { options[String(parts[0])] = String(parts[1]) }
    }
    let number: (String, Int) -> Int = { name, fallback in
      options[name].flatMap(Int.init) ?? fallback
    }
    let plugin = (Bundle.main.builtInPlugInsPath ?? "") + "/CassotisKeyboard.appex"
    let dataBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let data = dataBase.appendingPathComponent("Cassotis", isDirectory: true)
    try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    status.text = "自测中：\(text)"
    if options["mode"] == "tabrows" {
      let requests = Bundle.main.path(forResource: "tab_requests", ofType: "tsv") ?? ""
      let thread = Thread { [self] in
        finishSelfTest(TabRowsProbe.runModel(plugin + "/char_lm", requests: requests,
          label: options["label"] ?? "tabrows"))
      }
      thread.qualityOfService = .userInitiated
      thread.start()
      return
    }
    if options["mode"] == "mlplan" {
      let url = URL(fileURLWithPath: plugin + "/char_lm/char_lm.mlmodelc")
      let thread = Thread { [self] in
        finishSelfTest(ModelProbe.plan(url: url, length: Int(options["length"] ?? "64") ?? 64,
          units: options["units"] ?? "ne", label: options["label"] ?? "mlplan"))
      }
      thread.stackSize = 4 << 20
      thread.start()
      return
    }
    if options["mode"] == "mltest" {
      // Core ML alone, from the keyboard's model: no keyboard has to be enabled.
      let url = URL(fileURLWithPath: plugin + "/char_lm/char_lm.mlmodelc")
      let lengths = (options["lengths"] ?? "64,128,256").split(separator: ",").compactMap { Int($0) }
      let thread = Thread { [self] in
        finishSelfTest(ModelProbe.run(url: url, lengths: lengths, units: options["units"] ?? "ne",
          label: options["label"] ?? "mltest"))
      }
      thread.stackSize = 4 << 20
      thread.start()
      return
    }
    EngineBridge.applyMemoryPolicy(options)
    let thread = Thread { [self] in
      let engine = EngineBridge()
      let user = number("learning", 0) == 1 ? data.path + "/user_dict.db" : ""
      if let error = engine.openDictionary(
        plugin + "/dict_sc.db", userDictionary: user, resources: plugin, data: data.path)
      {
        finishSelfTest("{\"error\":\"\(error)\"}")
        return
      }
      // As in the keyboard: wait for the character LM, poll for its ranking.
      let model = number("lm", 1) == 1
      if model { _ = engine.wait(forModel: UInt32(number("wait", 180) * 1000)) }
      let json = engine.replayCorpus(
        plugin + "/corpus.tsv", label: options["label"] ?? "selftest",
        maxKeys: UInt32(number("keys", 10000)), maxSeconds: UInt64(number("seconds", 0)),
        paceMicros: UInt32(number("pace", 0)), sampleEvery: UInt32(number("every", 500)),
        useContext: number("context", 0) == 1, loop: number("loop", 0) == 1,
        poll: model && number("defer", 1) == 1,
        digestPath: data.path + "/digest-selftest.txt", onKey: nil, onSample: nil)
      finishSelfTest(json)
    }
    thread.stackSize = 4 << 20
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  private func finishSelfTest(_ json: String) {
    DispatchQueue.main.async {
      self.save(json)
      self.status.text = "自测完成\n" + json.prefix(600)
      print(json)
    }
  }

  // A mode=type fixture in this two-field test host. The keyboard types nuli,
  // commits, then taps the old slot after 600 ms. Read the actual UITextViews
  // after that tap and before the extension emits its ordinary report.
  private func probePredictionEdit(_ field: UITextView, edit: String) {
    let inNote = edit.hasPrefix("note-")
    let pair = ["pair-full": "（）", "pair-half": "()"][edit]
    let prefix = inNote ? Self.notePrefix : String(pair?.prefix(1) ?? "")
    let suffix = inNote ? noteSuffix : String(pair?.suffix(1) ?? "")
    let anchor = prefix + "努力" + suffix
    guard !probeStarted, field === activeField, field.text == anchor else { return }
    probeStarted = true
    let other = field === textView ? swiftUIView : textView
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
      switch edit {
      case "focus":
        other.contextIdentifier = self.activeField.contextIdentifier
        other.text = "努力"
        other.becomeFirstResponder()
      case "selection": field.selectedRange = NSRange(location: 0, length: 1)
      case "unchanged", "chain", "manual", "note-chain", "note-manual", "pair-full", "pair-half": break
      case "note-left", "note-right", "note-anchor", "note-hidden-right":
        let (original, replacement): (String, String)
        switch edit {
        case "note-left": (original, replacement) = ("原有标题", "已改标题")
        case "note-right": (original, replacement) = ("右侧原文", "右侧改写")
        case "note-anchor": (original, replacement) = ("努力", "改动")
        default: (original, replacement) = ("后续正文", "已改正文")
        }
        field.textStorage.replaceCharacters(in: (anchor as NSString).range(of: original), with: replacement)
      case "busy":
        // Stall just the fixture's main thread across the tap and its 100 ms deadline.
        // The keyboard extension processes the tap in a separate process.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Thread.sleep(forTimeInterval: 0.4) }
      case "middle":
        field.text = "甲乙丙丁"
        field.selectedRange = NSRange(location: 2, length: 0)
      case "trailing":
        field.textStorage.append(NSAttributedString(string: "甲乙"))
      case "longtrailing":
        field.textStorage.append(NSAttributedString(string: String(repeating: "尾", count: 160)))
      case "longleading":
        field.textStorage.insert(NSAttributedString(string: String(repeating: "首", count: 160)), at: 0)
      case "farend", "paragraph":
        let prefix = edit == "farend" ? String(repeating: "前", count: 160) : "第一段。\n"
        field.text = prefix + "努力"
        field.selectedRange = NSRange(location: field.text.utf16.count, length: 0)
      case "storage":
        field.textStorage.replaceCharacters(in: NSRange(location: 0, length: field.textStorage.length), with: "变更")
      case "longer": field.text = "改写文字"
      case "short": field.text = "变"
      case "empty": field.text = ""
      case "replace", "retype": field.text = "改动"
      case "notified":
        field.inputDelegate?.textWillChange(field)
        field.text = "改动"
        field.inputDelegate?.textDidChange(field)
      case "paste": field.paste(itemProviders: [NSItemProvider(object: "粘贴" as NSString)])
      case "range":
        if let range = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument) {
          field.replace(range, withText: "粘贴")
        }
      case "undo": field.undoManager?.undo()
      case "redo":
        field.undoManager?.undo()
        field.undoManager?.redo()
      default: return
      }
      // UIKit's item-provider paste delivers the text asynchronously. Sample
      // after that edit, still before the scripted candidate tap at 600 ms.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
        let beforeRange = field.selectedRange
        let insidePair = pair == nil || (field.markedTextRange == nil &&
          beforeRange == NSRange(location: (prefix + "努力").utf16.count, length: 0))
        let otherRange = other.selectedRange
        let before = [field.text ?? "", other.text ?? ""]
        // At pace=600, read after the last requested key and before the keyboard
        // inserts its own report into the field. Keep expectations on the host.
        let expectedText: String
        let delay: TimeInterval
        switch edit {
        case "unchanged": (expectedText, delay) = ("努力学习", 0.65)
        case "chain": (expectedText, delay) = ("努力学习方法", 1.25)
        case "manual", "note-manual", "pair-full", "pair-half":
          (expectedText, delay) = (prefix + "努力明天" + suffix, 5.45)
        case "retype": (expectedText, delay) = ("改动明天", 5.45)
        case "note-chain": (expectedText, delay) = (Self.notePrefix + "努力学习方法" + suffix, 1.25)
        default: (expectedText, delay) = (before[0], 0.65)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
          let after = [field.text ?? "", other.text ?? ""]
          // An unreported edit beyond the proxy's paragraph can leave the
          // original insertion point valid. Accept only an exact append there.
          var expected = expectedText
          if edit == "note-hidden-right", after[0] != before[0] {
            expected = (before[0] as NSString).replacingCharacters(in: beforeRange, with: "学习")
          }
          let end = expected.utf16.count - suffix.utf16.count
          let expectedRange = expected == before[0] ? beforeRange : NSRange(location: end, length: 0)
          let afterRange = field.selectedRange
          let validSelection = insidePair && (pair == nil || field.markedTextRange == nil)
            && afterRange == expectedRange && other.selectedRange == otherRange
          let report: [String: Any] = ["host_edit": edit, "before_tap": before, "after_tap": after,
            "other_focused": other.isFirstResponder, "selection_length": afterRange.length,
            "before_selection": [beforeRange.location, beforeRange.length],
            "after_selection": [afterRange.location, afterRange.length],
            "unexpected_writes": after == [expected, before[1]] ? 0 : 1,
            "unexpected_selection_changes": validSelection ? 0 : 1]
          if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8) { self.save(json) }
        }
      }
    }
  }

  func textViewDidChange(_ textView: UITextView) {
    if let predictionProbe {
      probePredictionEdit(textView, edit: predictionProbe)
      return
    }
    guard let end = textView.text.range(of: reportEnd),
      let begin = textView.text.range(of: reportBegin, options: .backwards)
    else { return }
    let report = String(textView.text[begin.upperBound..<end.lowerBound])
    saved += 1
    save(report)
    textView.text = ""
    status.text = "已保存第 \(saved) 份报告"
  }

  private func save(_ report: String) {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let folder = documents.appendingPathComponent("reports", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = "report-\(Int(Date().timeIntervalSince1970 * 1000)).json"
    try? report.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
  }
}
