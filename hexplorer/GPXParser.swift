import Foundation

enum GPXImportError: LocalizedError {
    case notGPXFile
    case unreadableXML(String)
    case noTrackPoints
    case noTrackPointTimes

    var errorDescription: String? {
        switch self {
        case .notGPXFile:
            "The file is not a GPX file."
        case .unreadableXML(let parserMessage):
            "The GPX file has an error: \(parserMessage)"
        case .noTrackPoints:
            "The GPX file has no recorded track."
        case .noTrackPointTimes:
            "The track points in the GPX file have no time. A planned route cannot be imported as visits."
        }
    }
}

/// Reads the track points (`<trkpt>`) of a GPX 1.0 or 1.1 file.
///
/// Only track points are visits: route points (`<rtept>`) are a planned route, and waypoints (`<wpt>`)
/// are marked places. A track point without a `<time>` is not used, because a visit must have a time.
nonisolated enum GPXParser {
    /// Returns all track points with a time, oldest first.
    static func readLocations(from fileURL: URL) throws -> [LocationVisit] {
        let fileData = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let xmlParser = XMLParser(data: fileData)
        // Gives the element names without a namespace prefix, for example "trkpt" for "gpx:trkpt".
        xmlParser.shouldProcessNamespaces = true
        let trackPointCollector = GPXTrackPointCollector()
        xmlParser.delegate = trackPointCollector

        let parseSucceeded = xmlParser.parse()
        guard trackPointCollector.rootElementName == "gpx" else { throw GPXImportError.notGPXFile }
        guard parseSucceeded else {
            throw GPXImportError.unreadableXML(xmlParser.parserError?.localizedDescription ?? "unknown error")
        }
        guard trackPointCollector.trackPointCount > 0 else { throw GPXImportError.noTrackPoints }
        guard !trackPointCollector.locations.isEmpty else { throw GPXImportError.noTrackPointTimes }

        // In time order, so each visit after the first one can increment the visit count.
        return trackPointCollector.locations.sorted { $0.visitedAt < $1.visitedAt }
    }
}

/// The XML parser delegate that collects the track points with a time.
private nonisolated final class GPXTrackPointCollector: NSObject, XMLParserDelegate {
    private(set) var rootElementName: String?
    private(set) var locations: [LocationVisit] = []
    /// All track points, also the ones without a time or with a bad coordinate.
    private(set) var trackPointCount = 0

    private let timeParser = ISO8601TimeParser()
    /// The coordinate of the open `<trkpt>`, or nil when no track point is open.
    private var openTrackPointCoordinate: (latitude: Double, longitude: Double)?
    private var openTrackPointTime: Date?
    /// The text of the open `<time>` in a track point, or nil when no such element is open.
    private var openTimeText: String?
    /// The depth of the open `<trkpt>` in the elements, so the `<time>` of a track point extension is not used.
    private var openTrackPointDepth = 0
    private var elementDepth = 0

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeValues: [String: String] = [:]) {
        elementDepth += 1
        if rootElementName == nil {
            rootElementName = elementName
            // Stops at once for a file that is not GPX, for example another XML file.
            if elementName != "gpx" { parser.abortParsing() }
            return
        }
        switch elementName {
        case "trkpt":
            trackPointCount += 1
            openTrackPointDepth = elementDepth
            openTrackPointTime = nil
            if let latitudeText = attributeValues["lat"], let longitudeText = attributeValues["lon"],
               let latitude = Double(latitudeText.trimmingCharacters(in: .whitespaces)),
               let longitude = Double(longitudeText.trimmingCharacters(in: .whitespaces)),
               (-90...90).contains(latitude), (-180...180).contains(longitude) {
                openTrackPointCoordinate = (latitude, longitude)
            } else {
                openTrackPointCoordinate = nil
            }
        case "time" where openTrackPointCoordinate != nil && elementDepth == openTrackPointDepth + 1:
            openTimeText = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters characters: String) {
        openTimeText?.append(characters)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        defer { elementDepth -= 1 }
        switch elementName {
        case "time":
            if let openTimeText {
                openTrackPointTime = timeParser.date(from: openTimeText.trimmingCharacters(in: .whitespacesAndNewlines))
                self.openTimeText = nil
            }
        case "trkpt":
            if let openTrackPointCoordinate, let openTrackPointTime {
                locations.append(LocationVisit(latitude: openTrackPointCoordinate.latitude,
                                               longitude: openTrackPointCoordinate.longitude,
                                               visitedAt: openTrackPointTime))
            }
            openTrackPointCoordinate = nil
            openTrackPointTime = nil
        default:
            break
        }
    }
}
