// Exports a photo for each named campus place in OpenStreetMap that links to one (an `image`,
// `wikimedia_commons` or `wikidata` tag), so the app shows place photos without asking Overpass
// at run time; the public Overpass server asks apps not to.
//
// Run from the repository root:  swift Scripts/CampusPhotos/ExportCampusPhotos.swift
import Foundation

// Same box as Scripts/CampusLandmarks, in Overpass order: south, west, north, east
let box = "33.7700,-84.4080,33.7820,-84.3880"
let overpassURL = URL(string: "https://overpass-api.de/api/interpreter")!
let outputPath = "AccessAble/AccessAble/Resources/Maps/campus-photos.json"
let userAgent = "AccessAble-iOS/1.0 (campus accessibility app; export script)"

let query = """
[out:json][timeout:60];
nwr(\(box))[name][~"^(image|wikimedia_commons|wikidata)$"~"."];
out tags center;
"""

struct OverpassResponse: Decodable {
    struct Element: Decodable {
        struct Center: Decodable { let lat: Double; let lon: Double }
        let lat: Double?
        let lon: Double?
        let center: Center?
        let tags: [String: String]?
    }
    let elements: [Element]
}

struct WikidataResponse: Decodable {
    /// Only the image claim (P18); other claims hold values that aren't strings.
    struct Entity: Decodable {
        struct Claims: Decodable { let P18: [Claim]? }
        let claims: Claims?
    }
    struct Claim: Decodable {
        struct Snak: Decodable {
            struct Value: Decodable { let value: String? }
            let datavalue: Value?
        }
        let mainsnak: Snak
    }
    let entities: [String: Entity]
}

struct Photo: Codable {
    let name: String
    let lat: Double
    let lon: Double
    /// A Wikimedia Commons file name, without "File:".
    var commonsFile: String?
    /// A direct HTTPS image link, when the tag isn't a Commons file.
    var url: String?
}

struct Export: Encodable {
    let source = "OpenStreetMap contributors (ODbL), through the Overpass API; images from Wikimedia Commons"
    let photos: [Photo]
}

func fetch(_ request: URLRequest) async throws -> Data {
    var request = request
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    var wait: UInt64 = 5
    for _ in 0 ..< 6 {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { return data }
        print("Server answered \(status); retrying in \(wait) s")
        try await Task.sleep(nanoseconds: wait * 1_000_000_000)
        wait *= 2
    }
    throw URLError(.badServerResponse)
}

func commonsFile(fromTag value: String) -> String? {
    let value = value.trimmingCharacters(in: .whitespaces)
    if let range = value.range(of: "File:") {
        let file = String(value[range.upperBound...]).removingPercentEncoding ?? String(value[range.upperBound...])
        return file.replacingOccurrences(of: "_", with: " ")
    }
    return nil
}

print("Querying Overpass for named places with photos in \(box)…")
var request = URLRequest(url: overpassURL)
request.httpMethod = "POST"
request.httpBody = "data=\(query.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)".data(using: .utf8)
let elements = try JSONDecoder().decode(OverpassResponse.self, from: try await fetch(request)).elements

var photos: [Photo] = []
var wikidataFor: [String: [Int]] = [:]
for element in elements {
    guard let tags = element.tags, let name = tags["name"],
          let lat = element.lat ?? element.center?.lat, let lon = element.lon ?? element.center?.lon
    else { continue }
    // The whole campus ("Georgia Tech") would match every building's name.
    if tags["amenity"] == "university" || tags["boundary"] != nil { continue }
    var photo = Photo(name: name, lat: lat, lon: lon)
    if let image = tags["image"] {
        if let file = commonsFile(fromTag: image) {
            photo.commonsFile = file
        } else if image.hasPrefix("http"), ["jpg", "jpeg", "png", "webp"].contains(URL(string: image)?.pathExtension.lowercased() ?? "") {
            photo.url = image.replacingOccurrences(of: "http://", with: "https://")
        }
    }
    if photo.commonsFile == nil, photo.url == nil, let commons = tags["wikimedia_commons"] {
        photo.commonsFile = commonsFile(fromTag: commons)
    }
    photos.append(photo)
    if photo.commonsFile == nil, photo.url == nil, let item = tags["wikidata"],
       item.range(of: #"^Q\d+$"#, options: .regularExpression) != nil {
        wikidataFor[item, default: []].append(photos.count - 1)
    }
}

// Wikidata's image (P18) for places tagged only with an item, 50 at a time.
let items = Array(wikidataFor.keys)
for start in stride(from: 0, to: items.count, by: 50) {
    let batch = items[start ..< min(start + 50, items.count)]
    var components = URLComponents(string: "https://www.wikidata.org/w/api.php")!
    components.queryItems = [
        .init(name: "action", value: "wbgetentities"), .init(name: "format", value: "json"),
        .init(name: "props", value: "claims"), .init(name: "ids", value: batch.joined(separator: "|")),
    ]
    let response = try JSONDecoder().decode(WikidataResponse.self, from: try await fetch(URLRequest(url: components.url!)))
    for (item, entity) in response.entities {
        guard let file = entity.claims?.P18?.first?.mainsnak.datavalue?.value else { continue }
        for index in wikidataFor[item] ?? [] { photos[index].commonsFile = file }
    }
}

let kept = photos.filter { $0.commonsFile != nil || $0.url != nil }.sorted { $0.name < $1.name }
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try encoder.encode(Export(photos: kept)).write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(kept.count) place photos (of \(elements.count) tagged places) to \(outputPath)")
