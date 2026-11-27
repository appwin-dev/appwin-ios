import XCTest
@_spi(Appwin) @testable import AppwinCore

private final class MemoryCache: ExperimentsCache, @unchecked Sendable {
  private let lock = NSLock()
  private var entry: ExperimentsCacheEntry?

  init(_ entry: ExperimentsCacheEntry? = nil) { self.entry = entry }

  func load() -> ExperimentsCacheEntry? {
    lock.lock()
    defer { lock.unlock() }
    return entry
  }

  func save(_ entry: ExperimentsCacheEntry) {
    lock.lock()
    defer { lock.unlock() }
    self.entry = entry
  }
}

private final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var _events: [(String, [String: AnalyticsValue])] = []
  private var _etags: [String?] = []

  var events: [(String, [String: AnalyticsValue])] {
    lock.lock()
    defer { lock.unlock() }
    return _events
  }

  var etags: [String?] {
    lock.lock()
    defer { lock.unlock() }
    return _etags
  }

  func emit(_ name: String, _ props: [String: AnalyticsValue]) {
    lock.lock()
    defer { lock.unlock() }
    _events.append((name, props))
  }

  func sawEtag(_ etag: String?) {
    lock.lock()
    defer { lock.unlock() }
    _etags.append(etag)
  }
}

