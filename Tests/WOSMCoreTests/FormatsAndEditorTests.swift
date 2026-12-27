import XCTest
@testable import WOSMCore

final class SpatialFormatTests: XCTestCase {
    private func sampleDocument() -> MapDocument {
        let document = MapDocument()
        let point = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 13.3777, latitude: 52.5163)]], attributes: ["name": "Gate", "tourism": "attraction"])
        let line = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 13.378, latitude: 52.517), GeoPoint(longitude: 13.39, latitude: 52.517)]], attributes: ["name": "Road", "highway": "primary"])
        let ring = [GeoPoint(longitude: 13.36, latitude: 52.51), GeoPoint(longitude: 13.37, latitude: 52.51), GeoPoint(longitude: 13.37, latitude: 52.52), GeoPoint(longitude: 13.36, latitude: 52.52), GeoPoint(longitude: 13.36, latitude: 52.51)]
        let polygon = MapFeature(geometryType: .polygon, parts: [ring], attributes: ["name": "Park", "leisure": "park"])
        document.features = [point, line, polygon]
        document.invalidateSpatialIndex()
        return document
    }

    func testGeoJsonReadAndRoundTrip() throws {
        let json = """
        {"type":"FeatureCollection","features":[
          {"type":"Feature","properties":{"name":"A","n":3,"flag":true},"geometry":{"type":"Point","coordinates":[10,20]}},
          {"type":"Feature","properties":{"highway":"trunk"},"geometry":{"type":"LineString","coordinates":[[10,20],[11,21],[12,21]]}},
          {"type":"Feature","properties":{"building":"yes"},"geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,1],[0,0]],[[0.2,0.2],[0.4,0.2],[0.4,0.4],[0.2,0.2]]]}}
        ]}
        """
        let document = try GeoJsonSpatialFormat.read(data: Data(json.utf8), options: SpatialImportOptions())
        XCTAssertEqual(document.features.count, 3)
        XCTAssertEqual(document.features[0].attributes["name"], "A")
        XCTAssertEqual(document.features[0].attributes["n"], "3")
        XCTAssertEqual(document.features[0].attributes["flag"], "true")
        XCTAssertEqual(document.features[1].geometryType, .lineString)
        XCTAssertEqual(document.features[1].parts[0].count, 3)
        XCTAssertEqual(document.features[2].geometryType, .polygon)
        XCTAssertEqual(document.features[2].parts.count, 2)

        let data = try GeoJsonSpatialFormat.write(document: sampleDocument())
        let reread = try GeoJsonSpatialFormat.read(data: data, options: SpatialImportOptions())
        XCTAssertEqual(reread.features.count, 3)
        XCTAssertEqual(reread.features.map { $0.geometryType }, [.point, .lineString, .polygon])
        XCTAssertEqual(reread.features[2].attributes["name"], "Park")
    }

    func testGeoJsonImportWithWebMercatorProjection() throws {
        let radius = 6378137.0
        let x = radius * 10.0 * Double.pi / 180.0
        let y = radius * log(tan(Double.pi / 4 + 20.0 * Double.pi / 180.0 / 2))
        let json = "{\"type\":\"Feature\",\"properties\":{},\"geometry\":{\"type\":\"Point\",\"coordinates\":[\(x),\(y)]}}"
        var options = SpatialImportOptions()
        options.sourceProjectionId = "epsg:3857"
        let document = try GeoJsonSpatialFormat.read(data: Data(json.utf8), options: options)
        let point = document.features[0].points[0]
        XCTAssertEqual(point.longitude, 10, accuracy: 1e-6)
        XCTAssertEqual(point.latitude, 20, accuracy: 1e-6)
    }

    func testOsmXmlWriteAndReadRoundTrip() throws {
        let document = sampleDocument()
        let xml = try OsmXmlFormat.write(document: document)
        XCTAssertTrue(xml.contains("<osm version=\"0.6\""))
        XCTAssertTrue(xml.contains("<tag k=\"highway\" v=\"primary\"/>"))
        // The polygon's closing node must reuse the first node id (closed way).
        let nodeIds = document.features[2].osm?.nodeReferences.map { $0.id } ?? []
        XCTAssertEqual(nodeIds.count, 5)
        XCTAssertEqual(nodeIds.first, nodeIds.last)
        // Features now carry OSM metadata.
        XCTAssertEqual(document.features[0].osm?.primitiveType, .node)
        XCTAssertEqual(document.features[1].osm?.primitiveType, .way)
        XCTAssertLessThan(document.features[0].osm?.id ?? 0, 0)

        let reread = try OsmXmlFormat.read(data: Data(xml.utf8), options: SpatialImportOptions())
        XCTAssertEqual(reread.features.count, 3)
        let names = Set(reread.features.compactMap { $0.attributes["name"] })
        XCTAssertEqual(names, Set(["Gate", "Road", "Park"]))
        let park = reread.features.first { $0.attributes["name"] == "Park" }
        XCTAssertEqual(park?.geometryType, .polygon)
        XCTAssertNotNil(reread.osm)
    }

    func testGpxKmlGmlRoundTrip() throws {
        let document = sampleDocument()
        let gpx = GpxSpatialFormat.write(document: document)
        let gpxFeatures = try GpxSpatialFormat.read(data: Data(gpx.utf8), options: SpatialImportOptions())
        XCTAssertEqual(gpxFeatures.filter { $0.geometryType == .point }.count, 1)
        XCTAssertEqual(gpxFeatures.filter { $0.geometryType == .lineString }.count, 2) // line + polygon ring as track

        let kml = KmlSpatialFormat.write(document: document)
        let kmlFeatures = try KmlSpatialFormat.read(data: Data(kml.utf8), options: SpatialImportOptions())
        XCTAssertEqual(kmlFeatures.count, 3)
        XCTAssertEqual(kmlFeatures.first { $0.attributes["name"] == "Park" }?.geometryType, .polygon)

        let gml = GmlSpatialFormat.write(document: document)
        let gmlFeatures = try GmlSpatialFormat.read(data: Data(gml.utf8), options: SpatialImportOptions())
        XCTAssertEqual(gmlFeatures.count, 3)
        let gmlPark = gmlFeatures.first { $0.geometryType == .polygon }
        XCTAssertEqual(gmlPark?.parts.first?.count, 5)
        XCTAssertEqual(gmlPark?.parts.first?.first?.longitude ?? 0, 13.36, accuracy: 1e-6)
    }

    func testKmlReadPlacemarkGeometry() throws {
        let kml = """
        <?xml version="1.0"?><kml xmlns="http://www.opengis.net/kml/2.2"><Document>
          <Placemark><name>P</name><Point><coordinates>2.35,48.85,0</coordinates></Point></Placemark>
          <Placemark><name>L</name><LineString><coordinates>2.0,48.0 2.1,48.1</coordinates></LineString></Placemark>
          <Placemark><name>A</name><Polygon><outerBoundaryIs><LinearRing><coordinates>0,0 1,0 1,1 0,1 0,0</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>
        </Document></kml>
        """
        let features = try KmlSpatialFormat.read(data: Data(kml.utf8), options: SpatialImportOptions())
        XCTAssertEqual(features.count, 3)
        XCTAssertEqual(features[0].points[0].longitude, 2.35, accuracy: 1e-9)
        XCTAssertEqual(features[1].geometryType, .lineString)
        XCTAssertEqual(features[2].geometryType, .polygon)
    }

    func testSpatialDataServiceImportAndSaveFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let geoJsonURL = directory.appendingPathComponent("in.geojson")
        let data = try GeoJsonSpatialFormat.write(document: sampleDocument())
        try data.write(to: geoJsonURL)
        XCTAssertEqual(SpatialDataService.detectFormat("/a/b.OSM"), .osmXml)
        XCTAssertEqual(SpatialDataService.detectFormat("/a/b.pbf"), .osmPbf)
        let document = try SpatialDataService.importDocumentSync(path: geoJsonURL.path)
        XCTAssertEqual(document.features.count, 3)
        XCTAssertTrue(document.sourcePath?.hasSuffix("in.geojson") ?? false)
        let osmURL = directory.appendingPathComponent("out.osm")
        try SpatialDataService.saveSync(document: document, to: osmURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: osmURL.path))
        let osmDoc = try SpatialDataService.importDocumentSync(path: osmURL.path)
        XCTAssertEqual(osmDoc.features.count, 3)
        XCTAssertEqual(osmDoc.sourceFormat, .osmXml)
    }
}

