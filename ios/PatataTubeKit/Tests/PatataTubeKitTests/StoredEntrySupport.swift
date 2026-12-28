import Foundation

/// Writes `.store/<key>/` exactly as PatataTube 2.9.9, the last release with
/// its own copy of the cache, left it on a phone: bytes 0-3 of 10 stored.
/// Never edit the JSON to make a test pass; the phones will not follow.
func writeStoredEntry(
    key: String, root: URL, paused: Bool? = nil,
    remote: String = "https://srv.test/videos/1/stream", extras: String = ""
) throws {
    let dir = root.appendingPathComponent(".store/\(key)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let pin = paused.map {
        #","pin":{"paused":\#($0),"job":{"remoteURL":"\#(remote)","streamCount":1\#(extras)}}"#
    } ?? ""
    let json = #"{"schemaVersion":1,"key":"\#(key)","lastAccess":788000000,"#
        + #""identity":{"etag":"\"test-video\"","totalByteCount":10},"#
        + #""committed":{"runs":[{"start":0,"end":3}]}\#(pin)}"#
    try Data(json.utf8).write(to: dir.appendingPathComponent("entry.json"))
    try Data("0123".utf8).write(to: dir.appendingPathComponent("data.bin"))
}

/// The keys with a store entry on disk.
func storedKeys(_ root: URL) -> Set<String> {
    let path = root.appendingPathComponent(".store").path
    return Set((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
}

func storedEntry(key: String, root: URL) throws -> [String: Any] {
    let url = root.appendingPathComponent(".store/\(key)/entry.json")
    return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
}

func temporaryVideosRoot(_ label: String = "store") -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
}
