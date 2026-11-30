import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Exports and imports standalone `.omsstudio` project packages containing a Studio recording's source movie,
/// telemetry, project settings, and optional sidecar assets (camera, separate audio tracks, custom background image).
nonisolated public enum StudioPackage {
    public static let fileExtension = "omsstudio"
    public static var contentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .package) ?? .folder
    }
    public static let movieFileName = "movie.mp4"

    public enum PackageError: LocalizedError, Equatable, Sendable {
        case invalidPackage
        case missingMovie
        case missingTelemetry
        case invalidFileName

        public var errorDescription: String? {
            switch self {
            case .invalidPackage:
                String(localized: "This file isn’t a valid OhMyShot Studio project package.", bundle: .module)
            case .missingMovie:
                String(localized: "The project package is missing its recorded movie.", bundle: .module)
            case .missingTelemetry:
                String(localized: "The project package is missing its recording telemetry.", bundle: .module)
            case .invalidFileName:
                String(localized: "The project references an invalid asset filename.", bundle: .module)
            }
        }
    }

    private static let optionalSidecars: [String] = [
        StudioFiles.camera,
        StudioFiles.systemAudio,
        StudioFiles.microphone,
    ]

    /// Stages a self-contained `.omsstudio` package directory and replaces `destinationURL` atomically.
    public static func export(
        sourceMovie: URL, studioFolder: URL, project: StudioProject, to destinationURL: URL,
        stripKeystrokes: Bool = false, movieDuration: Double? = nil, progress: @Sendable (Double) -> Void = { _ in }
    ) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard isRegularFile(at: sourceMovie, fm: fm) else { throw PackageError.missingMovie }
        let telemetryURL = studioFolder.appending(path: StudioFiles.telemetry)
        guard isRegularFile(at: telemetryURL, fm: fm) else { throw PackageError.missingTelemetry }

        var backgroundAsset: String?
        if case .picture(let name) = project.background {
            guard StudioFiles.isValidAssetName(name) else { throw PackageError.invalidFileName }
            backgroundAsset = name
        }

        let parent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let replacement = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destinationURL, create: true)
        defer { try? fm.removeItem(at: replacement) }
        let staging = replacement.appending(path: destinationURL.lastPathComponent, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let duration = movieDuration ?? AVMutableMovie(url: sourceMovie, options: nil).duration.seconds
        var files = [(sourceMovie, movieFileName)]
        for name in optionalSidecars + [backgroundAsset].compactMap({ $0 }) {
            let url = studioFolder.appending(path: name)
            if isRegularFile(at: url, fm: fm) { files.append((url, name)) }
        }
        var project = normalized(project, duration: duration)
        if stripKeystrokes || duration.isFinite && duration > 0 {
            var telemetry = try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: telemetryURL))
            if duration.isFinite, duration > 0 { telemetry = telemetry.retimed(start: 0, pauses: [], movieDuration: duration) }
            if stripKeystrokes {
                telemetry.keys.removeAll()
                telemetry.keystrokeMode = nil
                project.showsKeys = false
            }
            try Task.checkCancellation()
            try JSONEncoder().encode(telemetry).write(to: staging.appending(path: StudioFiles.telemetry))
        } else {
            files.append((telemetryURL, StudioFiles.telemetry))
        }
        try JSONEncoder().encode(project).write(to: staging.appending(path: StudioFiles.project))

        let total = try files.reduce(0.0) { sum, file in sum + Double(try file.0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        var copied = 0.0, lastProgress = 0.0
        progress(0)
        for (source, name) in files {
            try Task.checkCancellation()
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let destination = staging.appending(path: name)
            try Data().write(to: destination)
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
                copied += Double(chunk.count)
                let fraction = min(0.99, copied / max(1, total))
                if fraction - lastProgress >= 0.005 {
                    progress(fraction)
                    lastProgress = fraction
                }
            }
            try output.close()
        }
        try Task.checkCancellation()

        if fm.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destinationURL)
        }
        progress(1)
    }

    /// Validates an `.omsstudio` package directory and copies its movie, telemetry, project, and optional assets
    /// into `movieURL` and `studioFolder`.
    public static func importPackage(
        at packageURL: URL, toMovieURL movieURL: URL, studioFolder: URL
    ) throws -> (telemetry: StudioTelemetry, project: StudioProject) {
        let fm = FileManager.default
        guard isRegularDirectory(at: packageURL) else {
            throw PackageError.invalidPackage
        }

        let packageMovie = packageURL.appending(path: movieFileName)
        guard isRegularFile(at: packageMovie, fm: fm) else { throw PackageError.missingMovie }

        let packageTelemetry = packageURL.appending(path: StudioFiles.telemetry)
        guard isRegularFile(at: packageTelemetry, fm: fm) else { throw PackageError.missingTelemetry }
        let duration = AVMutableMovie(url: packageMovie, options: nil).duration.seconds

        let telemetry: StudioTelemetry
        do {
            let data = try Data(contentsOf: packageTelemetry)
            let decoded = try JSONDecoder().decode(StudioTelemetry.self, from: data)
            telemetry = duration.isFinite && duration > 0 ? decoded.retimed(start: 0, pauses: [], movieDuration: duration) : decoded
        } catch {
            throw PackageError.invalidPackage
        }

        let project = try readProject(in: packageURL, duration: duration, fm: fm)

        var backgroundAsset: String?
        if case .picture(let name) = project.background {
            guard StudioFiles.isValidAssetName(name) else { throw PackageError.invalidFileName }
            backgroundAsset = name
        }

        try fm.createDirectory(at: movieURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: studioFolder, withIntermediateDirectories: true)

        try copyReplacing(from: packageMovie, to: movieURL, fm: fm)
        try JSONEncoder().encode(telemetry).write(to: studioFolder.appending(path: StudioFiles.telemetry), options: .atomic)

        let projectData = try JSONEncoder().encode(project)
        try projectData.write(to: studioFolder.appending(path: StudioFiles.project), options: .atomic)

        for name in optionalSidecars {
            let source = packageURL.appending(path: name)
            if isRegularFile(at: source, fm: fm) {
                try copyReplacing(from: source, to: studioFolder.appending(path: name), fm: fm)
            }
        }

        if let backgroundAsset {
            let source = packageURL.appending(path: backgroundAsset)
            if isRegularFile(at: source, fm: fm) {
                try copyReplacing(from: source, to: studioFolder.appending(path: backgroundAsset), fm: fm)
            }
        }

        return (telemetry, project)
    }

    private static func readProject(in packageURL: URL, duration: Double, fm: FileManager) throws -> StudioProject {
        let file = packageURL.appending(path: StudioFiles.project)
        guard fm.fileExists(atPath: file.path(percentEncoded: false)) else { return StudioProject() }
        guard isRegularFile(at: file, fm: fm) else { throw PackageError.invalidPackage }
        do {
            let data = try Data(contentsOf: file)
            return normalized(try JSONDecoder().decode(StudioProject.self, from: data), duration: duration)
        } catch {
            throw PackageError.invalidPackage
        }
    }

    private static func normalized(_ input: StudioProject, duration: Double) -> StudioProject {
        guard !input.cuts.isEmpty || !input.redactions.isEmpty else { return input }
        guard duration.isFinite, duration > 0 else { return input }
        var project = input
        project.cuts = StudioProject.normalizedCuts(project.cuts, duration: duration)
        project.redactions = project.redactions.compactMap { $0.normalized(duration: duration) }
        return project
    }

    private static func isRegularDirectory(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return false }
        return values.isSymbolicLink == false && values.isDirectory == true
    }

    private static func isRegularFile(at url: URL, fm: FileManager) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]) else { return false }
        return values.isSymbolicLink == false && values.isRegularFile == true
    }

    private static func copyReplacing(from source: URL, to destination: URL, fm: FileManager) throws {
        if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }
}
