import Foundation
import MapKit
import UIKit
import os

private let log = Logger(subsystem: "AccessAble", category: "PlacePhotos")

/// A picture of a place and where it came from, for the credit line under it.
struct PlacePhoto: @unchecked Sendable {
    let image: UIImage
    /// "Wikimedia Commons", "Wikipedia" or "Apple Look Around".
    let credit: String
}

/// Owner: Maps. Finds a photo of a place, as a maps app shows one, from free sources that need no key:
///
/// 1. OpenStreetMap: campus places tagged with a photo (`image`, `wikimedia_commons` or `wikidata`), exported
///    ahead of time to `campus-photos.json` by Scripts/CampusPhotos, since the public Overpass server asks
///    apps not to query it. The photos themselves are on Wikimedia Commons.
/// 2. Wikipedia: an article near the place with the same name, and its lead image.
/// 3. Apple Look Around: the street-level view at the place.
///
/// Results, misses included, are kept for the session, and only a couple of lookups run at once so a list of
/// search results doesn't flood the free servers.
actor PlacePhotoService {
    static let shared = PlacePhotoService()

    private let session: URLSession
    private var cache: [String: PlacePhoto?] = [:]
    private var inFlight: [String: Task<PlacePhoto?, Never>] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private static let maxConcurrent = 2
    private static let thumbnailWidth = 640
    /// Wikimedia asks automated clients to name themselves.
    private static let userAgent = "AccessAble-iOS/1.0 (campus accessibility app)"

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.urlCache = URLCache(memoryCapacity: 20 << 20, diskCapacity: 100 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    func photo(name: String, coordinate: GeoCoordinate) async -> PlacePhoto? {
        let key = "\(name.lowercased())|\(String(format: "%.4f,%.4f", coordinate.latitude, coordinate.longitude))"
        if let cached = cache[key] { return cached }
        if let task = inFlight[key] { return await task.value }
        let task = Task { await self.lookUp(name: name, coordinate: coordinate) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        cache[key] = result
        return result
    }

    // MARK: - Lookup

    private func lookUp(name: String, coordinate: GeoCoordinate) async -> PlacePhoto? {
        await acquire()
        defer { release() }
        if let url = Self.campusPhotoURL(name: name, coordinate: coordinate), let image = await download(url) {
            return PlacePhoto(image: image, credit: "Wikimedia Commons, via OpenStreetMap")
        }
        if let url = await wikipediaImageURL(name: name, coordinate: coordinate), let image = await download(url) {
            return PlacePhoto(image: image, credit: "Wikipedia")
        }
        if let image = await lookAroundSnapshot(at: coordinate) {
            return PlacePhoto(image: image, credit: "Apple Look Around")
        }
        return nil
    }

    private func acquire() async {
        if running < Self.maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    // MARK: OpenStreetMap (bundled)

    private struct CampusPhotos: Decodable {
        struct Entry: Decodable {
            let name: String
            let lat: Double
            let lon: Double
            let commonsFile: String?
            let url: String?
        }
        let photos: [Entry]
    }

    private static let campusPhotos: [CampusPhotos.Entry] = {
        guard let url = Bundle.main.url(forResource: "campus-photos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CampusPhotos.self, from: data)
        else {
            log.error("campus-photos.json is missing or unreadable")
            return []
        }
        return file.photos
    }()

    /// How far a tagged place's centre may be from the place asked about.
    private static let campusMatchRadius: Double = 200

    static func campusPhotoURL(name: String, coordinate: GeoCoordinate) -> URL? {
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let entry = campusPhotos
            .filter { PlaceNameMatch.matches($0.name, name) }
            .map { ($0, here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon))) }
            .filter { $0.1 <= campusMatchRadius }
            .min { $0.1 < $1.1 }?.0
        guard let entry else { return nil }
        if let file = entry.commonsFile { return commonsFileURL("File:\(file)") }
        return entry.url.flatMap(URL.init(string:))
    }

    /// "File:Tech Tower.jpg" → a resized copy from Commons.
    static func commonsFileURL(_ value: String) -> URL? {
        guard value.hasPrefix("File:") else { return nil }
        let file = String(value.dropFirst("File:".count)).replacingOccurrences(of: " ", with: "_")
        guard !file.isEmpty,
              let encoded = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"]))
        else { return nil }
        return URL(string: "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=\(thumbnailWidth)")
    }

    // MARK: Wikipedia

    private struct GeoSearchResponse: Decodable {
        struct Query: Decodable { let pages: [String: Page]? }
        struct Page: Decodable {
            struct Thumbnail: Decodable { let source: String }
            let title: String
            let thumbnail: Thumbnail?
        }
        let query: Query?
    }

    private func wikipediaImageURL(name: String, coordinate: GeoCoordinate) async -> URL? {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "format", value: "json"),
            .init(name: "generator", value: "geosearch"),
            .init(name: "ggscoord", value: "\(coordinate.latitude)|\(coordinate.longitude)"),
            .init(name: "ggsradius", value: "300"),
            .init(name: "ggslimit", value: "20"),
            .init(name: "prop", value: "pageimages"),
            .init(name: "piprop", value: "thumbnail"),
            .init(name: "pithumbsize", value: "\(Self.thumbnailWidth)"),
        ]
        guard let url = components.url,
              let response: GeoSearchResponse = await fetchJSON(URLRequest(url: url)),
              let pages = response.query?.pages?.values
        else { return nil }
        return pages
            .first { $0.thumbnail != nil && PlaceNameMatch.matches($0.title, name) }
            .flatMap { URL(string: $0.thumbnail!.source) }
    }

    // MARK: Look Around

    private func lookAroundSnapshot(at coordinate: GeoCoordinate) async -> UIImage? {
        do {
            let request = MKLookAroundSceneRequest(coordinate: coordinate.clCoordinate)
            guard let scene = try await request.scene else { return nil }
            let options = MKLookAroundSnapshotter.Options()
            options.size = CGSize(width: 640, height: 400)
            return try await MKLookAroundSnapshotter(scene: scene, options: options).snapshot.image
        } catch {
            return nil
        }
    }

    // MARK: Network

    private func fetchJSON<T: Decodable>(_ request: URLRequest) async -> T? {
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            log.debug("Photo lookup failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func download(_ url: URL) async -> UIImage? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return UIImage(data: data)
    }
}

/// Whether two place names mean the same place: "Clough Undergraduate Learning Commons" and
/// "Clough Commons" do; "Tech Tower" and "Tech Green" don't.
enum PlaceNameMatch {
    private static let ignored: Set<String> = ["the", "of", "and", "at", "a", "building", "hall", "center", "centre"]

    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalized(lhs), b = normalized(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let joinedA = a.joined(separator: " "), joinedB = b.joined(separator: " ")
        if min(joinedA.count, joinedB.count) >= 5, joinedA.contains(joinedB) || joinedB.contains(joinedA) { return true }
        let setA = Set(a), setB = Set(b)
        let shared = setA.intersection(setB).count
        return shared >= 2 && Double(shared) / Double(min(setA.count, setB.count)) >= 0.75
    }

    private static func normalized(_ name: String) -> [String] {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !ignored.contains($0) }
    }
}
