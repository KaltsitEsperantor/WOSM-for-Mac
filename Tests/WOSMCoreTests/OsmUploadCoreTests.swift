import XCTest
import WOSMNative
@testable import WOSMCore

final class OsmChangeSerializerTests: XCTestCase {
    private func makeBaselineDocument() -> (MapDocument, MapFeature, MapFeature) {
        let document = MapDocument()
        let dataset = OsmDataset()
        let p1 = GeoPoint(longitude: 10.0, latitude: 50.0)
        let p2 = GeoPoint(longitude: 10.001, latitude: 50.0)
        dataset.nodes[1] = OsmNode(id: 1, version: 2, point: p1, tags: [:])
        dataset.nodes[2] = OsmNode(id: 2, version: 2, point: p2, tags: [:])
        dataset.ways[10] = OsmWay(id: 10, version: 3, nodeIds: [1, 2], tags: ["highway": "residential"])
        document.osm = dataset
        let way = MapFeature(
            geometryType: .lineString,
            parts: [[p1, p2]],
            attributes: ["highway": "residential"],
            osm: OsmFeatureMetadata(primitiveType: .way, id: 10, version: 3, nodeReferences: [
                OsmNodeReference(id: 1, version: 2, point: p1),
                OsmNodeReference(id: 2, version: 2, point: p2),
            ]))
        document.features = [way]
        document.markClean(compactOsmHistory: true)
        return (document, way, MapFeature())
    }

    func testBuildProducesNoChangesForUnmodifiedDocument() throws {
        let (document, _, _) = makeBaselineDocument()
        let build = try OsmChangeSerializer.build(document: document, changesetId: 0)
        XCTAssertEqual(build.totalCount, 0)
        XCTAssertEqual(build.createCount, 0)
        XCTAssertEqual(build.modifyCount, 0)
        XCTAssertEqual(build.deleteCount, 0)
        XCTAssertTrue(build.xml.contains("<osmChange"))
        XCTAssertFalse(build.xml.contains("<create>"))
        // Building must not mutate the caller's document.
        XCTAssertEqual(document.features[0].osm?.id, 10)
        XCTAssertTrue(document.features[0].osm?.nodeReferences.allSatisfy { $0.id > 0 } ?? false)
    }

    func testBuildDetectsModifiedWayAndMovedNode() throws {
        let (document, way, _) = makeBaselineDocument()
        let moved = GeoPoint(longitude: 10.0015, latitude: 50.0001)
        way.parts[0][1] = moved
        way.invalidateGeometry()
        let build = try OsmChangeSerializer.build(document: document, changesetId: 77)
        // Moving a vertex modifies the existing node; the way's node list is unchanged.
        XCTAssertEqual(build.modifyCount, 1)
        XCTAssertEqual(build.createCount, 0)
        XCTAssertEqual(build.deleteCount, 0)
        XCTAssertTrue(build.xml.contains("<modify>"))
        XCTAssertTrue(build.xml.contains("id=\"2\" version=\"2\" changeset=\"77\" lat=\"50.0001\" lon=\"10.0015\""))
        XCTAssertFalse(build.xml.contains("<way id=\"10\""))
    }

