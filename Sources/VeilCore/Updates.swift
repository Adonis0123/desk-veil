import Foundation

/// Update channel resolved from the signed app bundle's Info.plist.
/// Previews, un-installed copies and local source builds never start a network updater.
public enum UpdateChannel: String, Equatable, Sendable {
    case local
    case release
    case invalid

    public static let releasesPage = "https://github.com/Adonis0123/desk-veil/releases"

    /// Resolves whether this bundle is authorized to check a signed Sparkle appcast feed.
    public static func resolve(
        publicKey: String?,
        feedURL: String?,
        requireSignedFeed: Bool,
        verifyBeforeExtraction: Bool,
        isPreview: Bool,
        needsInstallation: Bool
    ) -> UpdateChannel {
        guard !isPreview, !needsInstallation else { return .local }
        guard let encoded = publicKey, !encoded.isEmpty, !encoded.hasPrefix("__") else { return .local }
        guard let key = Data(base64Encoded: encoded), key.count == 32, key.contains(where: { $0 != 0 }),
              let feed = feedURL,
              Self.isValidGitHubFeedURL(feed),
              requireSignedFeed,
              verifyBeforeExtraction else {
            return .invalid
        }
        return .release
    }

    private static func isValidGitHubFeedURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              url.scheme == "https",
              url.host == "github.com",
              url.standardized.absoluteString == value else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 5,
              parts[2] == "releases",
              parts[3] == "latest",
              parts[4] == "download" || parts[4] == "appcast.xml" else {
            // Standard path: /<owner>/<repo>/releases/latest/download/appcast.xml (6 components)
            guard parts.count == 6,
                  parts[2] == "releases",
                  parts[3] == "latest",
                  parts[4] == "download",
                  parts[5] == "appcast.xml" else { return false }
            return isSafeSlug(parts[0]) && isSafeSlug(parts[1])
        }
        return false
    }

    private static func isSafeSlug(_ segment: String) -> Bool {
        guard !segment.isEmpty, let first = segment.first, first != ".", first != "-" else { return false }
        return segment.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "."
        }
    }
}

/// Keeps automatic update prompts and restarts from interrupting an active blackout session.
public enum UpdateDeferralRule {
    public static func shouldDeferUI(isVeiled: Bool) -> Bool {
        isVeiled
    }

    public static func canStartManualCheck(channel: UpdateChannel, isVeiled: Bool) -> Bool {
        channel == .release && !isVeiled
    }
}
