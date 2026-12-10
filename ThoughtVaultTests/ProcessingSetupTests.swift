import XCTest
@testable import ThoughtVault

private final class ProcessingCatalogStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let header = request.value(forHTTPHeaderField: "Authorization")
        let speech = request.url?.query == "output_modalities=transcription"
        let list = speech ? #"{"data":[{"id":"microsoft/mai-transcribe-2"}]}"#
            : #"{"data":[{"id":"anthropic/claude-sonnet-5.5","architecture":{"output_modalities":["text"]}}]}"#
        let status = switch header {
        case "Bearer valid": 200
        case "Bearer partial": speech ? 503 : 200
        default: 401
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                                             httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(list.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ProcessingSetupTests: XCTestCase {
    func testFailedKeychainWriteLeavesBothExistingChoicesAndFallbackUntouched() throws {
        let suite = "ProcessingSetupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("parakeet", forKey: "localTranscriber")
        defaults.set("openAI", forKey: "notulenProvider")
        defaults.set("anthropic", forKey: NotuleGenerator.fallbackProviderKey)

        let selection = try ProcessingSetup.selectOnline(speechIDs: ["microsoft/mai-transcribe-2"],
                                                         textIDs: ["anthropic/claude-sonnet-5.5"], prices: [:],
                                                         currentSpeech: "", currentMinutes: "")
        XCTAssertThrowsError(try selection.apply(defaults: defaults) { throw ProcessingSetup.Issue.rejected })
        XCTAssertEqual(defaults.string(forKey: "localTranscriber"), "parakeet")
        XCTAssertEqual(defaults.string(forKey: "notulenProvider"), "openAI")
        XCTAssertEqual(defaults.string(forKey: NotuleGenerator.fallbackProviderKey), "anthropic")
        XCTAssertNil(defaults.object(forKey: ProcessingSetup.deviceSpecificKey))

        try selection.apply(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "localTranscriber"), "cloudAPI")
        XCTAssertEqual(defaults.string(forKey: "notulenProvider"), NotulenProvider.openRouter.rawValue)
        XCTAssertEqual(defaults.string(forKey: CloudSTTProvider.modelDefaultsKey), "microsoft/mai-transcribe-2")
        XCTAssertEqual(defaults.string(forKey: "openRouterModel"), "anthropic/claude-sonnet-5.5")
        XCTAssertNil(defaults.object(forKey: NotuleGenerator.fallbackProviderKey))
    }

    func testBothCatalogsMustSucceedAndContainAnEligibleModel() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProcessingCatalogStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = try await ProcessingSetup.online(key: "valid", session: session)
        XCTAssertEqual(result.speechModel, "microsoft/mai-transcribe-2")
        XCTAssertEqual(result.minutesModel, "anthropic/claude-sonnet-5.5")
        for (key, issue) in [("invalid", ProcessingSetup.Issue.rejected), ("partial", .unreachable)] {
            do {
                _ = try await ProcessingSetup.online(key: key, session: session)
                XCTFail("Setup should fail for \(key)")
            } catch let error as ProcessingSetup.Issue {
                XCTAssertEqual(error, issue)
            } catch { XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertThrowsError(try ProcessingSetup.selectOnline(speechIDs: ["speech"], textIDs: ["anthropic/claude-opus-5.5"],
                                                              prices: [:], currentSpeech: "", currentMinutes: "")) {
            XCTAssertEqual($0 as? ProcessingSetup.Issue, .noMinutes)
        }
    }

    func testNetworkServicesCannotBeCalledOnDevice() {
        XCTAssertTrue(ProcessingSetup.isLoopback("http://[::1]:11434"))
        XCTAssertTrue(ProcessingSetup.isLoopback("http://localhost:11434"))
        XCTAssertFalse(ProcessingSetup.isLoopback("http://localhost@example.org"))
        XCTAssertFalse(ProcessingSetup.isLoopback("http://192.168.10.2"))
    }

    func testCloudConnectionOnlyReadyPasses() {
        XCTAssertEqual(KeyTestOutcome(connection: .ready), .passed)
        XCTAssertEqual(KeyTestOutcome(connection: .keyRejected), .rejected)
        XCTAssertEqual(KeyTestOutcome(connection: .unreachable), .inconclusive)
        XCTAssertEqual(KeyTestOutcome(connection: .keyMissing), .inconclusive)
    }

    func testKeyTestOutcomeFromStatus() {
        XCTAssertEqual(KeyTestOutcome(status: 200), .passed)
        XCTAssertEqual(KeyTestOutcome(status: 401), .rejected)
        XCTAssertEqual(KeyTestOutcome(status: 403), .rejected)
        XCTAssertEqual(KeyTestOutcome(status: 500), .inconclusive)
        XCTAssertEqual(KeyTestOutcome(status: nil), .inconclusive)
    }

    func testHostedPickersStillReceiveARefusedKeyStatus() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProcessingCatalogStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let anthropic = await AnthropicLLMService(model: "m", apiKey: "rejected", session: session).fetchModelList()
        XCTAssertEqual(anthropic.status, 401)
        XCTAssertTrue(anthropic.models.isEmpty)
        let openAI = await OpenAICompatibleLLMService(baseURL: OpenAICompatibleLLMService.openAIBaseURL, model: "m",
                                                      apiKey: "rejected", session: session).fetchModelList()
        XCTAssertEqual(openAI.status, 401)
        XCTAssertTrue(openAI.models.isEmpty)
    }

    func testRealLocalProcessingWithOptInFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["TV_PROCESSING_SMOKE_AUDIO"] else {
            throw XCTSkip("Set TEST_RUNNER_TV_PROCESSING_SMOKE_AUDIO to a synthetic audio fixture.")
        }
        let url = URL(fileURLWithPath: path)
        let model = LocalTranscriberFactory.defaultWhisperModel
        XCTAssertTrue(WhisperModelStore.isInstalled(model))
        let clock = ContinuousClock()
        let started = clock.now
        let text = try await WhisperKitTranscriber(model: model).transcribe(url: url, profileId: nil, onProgress: { _ in })
        let transcriptionTime = started.duration(to: clock.now)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("offertes"))

        let address = "http://127.0.0.1:11476"
        let service = OpenAICompatibleLLMService(baseURL: address, model: "llama3.2")
        let models = await service.fetchModelsOllamaTags(localOnly: true)
        XCTAssertTrue(models?.contains("llama3.2:latest") == true)
        let minutesStart = clock.now
        let html = try await NotuleGenerator(service: service, provider: .ollama).generate(
            transcription: text, profile: .zakelijk, participants: [], quickNote: nil, createdAt: Date(), corrections: []
        )
        let minutesTime = minutesStart.duration(to: clock.now)
        XCTAssertTrue(html.localizedCaseInsensitiveContains("offerte"))
        print("Processing smoke: local WhisperKit \(transcriptionTime), local Ollama \(minutesTime)")
    }

}