    func testBuildCreatesNewObjectsAndDeletesRemovedFeatures() throws {
        let (document, _, _) = makeBaselineDocument()
        // Delete the original way → should delete way 10 and its now-unreferenced nodes 1 and 2.
        document.features.removeAll()
        let poi = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 10.5, latitude: 50.5)]], attributes: ["amenity": "cafe", "name": "Cafe", "_private": "skip"])
        let line = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 10.2, latitude: 50.2), GeoPoint(longitude: 10.3, latitude: 50.3)]], attributes: ["highway": "path"])
        document.features = [poi, line]
        let build = try OsmChangeSerializer.build(document: document, changesetId: 0)
        XCTAssertEqual(build.createCount, 4) // node (poi) + 2 nodes + way (line)
        XCTAssertEqual(build.deleteCount, 3) // way 10 + nodes 2, 1
        XCTAssertTrue(build.xml.contains("<create>"))
        XCTAssertTrue(build.xml.contains("<delete if-unused=\"true\">"))
        // Private tags are skipped by the serializer.
        XCTAssertFalse(build.xml.contains("_private"))
        // Delete entries are ordered relation/way/node and have no child elements.
        XCTAssertTrue(build.xml.contains("<way id=\"10\" version=\"3\" changeset=\"0\" />"))
        XCTAssertTrue(build.xml.contains("<node id=\"2\" version=\"2\" changeset=\"0\" />"))
        XCTAssertTrue(build.xml.contains("<node id=\"1\" version=\"2\" changeset=\"0\" />"))
        // Tags are sorted by key ordinal.
        let amenityIndex = build.xml.range(of: "k=\"amenity\"")!.lowerBound
        let nameIndex = build.xml.range(of: "k=\"name\"")!.lowerBound
        XCTAssertLessThan(amenityIndex, nameIndex)
    }

    func testBuildReusesExistingNodeForNewWayAtSameCoordinate() throws {
        let (document, _, _) = makeBaselineDocument()
        let p2 = GeoPoint(longitude: 10.001, latitude: 50.0)
        let branch = MapFeature(geometryType: .lineString,
                                parts: [[p2, GeoPoint(longitude: 10.002, latitude: 50.0)]],
                                attributes: ["highway": "service"])
        document.features.append(branch)
        let build = try OsmChangeSerializer.build(document: document, changesetId: 0)
        XCTAssertEqual(build.createCount, 2) // one new node (-1) + one new way (-2)
        XCTAssertEqual(build.modifyCount, 0)
        let way = build.dataset.ways.values.first { $0.id < 0 }
        XCTAssertEqual(way?.nodeIds.first, 2) // reused existing node 2
        XCTAssertEqual(way?.nodeIds.count, 2)
        XCTAssertLessThan(way?.nodeIds.last ?? 0, 0)
    }

    func testBuildRejectsMultipartFeature() {
        let document = MapDocument()
        let feature = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0)], [GeoPoint(longitude: 0, latitude: 1), GeoPoint(longitude: 1, latitude: 1)]])
        document.features = [feature]
        XCTAssertThrowsError(try OsmChangeSerializer.build(document: document, changesetId: 0)) { error in
            XCTAssertTrue(error.localizedDescription.contains("multipart geometry"))
        }
    }

    func testParseDiffMappingsAndCoverageValidation() throws {
        let diff = """
        <diffResult version="0.6" generator="osm">
          <node old_id="-1" new_id="123" new_version="1" />
          <way old_id="-2" new_id="456" new_version="1" />
          <node old_id="5" new_id="5" new_version="3" />
        </diffResult>
        """
        let mappings = OsmChangeSerializer.parseDiffMappings(diff)
        XCTAssertEqual(mappings[OsmObjectKey(type: .node, id: -1)]?.newId, 123)
        XCTAssertEqual(mappings[OsmObjectKey(type: .way, id: -2)]?.newVersion, 1)
        XCTAssertEqual(mappings[OsmObjectKey(type: .node, id: 5)]?.newVersion, 3)

        let batch = "<osmChange version=\"0.6\"><create><node id=\"-1\" version=\"1\" changeset=\"0\" lat=\"1\" lon=\"2\" /><way id=\"-2\" version=\"1\" changeset=\"0\"><nd ref=\"-1\" /></way></create></osmChange>"
        XCTAssertNoThrow(try OsmChangeSerializer.validateResponseCoversBatch(batchXml: batch, mappings: mappings))
        let missingBatch = "<osmChange version=\"0.6\"><create><node id=\"-3\" version=\"1\" changeset=\"0\" lat=\"1\" lon=\"2\" /></create></osmChange>"
        XCTAssertThrowsError(try OsmChangeSerializer.validateResponseCoversBatch(batchXml: missingBatch, mappings: mappings)) { error in
            XCTAssertTrue(error.localizedDescription.contains("diffResult did not include node -3"))
        }
    }

    func testApplyDiffResultAssignsNewIdentityAndMarksClean() throws {
        let (document, _, _) = makeBaselineDocument()
        let poi = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 10.5, latitude: 50.5)]], attributes: ["amenity": "cafe"])
        document.features.append(poi)
        let build = try OsmChangeSerializer.build(document: document, changesetId: 99)
        XCTAssertEqual(build.createCount, 1)
        let newId = build.dataset.nodes.values.first { $0.id < 0 }!.id
        let diff = "<diffResult version=\"0.6\"><node old_id=\"\(newId)\" new_id=\"999\" new_version=\"1\" /></diffResult>"
        try OsmChangeSerializer.applyDiffResult(document: document, build: build, responseXml: diff)
        XCTAssertEqual(poi.osm?.id, 999)
        XCTAssertEqual(poi.osm?.version, 1)
        XCTAssertNotNil(document.osm?.nodes[999])
        XCTAssertNil(document.osm?.nodes[newId])
        XCTAssertFalse(document.isDirty)
        XCTAssertNotNil(document.originalOsm?.nodes[999])
    }

    func testCreateBatchesFollowsPhaseOrderAndChunks() {
        let xml = """
        <osmChange version="0.6" generator="test">
          <create>
            <node id="-1" version="1" changeset="0" lat="1" lon="1" />
            <node id="-2" version="1" changeset="0" lat="2" lon="2" />
            <node id="-3" version="1" changeset="0" lat="3" lon="3" />
            <way id="-4" version="1" changeset="0"><nd ref="-1" /><nd ref="-2" /></way>
          </create>
          <modify>
            <node id="10" version="2" changeset="0" lat="1" lon="1" />
          </modify>
          <delete if-unused="true">
            <node id="20" version="1" changeset="0" />
          </delete>
        </osmChange>
        """
        let batches = OsmChangeUploadCoordinator.createBatches(changeXml: xml, batchLimit: 2)
        // create nodes (-1,-2) | create nodes (-3) | create ways (-4) | modify node | delete node
        XCTAssertEqual(batches.count, 5)
        XCTAssertEqual(batches.map { $0.label }, ["1/5", "2/5", "3/5", "4/5", "5/5"])
        XCTAssertEqual(batches.map { $0.operation }, ["create", "create", "create", "modify", "delete"])
        XCTAssertEqual(batches.map { $0.primitives.count }, [2, 1, 1, 1, 1])
        XCTAssertEqual(batches[3].primitives[0].id, 10)
        XCTAssertEqual(batches[4].operationAttributes.first?.0, "if-unused")
        // Serialization remaps references using learned mappings and stamps the changeset id.
        let mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)] = [OsmObjectKey(type: .node, id: -1): (501, 1), OsmObjectKey(type: .node, id: -2): (502, 1)]
        let wayBatchXml = OsmChangeUploadCoordinator.serializeBatch(batches[2], changesetId: 42, mappings: mappings)
        XCTAssertTrue(wayBatchXml.contains("<way id=\"-4\" version=\"1\" changeset=\"42\">"))
        XCTAssertTrue(wayBatchXml.contains("<nd ref=\"501\" />"))
        XCTAssertTrue(wayBatchXml.contains("<nd ref=\"502\" />"))
        let deleteXml = OsmChangeUploadCoordinator.serializeBatch(batches[4], changesetId: 42, mappings: mappings)
        XCTAssertTrue(deleteXml.contains("<delete if-unused=\"true\">"))
        XCTAssertTrue(deleteXml.contains("<node id=\"20\" version=\"1\" changeset=\"42\" />"))
    }

    func testRestampReplacesChangesetAttribute() {
        let xml = "<osmChange><create><node id=\"-1\" version=\"1\" changeset=\"0\" lat=\"1\" lon=\"1\" /></create></osmChange>"
        let restamped = OsmChangeUploadCoordinator.restamp(xml, changesetId: 321)
        XCTAssertTrue(restamped.contains("changeset=\"321\""))
        XCTAssertFalse(restamped.contains("changeset=\"0\""))
    }
}

