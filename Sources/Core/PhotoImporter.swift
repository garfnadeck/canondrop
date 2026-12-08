import AVFoundation
import CoreLocation
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum MediaFormat: String, Codable {
    case jpeg = "JPG"
    case heif = "HEIF"
    case raw = "RAW"
    case video = "VIDEO"
    case other = "ARQ"

    static func detect(from filename: String) -> MediaFormat {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return .jpeg
        case "hif", "heif", "heic": return .heif
        case "cr3", "cr2", "crw", "dng", "raw": return .raw
        case "mp4", "mov", "m4v", "crm": return .video
        default: return .other
        }
    }

    var isVideo: Bool { self == .video }
    var isPhotoLibraryCompatible: Bool {
        self == .jpeg || self == .heif || self == .raw || self == .video
    }
}

struct TransferredMediaItem: Identifiable, Hashable {
    let id = UUID()
    let filename: String
    let format: MediaFormat
    let byteCount: UInt64
    let durationSeconds: Double
    let timestamp: Date
    let savedToPhotos: Bool
    let savedFileURL: URL?
    let savedDestinationLabel: String
    let queuedForGoogleDrive: Bool
    var uploadedToGoogleDrive: Bool
    let queuedForLightroom: Bool
    var uploadedToLightroom: Bool
    let thumbnailPath: String?
    let hadGeotag: Bool
    let errorMessage: String?