final class ExperimentsTests: XCTestCase {
  private let paywallControl = Data(#"{"flags":{"paywall_q4":"control","beta":true,"off":false}}"#.utf8)
  private let paywallTest = Data(#"""
    {"flags":{"paywall_q4":"test"},"payloads":{"paywall_q4":{"title":"Essai gratuit","trial":true}}}
    """#.utf8)

  private func makeStore(
    cache: MemoryCache, recorder: Recorder, wait: Duration = .milliseconds(1500)
  ) -> ExperimentsStore {
    ExperimentsStore(cache: cache, firstLaunchWait: wait) { recorder.emit($0, $1) }
  }

  // MARK: - Cache

  /// A cached launch freezes on the cache at once; the refresh only updates
  /// the disk, for the next launch.
  func testCachedLaunchFreezesOnTheCacheAndRefreshesForTheNextLaunch() async {
    let cache = MemoryCache(ExperimentsCacheEntry(etag: "W/\"1\"", body: paywallControl))
    let recorder = Recorder()
    let store = makeStore(cache: cache, recorder: recorder)
    let fresh = paywallTest
    store.start { etag in
      recorder.sawEtag(etag)
      return .fresh(body: fresh, etag: "W/\"2\"")
    }

    let variant = await store.variant("paywall_q4")
    XCTAssertEqual(variant, "control")
    // Let the refresh land, then read again: still the session's value.
    try? await Task.sleep(for: .milliseconds(50))
    let again = await store.variant("paywall_q4")
    XCTAssertEqual(again, "control")
    XCTAssertEqual(recorder.etags, ["W/\"1\""])
    XCTAssertEqual(cache.load(), ExperimentsCacheEntry(etag: "W/\"2\"", body: paywallTest))

    // Next launch: the new answer.
    let next = makeStore(cache: cache, recorder: recorder)
    let nextVariant = await next.variant("paywall_q4")
    XCTAssertEqual(nextVariant, "test")
  }

  func testNotModifiedKeepsTheCache() async {
    let entry = ExperimentsCacheEntry(etag: "W/\"1\"", body: paywallControl)
    let cache = MemoryCache(entry)
    let store = makeStore(cache: cache, recorder: Recorder())
    store.start { _ in .notModified }
    try? await Task.sleep(for: .milliseconds(50))
    let variant = await store.variant("paywall_q4")
    XCTAssertEqual(variant, "control")
    XCTAssertEqual(cache.load(), entry)
  }

  /// First launch: a reader waits for the answer when it comes in time.
  func testFirstLaunchWaitsForTheAnswer() async {
    let cache = MemoryCache()
    let store = makeStore(cache: cache, recorder: Recorder())
    let fresh = paywallTest
    store.start { etag in
      XCTAssertNil(etag)
      try? await Task.sleep(for: .milliseconds(100))
      return .fresh(body: fresh, etag: nil)
    }
    let variant = await store.variant("paywall_q4")
    XCTAssertEqual(variant, "test")
  }

  /// First launch, slow server: the default after the wait, for the whole
  /// session, and the late answer is cached for the next launch.
  func testFirstLaunchFallsBackAfterTheWaitAndStaysFrozen() async {
    let cache = MemoryCache()
    let store = makeStore(cache: cache, recorder: Recorder(), wait: .milliseconds(50))
    let fresh = paywallTest
    store.start { _ in
      try? await Task.sleep(for: .milliseconds(300))
      return .fresh(body: fresh, etag: "W/\"9\"")
    }
    let early = await store.variant("paywall_q4")
    XCTAssertNil(early)
    try? await Task.sleep(for: .milliseconds(400))
    let late = await store.variant("paywall_q4")
    XCTAssertNil(late)
    XCTAssertEqual(cache.load()?.etag, "W/\"9\"")
  }

  // MARK: - Offline and errors

  func testOfflineFirstLaunchAnswersNil() async {
    let store = makeStore(cache: MemoryCache(), recorder: Recorder())
    store.start { _ in .failed }
    let variant = await store.variant("paywall_q4")
    XCTAssertNil(variant)
    let config = await store.config("paywall_q4", as: [String: String].self)
    XCTAssertNil(config)
  }

  func testOfflineWithACacheKeepsTheCachedVariant() async {
    let cache = MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallControl))
    let store = makeStore(cache: cache, recorder: Recorder())
    store.start { _ in .failed }
    let variant = await store.variant("paywall_q4")
    XCTAssertEqual(variant, "control")
  }

  func testUnknownKeyOffFlagAndMalformedBodyAnswerNil() async {
    let cache = MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallControl))
    let store = makeStore(cache: cache, recorder: Recorder())
    let unknown = await store.variant("nope")
    XCTAssertNil(unknown)
    let off = await store.variant("off")
    XCTAssertNil(off)
    let beta = await store.variant("beta")
    XCTAssertEqual(beta, "true")

    // A body without `flags` is neither used nor cached.
    let empty = MemoryCache()
    let broken = makeStore(cache: empty, recorder: Recorder())
    broken.start { _ in .fresh(body: Data("<html>".utf8), etag: nil) }
    let none = await broken.variant("paywall_q4")
    XCTAssertNil(none)
    XCTAssertNil(empty.load())
  }

  // MARK: - Payloads

  func testConfigDecodesThePayloadAndToleratesItsAbsence() async {
    struct Paywall: Decodable, Equatable { let title: String; let trial: Bool }
    let store = makeStore(
      cache: MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallTest)), recorder: Recorder())
    let config = await store.config("paywall_q4", as: Paywall.self)
    XCTAssertEqual(config, Paywall(title: "Essai gratuit", trial: true))
    let wrongType = await store.config("paywall_q4", as: [Int].self)
    XCTAssertNil(wrongType)

    // A server that does not send `payloads` yet.
    let bare = makeStore(
      cache: MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallControl)), recorder: Recorder())
    let missing = await bare.config("paywall_q4", as: Paywall.self)
    XCTAssertNil(missing)
    let variant = await bare.variant("paywall_q4")
    XCTAssertEqual(variant, "control")
  }

  // MARK: - Exposure and $feature

  func testExposureIsSentOncePerKeyAndSession() async {
    let recorder = Recorder()
    let store = makeStore(
      cache: MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallTest)), recorder: recorder)
    _ = await store.variant("paywall_q4")
    _ = await store.variant("paywall_q4")
    _ = await store.config("paywall_q4", as: [String: AnyDecodable].self)
    _ = await store.variant("unknown")
    XCTAssertEqual(recorder.events.count, 1)
    XCTAssertEqual(recorder.events.first?.0, "experiment_exposure")
    XCTAssertEqual(recorder.events.first?.1, ["key": "paywall_q4", "variant": "test"])
  }

  /// The SDK sends it itself: an app's own `track` must not forge exposures.
  func testExposureNameIsReserved() {
    XCTAssertTrue(AnalyticsValidation.reservedNames.contains("experiment_exposure"))
  }

  func testFeaturePropsListTheFlagsTheDeviceIsIn() async {
    let store = makeStore(
      cache: MemoryCache(ExperimentsCacheEntry(etag: nil, body: paywallControl)), recorder: Recorder())
    XCTAssertEqual(store.featureProps(), ["$feature/paywall_q4": "control", "$feature/beta": true])

    let firstLaunch = makeStore(cache: MemoryCache(), recorder: Recorder())
    XCTAssertEqual(firstLaunch.featureProps(), [:])
  }

  /// Every event the pipeline queues carries the `$feature/*` props, the
  /// automatic ones included.
  func testPipelineStampsFeatureProps() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("appwin-experiments-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let prefs = InMemoryAnalyticsPrefs()
    let keyPrefix = "appwin.analytics.test."
    let consentStore = ConsentStore(prefs: prefs, keyPrefix: keyPrefix)
    consentStore.set(.granted, for: nil)
    let store = EventStore(directory: directory, maxBatch: 500, maxQueueEvents: 10_000)
    let config = AnalyticsConfig()
    let pipeline = EventPipeline(
      store: store,
      sessions: SessionManager(
        prefs: prefs, keyPrefix: keyPrefix, appVersion: "1.0",
        timeout: config.sessionTimeout, maxAge: config.maxSessionAge,
        deviceKnownBeforeConfigure: false),
      consentStore: consentStore,
      sender: NeverSender(),
      config: config,
      prefs: prefs,
      keyPrefix: keyPrefix,
      reauthorize: { true },
      featureProps: { ["$feature/paywall_q4": "test"] })

    await pipeline.enqueue(
      name: "purchase", screen: nil, props: ["plan": "pro"], occurredAt: Date())
    await pipeline.enqueueAutomatic(
      name: "experiment_exposure", props: ["key": "paywall_q4"], occurredAt: Date())
    let current = directory.appendingPathComponent("current.jsonl")
    let lines = try String(contentsOf: current, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    let events = try lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    XCTAssertFalse(events.isEmpty)
    for event in events {
      let props = try XCTUnwrap(event["props"] as? [String: Any], "\(event["name"] ?? "?")")
      XCTAssertEqual(props["$feature/paywall_q4"] as? String, "test")
    }
    let purchase = try XCTUnwrap(events.first { $0["name"] as? String == "purchase" })
    XCTAssertEqual((purchase["props"] as? [String: Any])?["plan"] as? String, "pro")
  }
}

private struct NeverSender: EventSender {
  func send(lines: [String]) async -> SendOutcome { .ok }
}

/// Decodes any JSON value, for reading a payload without a type of its own.
private struct AnyDecodable: Decodable {}
