import Foundation

public enum FileTreeCopyPathStyle: Sendable, Equatable {
    case absolutePath
    case relativePath
    case fileName
}

public enum FileTreeOperations {
    public static func uniqueDestinationURL(
        for sourceURL: URL,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let initial = directory.appendingPathComponent(sourceURL.lastPathComponent).standardizedFileURL
        if !fileManager.fileExists(atPath: initial.path) {
            return initial
        }

        var isDirObjC: ObjCBool = false
        let sourceExists = fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirObjC)
        let isDirectory = sourceExists
            ? isDirObjC.boolValue
            : ((try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? sourceURL.hasDirectoryPath)

        let baseName: String
        let ext: String
        if isDirectory {
            baseName = sourceURL.lastPathComponent
            ext = ""
        } else {
            baseName = sourceURL.deletingPathExtension().lastPathComponent
            ext = sourceURL.pathExtension
        }

        var index = 1
        while true {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            let candidateName = ext.isEmpty ? "\(baseName)\(suffix)" : "\(baseName)\(suffix).\(ext)"
            let candidateURL = directory.appendingPathComponent(candidateName).standardizedFileURL
            if !fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            index += 1
        }
    }

    public static func formatCopyPath(
        _ url: URL,
        style: FileTreeCopyPathStyle,
        rootURL: URL?
    ) -> String {
        let standardized = url.standardizedFileURL
        switch style {
        case .absolutePath:
            return standardized.path
        case .fileName:
            return standardized.lastPathComponent
        case .relativePath:
            guard let rootURL else { return standardized.path }
            let rootPath = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
            let itemPath = standardized.resolvingSymlinksInPath().path
            if itemPath == rootPath {
                return "."
            }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            guard itemPath.hasPrefix(prefix) else { return standardized.path }
            return String(itemPath.dropFirst(prefix.count))
        }
    }

    public static func resolvedPathForContainment(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> String {
        let standardized = url.standardizedFileURL
        var existing = standardized
        var trailing: [String] = []
        while !fileManager.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent().standardizedFileURL
            if parent == existing { break }
            trailing.append(existing.lastPathComponent)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    public static func isContained(
        _ url: URL,
        in rootURL: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let resolvedRoot = resolvedPathForContainment(rootURL, fileManager: fileManager)
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        let resolvedTarget = resolvedPathForContainment(url, fileManager: fileManager)
        return resolvedTarget.hasPrefix(rootPrefix)
    }
}
