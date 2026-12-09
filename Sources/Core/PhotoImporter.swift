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

enum CurationFlag: String, Codable, Hashable {
    case none
    case favorite
    case rejected
}

struct TransferredMediaItem: Identifiable, Hashable, Codable {
    var id: UUID = UUID()
    let filename: String
    let format: MediaFormat
    let byteCount: UInt64
    let durationSeconds: Double
    let timestamp: Date
    let savedToPhotos: Bool
    let savedFileURL: URL?
    var savedDestinationLabel: String
    var queuedForGoogleDrive: Bool
    var uploadedToGoogleDrive: Bool
    var queuedForLightroom: Bool
    var uploadedToLightroom: Bool
    let thumbnailPath: String?
    let hadGeotag: Bool
    var curationFlag: CurationFlag = .none
    var pendingApprovalForCloud: Bool = false
    let latitude: Double?
    let longitude: Double?
    let altitude: Double?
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
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.thumbnailDirectory = appSupport.appendingPathComponent("CanonDrop/Thumbnails", isDirectory: true)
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
        curationApprovalBeforeCloud: Bool = false,
        location: CLLocation?,
        enqueueToGoogleDrive: @MainActor (URL, String, UInt64) -> URL?,
        enqueueToLightroom: @MainActor (URL, String, UInt64, CLLocation?) -> URL?
    ) async -> TransferredMediaItem {
        let format = MediaFormat.detect(from: filename)
        let thumbPath = generateThumbnail(for: tempURL, format: format)

        // Losslessly embed GPS into JPEG/HEIF (EXIF) or Canon .CR3 (in-place ISOBMFF XMP UUID box) BEFORE saving or cloud upload
        var workingURL = tempURL
        var geotaggedCopyURL: URL?
        var embeddedGPS = false
        if let location {
            if format == .jpeg || format == .heif {
                if let tagged = injectGPSMetadataLosslessly(into: tempURL, location: location) {
                    workingURL = tagged
                    geotaggedCopyURL = tagged
                    embeddedGPS = true
                }
            } else if format == .raw && filename.lowercased().hasSuffix(".cr3") {
                embeddedGPS = injectCR3XmpGPS(into: tempURL, location: location)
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
        var pendingApproval = false
        var destinationLabels: [String] = []
        var importError: String?

        // Dedicated RAW routing when configured
        if format == .raw && rawDestination != .followGeneral {
            switch rawDestination {
            case .googleDrive:
                if curationApprovalBeforeCloud {
                    savedFileURL = try? copyToDocuments(tempURL: workingURL, filename: filename, subfolder: "PendingApproval")
                    pendingApproval = (savedFileURL != nil)
                    destinationLabels.append("Aguardando ★ (Drive)")
                } else {
                    let queuedURL = await enqueueToGoogleDrive(workingURL, filename, effectiveByteCount)
                    savedFileURL = queuedURL
                    queuedForDrive = (queuedURL != nil)
                    destinationLabels.append("Google Drive")
                    if queuedURL == nil {
                        importError = "Falha ao salvar na fila do Google Drive."
                    }
                }

            case .adobeLightroom:
                if curationApprovalBeforeCloud {
                    savedFileURL = try? copyToDocuments(tempURL: workingURL, filename: filename, subfolder: "PendingApproval")
                    pendingApproval = (savedFileURL != nil)
                    destinationLabels.append("Aguardando ★ (Lightroom)")
                } else {
                    let queuedURL = await enqueueToLightroom(workingURL, filename, effectiveByteCount, location)
                    savedFileURL = queuedURL
                    queuedForLR = (queuedURL != nil)
                    destinationLabels.append("Adobe Lightroom")
                    if queuedURL == nil {
                        importError = "Falha ao salvar na fila do Adobe Lightroom."
                    }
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
                if curationApprovalBeforeCloud {
                    if savedFileURL == nil {
                        savedFileURL = try? copyToDocuments(tempURL: workingURL, filename: filename, subfolder: "PendingApproval")
                    }
                    pendingApproval = true
                    destinationLabels.append("Aguardando ★ (Drive)")
                } else {
                    let queuedURL = await enqueueToGoogleDrive(workingURL, filename, effectiveByteCount)
                    if queuedURL != nil {
                        queuedForDrive = true
                        destinationLabels.append("Google Drive")
                    }
                }
            }

            if syncAllToLightroom {
                if curationApprovalBeforeCloud {
                    if savedFileURL == nil {
                        savedFileURL = try? copyToDocuments(tempURL: workingURL, filename: filename, subfolder: "PendingApproval")
                    }
                    pendingApproval = true
                    destinationLabels.append("Aguardando ★ (Lightroom)")
                } else {
                    let queuedURL = await enqueueToLightroom(workingURL, filename, effectiveByteCount, location)
                    if queuedURL != nil {
                        queuedForLR = true
                        destinationLabels.append("Adobe Lightroom")
                    }
                }
            }
        }

        // Clean up FTP staging file
        try? FileManager.default.removeItem(at: tempURL)

        return TransferredMediaItem(
            filename: filename,
            format: format,
            byteCount: effectiveByteCount,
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
            hadGeotag: location != nil && (embeddedGPS || savedToPhotos),
            curationFlag: .none,
            pendingApprovalForCloud: pendingApproval,
            latitude: location?.coordinate.latitude,
            longitude: location?.coordinate.longitude,
            altitude: (location != nil && location!.verticalAccuracy >= 0) ? location!.altitude : nil,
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

    // MARK: - In-Place Zero-Offset-Shift XMP GPS Injection for Canon .CR3 (ISOBMFF)

    private func injectCR3XmpGPS(into fileURL: URL, location: CLLocation) -> Bool {
        let xmpUUID = Data([
            0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8,
            0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC
        ])

        guard let fh = try? FileHandle(forUpdating: fileURL) else { return false }
        defer { try? fh.close() }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSizeNum = attrs[.size] as? NSNumber else { return false }
        let fileSize = fileSizeNum.uint64Value
        guard fileSize >= 32 else { return false }

        func readBytes(at pos: UInt64, count: Int) -> Data? {
            guard pos + UInt64(count) <= fileSize else { return nil }
            do {
                try fh.seek(toOffset: pos)
                let d = try fh.read(upToCount: count) ?? Data()
                return d.count == count ? d : nil
            } catch {
                return nil
            }
        }

        func uint32BE(_ data: Data, _ offset: Int) -> UInt32 {
            var v: UInt32 = 0
            for i in 0..<4 { v = (v << 8) | UInt32(data[data.startIndex + offset + i]) }
            return v
        }

        func uint64BE(_ data: Data, _ offset: Int) -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<8 { v = (v << 8) | UInt64(data[data.startIndex + offset + i]) }
            return v
        }

        guard let sig = readBytes(at: 0, count: 12),
              String(data: sig.subdata(in: 4..<8), encoding: .ascii) == "ftyp",
              let brand = String(data: sig.subdata(in: 8..<12), encoding: .ascii),
              brand.hasPrefix("crx") else {
            return false
        }

        var offset: UInt64 = 0
        let maxHeaderScan = min(fileSize, 16 * 1024 * 1024)
        var freeBoxOffset: UInt64?
        var freeBoxSize: UInt64 = 0

        while offset + 8 <= maxHeaderScan {
            guard let hdr = readBytes(at: offset, count: 8),
                  let type = String(data: hdr.subdata(in: 4..<8), encoding: .ascii) else { break }
            let size32 = UInt64(uint32BE(hdr, 0))
            let headerSize: UInt64
            let boxSize: UInt64
            if size32 == 0 {
                break
            } else if size32 == 1 {
                guard let ext = readBytes(at: offset + 8, count: 8) else { break }
                boxSize = uint64BE(ext, 0)
                headerSize = 16
            } else {
                boxSize = size32
                headerSize = 8
            }

            guard boxSize >= headerSize, offset + boxSize <= fileSize else { break }
            if type == "mdat" { break }

            if type == "uuid", boxSize >= headerSize + 16,
               let uuid = readBytes(at: offset + headerSize, count: 16),
               uuid == xmpUUID {
                let payloadOffset = offset + headerSize + 16
                let payloadLen = Int(boxSize - headerSize - 16)
                guard payloadLen >= 64 && payloadLen <= 2 * 1024 * 1024,
                      let existingData = readBytes(at: payloadOffset, count: payloadLen),
                      let patched = patchExistingCR3XmpPacket(existingData, location: location),
                      patched.count == payloadLen else {
                    return false
                }
                do {
                    try fh.seek(toOffset: payloadOffset)
                    try fh.write(contentsOf: patched)
                    return true
                } catch {
                    return false
                }
            } else if type == "free", freeBoxOffset == nil, boxSize >= 1024 {
                freeBoxOffset = offset
                freeBoxSize = boxSize
            }

            offset += boxSize
        }

        // Case 2: Carve XMP UUID box in-place from a top-level `free` box before `mdat` (zero shifted offsets)
        if let freeOff = freeBoxOffset, freeBoxSize <= UInt64(UInt32.max) {
            let xmpData = Data(buildStandaloneCR3XmpPacket(location: location).utf8)
            let xmpBoxSize = UInt64(24 + xmpData.count)
            if freeBoxSize == xmpBoxSize || freeBoxSize >= xmpBoxSize + 8 {
                var boxHeader = Data()
                var sz = UInt32(xmpBoxSize).bigEndian
                boxHeader.append(Data(bytes: &sz, count: 4))
                boxHeader.append(Data("uuid".utf8))
                boxHeader.append(xmpUUID)

                do {
                    try fh.seek(toOffset: freeOff)
                    try fh.write(contentsOf: boxHeader)
                    try fh.write(contentsOf: xmpData)

                    let remaining = freeBoxSize - xmpBoxSize
                    if remaining >= 8 {
                        var freeHdr = Data()
                        var remSz = UInt32(remaining).bigEndian
                        freeHdr.append(Data(bytes: &remSz, count: 4))
                        freeHdr.append(Data("free".utf8))
                        try fh.write(contentsOf: freeHdr)
                        var left = Int(remaining - 8)
                        let zeros = Data(count: min(4096, left))
                        while left > 0 {
                            let chunk = min(zeros.count, left)
                            try fh.write(contentsOf: chunk == zeros.count ? zeros : zeros.prefix(chunk))
                            left -= chunk
                        }
                    }
                    return true
                } catch {
                    return false
                }
            }
        }
        return false
    }

    private func formatXmpCoord(_ value: Double, pos: String, neg: String) -> String {
        let hemi = value >= 0 ? pos : neg
        let absVal = abs(value)
        let deg = Int(floor(absVal))
        let minVal = (absVal - Double(deg)) * 60.0
        return String(format: "%d,%.6f%@", locale: Locale(identifier: "en_US_POSIX"), deg, minVal, hemi)
    }

    private func buildCR3GpsElementsXml(location: CLLocation) -> String {
        let latStr = formatXmpCoord(location.coordinate.latitude, pos: "N", neg: "S")
        let lonStr = formatXmpCoord(location.coordinate.longitude, pos: "E", neg: "W")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let ts = iso.string(from: location.timestamp)

        var xml = "\n   <exif:GPSVersionID>2.3.0.0</exif:GPSVersionID>"
        xml += "\n   <exif:GPSLatitude>\(latStr)</exif:GPSLatitude>"
        xml += "\n   <exif:GPSLongitude>\(lonStr)</exif:GPSLongitude>"
        xml += "\n   <exif:GPSTimeStamp>\(ts)</exif:GPSTimeStamp>"
        if location.verticalAccuracy >= 0 && location.altitude.isFinite {
            let altRef = location.altitude >= 0 ? 0 : 1
            let altNum = Int64((abs(location.altitude) * 100.0).rounded())
            xml += "\n   <exif:GPSAltitudeRef>\(altRef)</exif:GPSAltitudeRef>"
            xml += "\n   <exif:GPSAltitude>\(altNum)/100</exif:GPSAltitude>"
        }
        return xml
    }

    private func buildStandaloneCR3XmpPacket(location: CLLocation) -> String {
        let gpsXml = buildCR3GpsElementsXml(location: location)
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:exif="http://ns.adobe.com/exif/1.0/">\(gpsXml)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    private func patchExistingCR3XmpPacket(_ existingData: Data, location: CLLocation) -> Data? {
        guard let raw = String(data: existingData, encoding: .utf8) else { return nil }
        if raw.range(of: "GPSLatitude", options: .caseInsensitive) != nil { return nil }

        guard let endPacketRange = raw.range(of: "<?xpacket end=", options: .backwards),
              let closeMetaRange = raw.range(of: "</x:xmpmeta>", options: .backwards),
              closeMetaRange.upperBound <= endPacketRange.lowerBound else {
            return nil
        }

        let trailer = String(raw[endPacketRange.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        var prefix = String(raw[..<closeMetaRange.upperBound])
        let gpsXml = buildCR3GpsElementsXml(location: location)

        if let closeDescRange = prefix.range(of: "</rdf:Description>", options: .backwards) {
            if !prefix.contains("xmlns:exif=") {
                guard let descRange = prefix.range(of: "<rdf:Description") else { return nil }
                prefix.insert(contentsOf: " xmlns:exif=\"http://ns.adobe.com/exif/1.0/\"", at: descRange.upperBound)
            }
            guard let updatedCloseRange = prefix.range(of: "</rdf:Description>", options: .backwards) else { return nil }
            prefix.insert(contentsOf: gpsXml + "\n  ", at: updatedCloseRange.lowerBound)
        } else {
            guard let descStart = prefix.range(of: "<rdf:Description"),
                  let selfClose = prefix.range(of: "/>", range: descStart.upperBound..<prefix.endIndex) else {
                return nil
            }
            let nsInsert = prefix.contains("xmlns:exif=") ? "" : " xmlns:exif=\"http://ns.adobe.com/exif/1.0/\""
            prefix.replaceSubrange(selfClose, with: "\(nsInsert)>\(gpsXml)\n  </rdf:Description>")
        }

        let headData = Data(prefix.utf8)
        let tailData = Data(("\n" + trailer).utf8)
        let padNeeded = existingData.count - headData.count - tailData.count
        guard padNeeded >= 0 else { return nil }

        var out = Data(capacity: existingData.count)
        out.append(headData)
        if padNeeded > 0 {
            out.append(Data(repeating: 0x20, count: padNeeded))
        }
        out.append(tailData)
        return out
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
