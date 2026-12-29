import Foundation

/// Photos added to a job on the web (`GET /v1/jobs/:id/photos`). The job's media list does not
/// carry them, so the phone reads both and shows each picture once.
enum JobWebPhotos {
    /// Newest first: `photos` less the ones the media list already shows as a picture and less the
    /// ones that were archived there.
    static func only(_ photos: [JobPhotoRecord], media: [MediaAssetRecord], organizationID: String, jobID: String) -> [JobPhotoRecord] {
        let merged = JobPhotoMerge.combine(modern: media, legacy: photos, organizationID: organizationID, jobID: jobID)
        let left = merged.compactMap { source -> JobPhotoRecord? in
            switch source {
            case .legacy(let photo): return photo
            case .modern(let asset, let fallback): return isCopy(asset) ? fallback : nil
            }
        }
        return left.sorted { $0.createdAt > $1.createdAt }
    }

    /// A media record the server made from a web photo. Its file name has no picture ending, so
    /// its own tile can't be drawn; the web photo is shown in its place.
    static func isCopy(_ asset: MediaAssetRecord) -> Bool {
        asset.originalFilename.lowercased().hasSuffix(".bin")
    }

    /// The media list without the records `web` already shows.
    static func withoutCopies(_ media: [MediaAssetRecord], web: [JobPhotoRecord]) -> [MediaAssetRecord] {
        guard !web.isEmpty else { return media }
        let shown = Set(web.map(\.storageKey))
        return media.filter { !(isCopy($0) && shown.contains($0.storageKey)) }
    }

    /// Reads the media list, archived files included, only when there is a web photo to place.
    @MainActor static func load(_ jobID: String, organizationID: String, api: APIClient) async throws -> [JobPhotoRecord] {
        let photos = try await api.fieldPhotos(jobID)
        guard !photos.isEmpty else { return [] }
        let media = try await api.fieldMedia(jobID, includeArchived: true)
        return only(photos, media: media, organizationID: organizationID, jobID: jobID)
    }

    /// Nothing to say about: no signal (the saved copies stand), or a server or role without web photos.
    static func isQuiet(_ error: Error) -> Bool {
        error.isConnectivityFailure || [403, 404].contains((error as? Problem)?.status ?? 0)
    }
}