final class EditorSessionTests: XCTestCase {
    private func makeSession() -> EditorSession {
        let session = EditorSession()
        session.setDocument(MapDocument())
        return session
    }

    func testAddSelectDeleteUndoRedo() {
        let session = makeSession()
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0, latitude: 0)]], attributes: ["name": "P"])
        session.addFeature(feature)
        XCTAssertEqual(session.document.features.count, 1)
        session.select(feature)
        XCTAssertEqual(session.selectedFeatures.count, 1)
        session.deleteSelected()
        XCTAssertEqual(session.document.features.count, 0)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document.features.count, 1)
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.document.features.count, 0)
        XCTAssertFalse(session.redo())
    }

    func testTranslateSelectedMovesSharedVerticesAndIsUndoable() {
        let session = makeSession()
        let a = GeoPoint(longitude: 10, latitude: 50)
        let b = GeoPoint(longitude: 11, latitude: 50)
        let c = GeoPoint(longitude: 11, latitude: 51)
        let selected = MapFeature(geometryType: .lineString, parts: [[a, b]])
        let neighbor = MapFeature(geometryType: .lineString, parts: [[b, c]])
        session.addFeatures([selected, neighbor])
        session.select(selected)
        // Translation in degrees: 0.5 m north ≈ 4.5e-6 degrees.
        let dLat = 0.5 / 111319.49
        session.translateSelected(dLon: 0, dLat: dLat)
        XCTAssertEqual(selected.parts[0][0].latitude, 50 + dLat, accuracy: 1e-12)
        XCTAssertEqual(selected.parts[0][1].latitude, 50 + dLat, accuracy: 1e-12)
        // Shared vertex on the unselected neighbor moves too.
        XCTAssertEqual(neighbor.parts[0][0].latitude, 50 + dLat, accuracy: 1e-12)
        XCTAssertEqual(neighbor.parts[0][1].latitude, 51, accuracy: 1e-12)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(selected.parts[0][0].latitude, 50, accuracy: 1e-12)
        XCTAssertEqual(neighbor.parts[0][0].latitude, 50, accuracy: 1e-12)
    }

    func testRotateSelectedAndOrthogonalize() {
        let session = makeSession()
        let line = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 0.01, latitude: 0)]])
        session.addFeature(line)
        session.select(line)
        session.rotateSelected(degrees: 90)
        let end = line.parts[0][1]
        XCTAssertEqual(end.longitude, 0.005, accuracy: 1e-6)
        XCTAssertEqual(end.latitude, 0.005, accuracy: 1e-4)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(line.parts[0][1].longitude, 0.01, accuracy: 1e-9)

        let ring = MapFeature(geometryType: .polygon, parts: [[
            GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 0.001, latitude: 0.00002),
            GeoPoint(longitude: 0.001, latitude: 0.001), GeoPoint(longitude: 0, latitude: 0.001),
            GeoPoint(longitude: 0, latitude: 0),
        ]])
        session.addFeature(ring)
        session.select(ring)
        session.orthogonalizeSelected()
        let points = ring.parts[0]
        XCTAssertEqual(points.first, points.last)
        // First edge snapped to an axis (horizontal here).
        XCTAssertEqual(points[0].latitude, points[1].latitude, accuracy: 1e-12)
        // Consecutive edges alternate horizontal / vertical.
        for i in 1..<(points.count - 1) where i + 1 < points.count {
            let sameLat = abs(points[i].latitude - points[i + 1].latitude) < 1e-12
            let sameLon = abs(points[i].longitude - points[i + 1].longitude) < 1e-12
            XCTAssertTrue(sameLat || sameLon)
        }
    }

    func testDraftLineLifecycleAndSnappingFinish() {
        let session = makeSession()
        session.startDraft(at: GeoPoint(longitude: 0, latitude: 0))
        session.appendDraftPoint(GeoPoint(longitude: 1, latitude: 0))
        session.appendDraftPoint(GeoPoint(longitude: 1, latitude: 1))
        XCTAssertEqual(session.draftPoints.count, 3)
        let feature = session.finishDraft(area: false)
        XCTAssertNotNil(feature)
        XCTAssertEqual(feature?.geometryType, .lineString)
        XCTAssertEqual(session.document.features.count, 1)
        XCTAssertTrue(session.selectedFeatures.first === feature)

        session.startDraft(at: GeoPoint(longitude: 0, latitude: 0))
        session.appendDraftPoint(GeoPoint(longitude: 1, latitude: 0))
        XCTAssertNil(session.finishDraft(area: true)) // a triangle needs 3 points
        XCTAssertEqual(session.document.features.count, 1)

        session.startDraft(at: GeoPoint(longitude: 0, latitude: 0))
        session.appendDraftPoint(GeoPoint(longitude: 1, latitude: 0))
        session.appendDraftPoint(GeoPoint(longitude: 0, latitude: 1))
        let polygon = session.finishDraft(area: true)
        XCTAssertEqual(polygon?.geometryType, .polygon)
        XCTAssertEqual(polygon?.parts[0].count, 4)
        XCTAssertEqual(polygon?.parts[0].first, polygon?.parts[0].last)
    }

    func testCopyPasteDuplicateAndTags() {
        let session = makeSession()
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 1, latitude: 2)]], attributes: ["name": "X", "amenity": "cafe"])
        session.addFeature(feature)
        session.select(feature)
        session.copySelected()
        session.pasteFeatures()
        XCTAssertEqual(session.document.features.count, 2)
        XCTAssertNotEqual(session.document.features[0].id, session.document.features[1].id)
        XCTAssertEqual(session.document.features[1].attributes["name"], "X")
        XCTAssertNotEqual(session.document.features[1].parts[0][0], feature.parts[0][0])
        session.select(feature)
        session.copySelectedTags()
        session.select(session.document.features[1])
        session.setAttributes(["name": "Y"], for: session.document.features[1])
        session.pasteTagsToSelection()
        XCTAssertEqual(session.document.features[1].attributes["amenity"], "cafe")
        session.duplicateSelected()
        XCTAssertEqual(session.document.features.count, 3)
    }

    func testMoveVertexMovesSharedVerticesAndUndoRestoresAll() {
        let session = makeSession()
        let a = GeoPoint(longitude: 0, latitude: 0)
        let b = GeoPoint(longitude: 0.001, latitude: 0)
        let c = GeoPoint(longitude: 0.001, latitude: 0.001)
        let first = MapFeature(geometryType: .lineString, parts: [[a, b]])
        let second = MapFeature(geometryType: .lineString, parts: [[b, c]])
        session.addFeatures([first, second])
        session.moveVertex(feature: first, part: 0, index: 1, to: GeoPoint(longitude: 0.002, latitude: 0.002))
        XCTAssertEqual(first.parts[0][1], GeoPoint(longitude: 0.002, latitude: 0.002))
        XCTAssertEqual(second.parts[0][0], GeoPoint(longitude: 0.002, latitude: 0.002))
        XCTAssertEqual(session.commandStack.undoTitle, "Move vertex")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(first.parts[0][1], b)
        XCTAssertEqual(second.parts[0][0], b)
    }

    func testInsertVertexAndDeleteVertex() {
        let session = makeSession()
        let line = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0)]])
        session.addFeature(line)
        session.insertVertex(feature: line, part: 0, segment: 0, at: GeoPoint(longitude: 0.5, latitude: 0))
        XCTAssertEqual(line.parts[0].count, 3)
        session.deleteVertex(feature: line, part: 0, index: 1)
        XCTAssertEqual(line.parts[0].count, 2)
        // Deleting again would leave a single point: the line feature gets removed instead.
        session.deleteVertex(feature: line, part: 0, index: 0)
        XCTAssertEqual(session.document.features.count, 0)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document.features.count, 1)
    }

    func testFilterBySearchableAttributesViaLabel() {
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 13.3777, latitude: 52.5163)]], attributes: ["name": "Brandenburg Gate", "tourism": "attraction"])
        LocalizationService.shared.applyLanguage("en")
        XCTAssertEqual(MapFeatureLabeler.label(for: feature), "Brandenburg Gate")
        let styled = VectorFeatureStyler.classify(feature)
        XCTAssertEqual(styled, .tourismPoint)
    }
}
