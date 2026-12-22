import Foundation

/// The image and Template lists shipped with this build, byte for byte the ones in `repos/`.
/// They fill an empty catalog when the published lists cannot be fetched, so a first
/// setup without a working route to GitHub still offers something to create.
public enum BundledHomeCatalog {
    static func fileURL(repoType: String) -> URL? {
        guard repoType == "images" || repoType == "templates" else { return nil }
        let name = "\(repoType).json"
        var candidates: [URL] = []
        if let resources = ModuleResources.resolved?.resourceURL {
            candidates.append(resources.appendingPathComponent("home-catalog/\(name)"))
            candidates.append(resources.appendingPathComponent("Resources/home-catalog/\(name)"))
        }
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/home-catalog/\(name)"),
        )
        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    public static func data(repoType: String) -> Data? {
        guard let url = fileURL(repoType: repoType) else { return nil }
        return try? Data(contentsOf: url)
    }
}