    var speedMBps: Double {
        guard durationSeconds > 0 else { return 0 }
        return (Double(byteCount) / 1_048_576.0) / durationSeconds
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}

final class PhotoImporter {
    private let thumbnailDirectory: URL
    private let documentsDirectory: URL

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.thumbnailDirectory = caches.appendingPathComponent("Thumbnails", isDirectory: true)
        self.documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true)
    }

    func requestPhotosPermission() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .authorized || current == .limited {
            return current
        }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func importFile(
        tempURL: URL,
        filename: String,
        byteCount: UInt64,
        durationSeconds: Double,
        destination: SaveDestination,
        rawDestination: RAWDestination,
        albumName: String,
        externalFolderBookmark: Data?,
        externalFolderName: String?,
        organizeByDate: Bool,
        syncAllToGoogleDrive: Bool,
        syncAllToLightroom: Bool,
        location: CLLocation?,
        enqueueToGoogleDrive: @MainActor (URL, String, UInt64) -> URL?,
        enqueueToLightroom: @MainActor (URL, String, UInt64, CLLocation?) -> URL?
    ) async -> TransferredMediaItem {
        let format = MediaFormat.detect(from: filename)
        let thumbPath = generateThumbnail(for: tempURL, format: format)

        // Losslessly embed EXIF GPS into JPEG/HEIF before saving or uploading to cloud
        var workingURL = tempURL
        var geotaggedCopyURL: URL?
        if let location, (format == .jpeg || format == .heif) {
            if let tagged = injectGPSMetadataLosslessly(into: tempURL, location: location) {
                workingURL = tagged
                geotaggedCopyURL = tagged
            }
        }
        defer {
            if let geotaggedCopyURL {
                try? FileManager.default.removeItem(at: geotaggedCopyURL)
            }
        }
        let effectiveByteCount: UInt64 = (try? FileManager.default.attributesOfItem(atPath: workingURL.path)[.size] as? UInt64) ?? byteCount

        var savedToPhotos = false
        var savedFileURL: URL?
        var queuedForDrive = false
        var queuedForLR = false
        var destinationLabels: [String] = []
        var importError: String?

        // Dedicated RAW routing when configured
        if format == .raw && rawDestination != .followGeneral {
            switch rawDestination {
            case .googleDrive:
                let queuedURL = await enqueueToGoogleDrive(workingURL, filename, effectiveByteCount)
                savedFileURL = queuedURL
                queuedForDrive = (queuedURL != nil)
                destinationLabels.append("Google Drive")
                if queuedURL == nil {
                    importError = "Falha ao salvar na fila do Google Drive."
                }

            case .adobeLightroom:
                let queuedURL = await enqueueToLightroom(workingURL, filename, effectiveByteCount, location)
                savedFileURL = queuedURL
                queuedForLR = (queuedURL != nil)
                destinationLabels.append("Adobe Lightroom")
                if queuedURL == nil {
                    importError = "Falha ao salvar na fila do Adobe Lightroom."
                }

            case .externalFolder:
                if let bookmark = externalFolderBookmark {
                    do {
                        savedFileURL = try copyToExternalFolder(
                            tempURL: tempURL,
                            filename: filename,
                            bookmarkData: bookmark,
                            organizeByDate: organizeByDate
                        )
                        destinationLabels.append(externalFolderName ?? "Pasta Externa")
                    } catch {
                        importError = "Pasta externa: \(error.localizedDescription)"
                        savedFileURL = try? copyToDocuments(tempURL: tempURL, filename: filename, subfolder: "CanonDrop RAW")
                        destinationLabels.append("Arquivos (Fallback)")
                    }
                } else {
                    importError = "Nenhuma pasta externa escolhida. Salvo em Arquivos."
                    savedFileURL = try? copyToDocuments(tempURL: tempURL, filename: filename, subfolder: "CanonDrop RAW")
                    destinationLabels.append("Arquivos")
                }

            case .localQueueOnly:
                do {
                    savedFileURL = try copyToDocuments(tempURL: tempURL, filename: filename, subfolder: "Lightroom Queue")
                    destinationLabels.append("Fila Lightroom")
                } catch {
                    importError = "Arquivos: \(error.localizedDescription)"
                }

            case .followGeneral:
                break
            }
        } else {
            // Standard destination flow (JPEG / HEIF / Video / RAW following general)
            let shouldSaveToFiles = (destination == .filesOnly || destination == .both || !format.isPhotoLibraryCompatible)
            if shouldSaveToFiles {
                do {
                    savedFileURL = try copyToDocuments(tempURL: tempURL, filename: filename, subfolder: "CanonDrop")
                    destinationLabels.append("Arquivos")
                } catch {
                    importError = "Arquivos: \(error.localizedDescription)"
                }
            }

            let shouldSaveToPhotos = (destination == .photosOnly || destination == .both) && format.isPhotoLibraryCompatible
            if shouldSaveToPhotos {
                do {
                    try await saveToPhotosLibrary(
                        fileURL: tempURL,
                        filename: filename,
                        format: format,
                        albumName: albumName,
                        location: location
                    )
                    savedToPhotos = true
                    destinationLabels.append("Fotos (\(albumName))")
                } catch {
                    importError = "Fotos: \(error.localizedDescription)"
                    if savedFileURL == nil {
                        savedFileURL = try? copyToDocuments(tempURL: tempURL, filename: filename, subfolder: "CanonDrop")
                        destinationLabels.append("Arquivos (Fallback)")
                    }
                }
            }

            if syncAllToGoogleDrive {
                let queuedURL = await enqueueToGoogleDrive(workingURL, filename, effectiveByteCount)
                if queuedURL != nil {
                    queuedForDrive = true
                    destinationLabels.append("Google Drive")
                }
            }

            if syncAllToLightroom {
                let queuedURL = await enqueueToLightroom(workingURL, filename, effectiveByteCount, location)
                if queuedURL != nil {
                    queuedForLR = true
                    destinationLabels.append("Adobe Lightroom")
                }
            }
        }

        // Clean up FTP staging file
        try? FileManager.default.removeItem(at: tempURL)

        return TransferredMediaItem(
            filename: filename,
            format: format,
            byteCount: byteCount,
            durationSeconds: durationSeconds,
            timestamp: Date(),
            savedToPhotos: savedToPhotos,
            savedFileURL: savedFileURL,
            savedDestinationLabel: destinationLabels.isEmpty ? "Arquivos" : destinationLabels.joined(separator: " + "),
            queuedForGoogleDrive: queuedForDrive,
            uploadedToGoogleDrive: false,
            queuedForLightroom: queuedForLR,
            uploadedToLightroom: false,
            thumbnailPath: thumbPath,
            hadGeotag: location != nil && savedToPhotos,
            errorMessage: importError
        )
    }

    // MARK: - Apple Photos

    private func saveToPhotosLibrary(
        fileURL: URL,
        filename: String,
        format: MediaFormat,
        albumName: String,
        location: CLLocation?
    ) async throws {
        let status = await requestPhotosPermission()
        guard status == .authorized || status == .limited else {
            throw NSError(
                domain: "CanonDrop.Photos",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Sem permissão de acesso à Fototeca."]
            )
        }

        let targetAlbum = try await fetchOrCreateAlbum(named: albumName)

        var importURL = fileURL
        var temporaryHEIFCopy: URL?
        if format == .heif && fileURL.pathExtension.lowercased() == "hif" {
            let renamedURL = fileURL.deletingPathExtension().appendingPathExtension("heif")
            try? FileManager.default.removeItem(at: renamedURL)
            try FileManager.default.copyItem(at: fileURL, to: renamedURL)
            importURL = renamedURL
            temporaryHEIFCopy = renamedURL
        }
        defer {
            if let temporaryHEIFCopy {
                try? FileManager.default.removeItem(at: temporaryHEIFCopy)
            }
        }

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            options.shouldMoveFile = false
            if format == .heif {
                options.uniformTypeIdentifier = UTType.heif.identifier
            }

            if format.isVideo {
                creationRequest.addResource(with: .video, fileURL: importURL, options: options)
            } else {
                creationRequest.addResource(with: .photo, fileURL: importURL, options: options)
            }

            if let location {
                creationRequest.location = location
            }

            if let placeholder = creationRequest.placeholderForCreatedAsset,
               let targetAlbum,
               let albumChangeRequest = PHAssetCollectionChangeRequest(for: targetAlbum) {
                albumChangeRequest.addAssets([placeholder] as NSFastEnumeration)
            }
        }
    }

    private func fetchOrCreateAlbum(named name: String) async throws -> PHAssetCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "title = %@", trimmed)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: fetchOptions)
        if let album = existing.firstObject {
            return album
        }

        var createdLocalID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: trimmed)
            createdLocalID = request.placeholderForCreatedAssetCollection.localIdentifier
        }

        guard let id = createdLocalID else { return nil }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    // MARK: - External Folder (Files / iCloud Drive / Google Drive File Provider)

    private func copyToExternalFolder(
        tempURL: URL,
        filename: String,
        bookmarkData: Data,
        organizeByDate: Bool
    ) throws -> URL {
        var isStale = false
        let baseURL = try URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )

        let accessed = baseURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                baseURL.stopAccessingSecurityScopedResource()
            }
        }

        var targetFolder = baseURL
        if organizeByDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            targetFolder = baseURL.appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
        }

        var coordinationError: NSError?
        var copyError: Error?
        var finalURL = targetFolder.appendingPathComponent(filename)

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: targetFolder, options: .forMerging, error: &coordinationError) { folderURL in
            do {
                try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
                var candidate = folderURL.appendingPathComponent(filename)
                var counter = 1
                let stem = (filename as NSString).deletingPathExtension
                let ext = (filename as NSString).pathExtension
                while FileManager.default.fileExists(atPath: candidate.path) {
                    let dedupName = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
                    candidate = folderURL.appendingPathComponent(dedupName)
                    counter += 1
                }
                try FileManager.default.copyItem(at: tempURL, to: candidate)
                finalURL = candidate
            } catch {
                copyError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return finalURL
    }

    // MARK: - Local Files App (Documents)

    private func copyToDocuments(tempURL: URL, filename: String, subfolder: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateFolder = formatter.string(from: Date())

        let folderURL = documentsDirectory
            .appendingPathComponent(subfolder, isDirectory: true)
            .appendingPathComponent(dateFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        var targetURL = folderURL.appendingPathComponent(filename)
        var counter = 1
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        while FileManager.default.fileExists(atPath: targetURL.path) {
            let dedupName = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
            targetURL = folderURL.appendingPathComponent(dedupName)
            counter += 1
        }

        try FileManager.default.copyItem(at: tempURL, to: targetURL)
        return targetURL
    }

    // MARK: - Lossless EXIF GPS Metadata Injection (JPEG / HEIF)

    private func injectGPSMetadataLosslessly(into sourceURL: URL, location: CLLocation) -> URL? {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let uti = CGImageSourceGetType(source) else { return nil }

        let dstURL = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("gps_\(UUID().uuidString).\(sourceURL.pathExtension)")

        guard let dest = CGImageDestinationCreateWithURL(dstURL as CFURL, uti, 1, nil) else {
            return nil
        }

        let coord = location.coordinate
        let utcDateFmt = DateFormatter()
        utcDateFmt.timeZone = TimeZone(secondsFromGMT: 0)
        utcDateFmt.locale = Locale(identifier: "en_US_POSIX")
        utcDateFmt.dateFormat = "yyyy:MM:dd"

        let utcTimeFmt = DateFormatter()
        utcTimeFmt.timeZone = TimeZone(secondsFromGMT: 0)
        utcTimeFmt.locale = Locale(identifier: "en_US_POSIX")
        utcTimeFmt.dateFormat = "HH:mm:ss.SS"

        var gpsDict: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(coord.latitude),
            kCGImagePropertyGPSLatitudeRef: coord.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude: abs(coord.longitude),
            kCGImagePropertyGPSLongitudeRef: coord.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSDateStamp: utcDateFmt.string(from: location.timestamp),
            kCGImagePropertyGPSTimeStamp: utcTimeFmt.string(from: location.timestamp)
        ]
        if location.verticalAccuracy >= 0 {
            gpsDict[kCGImagePropertyGPSAltitude] = abs(location.altitude)
            gpsDict[kCGImagePropertyGPSAltitudeRef] = location.altitude >= 0 ? 0 : 1
        }

        let options: [CFString: Any] = [
            kCGImageDestinationMergeMetadata: true,
            kCGImagePropertyGPSDictionary: gpsDict
        ]

        var copyErr: Unmanaged<CFError>?
        let ok = CGImageDestinationCopyImageSource(dest, source, options as CFDictionary, &copyErr)
        guard ok else {
            try? FileManager.default.removeItem(at: dstURL)
            return nil
        }
        return dstURL
    }

    // MARK: - Thumbnails

    private func generateThumbnail(for fileURL: URL, format: MediaFormat) -> String? {
        let thumbURL = thumbnailDirectory.appendingPathComponent("\(UUID().uuidString).jpg")

        if format.isVideo {
            let asset = AVURLAsset(url: fileURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
                let uiImage = UIImage(cgImage: cgImage)
                if let data = uiImage.jpegData(compressionQuality: 0.78) {
                    try? data.write(to: thumbURL)
                    return thumbURL.path
                }
            }
            return nil
        }

        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ]

        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let uiImage = UIImage(cgImage: cgThumb)
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.78) else { return nil }
        try? jpegData.write(to: thumbURL)
        return thumbURL.path
    }
}