final class OsmAccountStoreTests: XCTestCase {
    private var store: OsmAccountStore!
    private var tempFile: URL!

    override func setUp() {
        tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-accounts-\(UUID().uuidString).json")
        store = OsmAccountStore(fileURL: tempFile, credentialStore: MemoryCredentialStore())
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempFile)
    }

    func testSaveLoadActivatesSingleAccountAndKeepsSecretsOutOfFile() throws {
        var account = OsmAccount()
        account.displayName = "Alice"
        account.authenticationMethod = .basicPassword
        account.userName = "alice"
        try store.saveAccount(account, secret: "secret-password")
        let loaded = try store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertTrue(loaded[0].isActive)
        let text = try String(contentsOf: tempFile, encoding: .utf8)
        XCTAssertFalse(text.contains("secret-password"))
        XCTAssertTrue(text.contains("\"DisplayName\" : \"Alice\""))
        XCTAssertEqual(store.getCredential(loaded[0])?.secret, "secret-password")
        XCTAssertTrue(store.hasCredential(loaded[0]))
    }

    func testDisplayNameOnlyEditKeepsStoredCredential() throws {
        var account = OsmAccount()
        account.displayName = "Alice"
        account.authenticationMethod = .basicPassword
        account.userName = "alice"
        try store.saveAccount(account, secret: "pw")
        account.displayName = "Alice Renamed"
        try store.saveAccount(account, secret: nil)
        XCTAssertEqual(store.getCredential(account)?.secret, "pw")
    }

    func testChangingUserNameWithoutNewSecretDeletesCredential() throws {
        var account = OsmAccount()
        account.displayName = "Alice"
        account.authenticationMethod = .basicPassword
        account.userName = "alice"
        try store.saveAccount(account, secret: "pw")
        account.userName = "bob"
        try store.saveAccount(account, secret: nil)
        XCTAssertNil(store.getCredential(account))
    }

    func testSecondAccountBecomesActiveOnlyWhenFlagged() throws {
        var first = OsmAccount()
        first.displayName = "First"
        first.authenticationMethod = .basicPassword
        first.userName = "a"
        try store.saveAccount(first, secret: "1")
        var second = OsmAccount()
        second.displayName = "Second"
        second.authenticationMethod = .basicPassword
        second.userName = "b"
        second.isActive = true
        try store.saveAccount(second, secret: "2")
        let loaded = try store.load()
        XCTAssertEqual(loaded.filter { $0.isActive }.count, 1)
        XCTAssertEqual(loaded.first { $0.isActive }?.displayName, "Second")
        try store.setActive(first.id)
        XCTAssertEqual(store.getActive()?.displayName, "First")
        try store.delete(first.id)
        XCTAssertEqual(store.getActive()?.displayName, "Second")
        XCTAssertNil(store.getCredential(first))
    }

    func testValidationRules() {
        var account = OsmAccount()
        account.displayName = ""
        XCTAssertThrowsError(try OsmAccountStore.validate(account))
        account.displayName = "ok"
        account.authenticationMethod = .basicPassword
        account.userName = ""
        XCTAssertThrowsError(try OsmAccountStore.validate(account))
        account.userName = "user"
        account.apiBaseUrl = "http://example.com/"
        XCTAssertThrowsError(try OsmAccountStore.validate(account))
        account.apiBaseUrl = "http://127.0.0.1:8080/"
        XCTAssertNoThrow(try OsmAccountStore.validate(account))
        account.apiBaseUrl = "https://api.openstreetmap.org/"
        account.authenticationMethod = .oauth2
        account.oauthPort = 0
        XCTAssertThrowsError(try OsmAccountStore.validate(account))
        account.oauthPort = 8111
        account.oauthRedirectUri = "https://example.com/callback"
        XCTAssertThrowsError(try OsmAccountStore.validate(account))
        account.oauthRedirectUri = "http://127.0.0.1:8111/oauth_authorization"
        XCTAssertNoThrow(try OsmAccountStore.validate(account))
    }

    func testCredentialApplyBuildsAuthHeaders() throws {
        var request = URLRequest(url: URL(string: "https://api.openstreetmap.org/api/0.6/user/details")!)
        try OsmAccountCredential(method: .oauth2, userName: "alice", secret: " token123 ").apply(to: &request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token123")
        var basic = URLRequest(url: request.url!)
        try OsmAccountCredential(method: .basicPassword, userName: "alice", secret: "pw").apply(to: &basic)
        let expected = "Basic " + Data("alice:pw".utf8).base64EncodedString()
        XCTAssertEqual(basic.value(forHTTPHeaderField: "Authorization"), expected)
        var missing = URLRequest(url: request.url!)
        XCTAssertThrowsError(try OsmAccountCredential(method: .oauth2, userName: "", secret: " ").apply(to: &missing))
    }

    func testOAuthPKCERoundTripURLFormatting() {
        // PKCE challenge must be base64url without padding of the SHA-256 of the verifier.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let challenge = OAuth20ServiceBase64.base64URL(WOSMSHA256Data(Data(verifier.utf8)))
        XCTAssertEqual(challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}

enum OAuth20ServiceBase64 {
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
