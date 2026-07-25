import Foundation
import CoreFoundation
import Testing

@Suite("PrivacyManifestTests")
struct PrivacyManifestTests {
    @Test
    func manifestSchemaIsExactForTheBaseApp() throws {
        let manifest = try plist("AggieParkPlace/PrivacyInfo.xcprivacy")

        #expect(
            Set(manifest.keys) == Set([
                "NSPrivacyTracking",
                "NSPrivacyTrackingDomains",
                "NSPrivacyCollectedDataTypes",
                "NSPrivacyAccessedAPITypes"
            ])
        )
        let tracking = try #require(manifest["NSPrivacyTracking"] as? NSNumber)
        #expect(CFGetTypeID(tracking) == CFBooleanGetTypeID())
        #expect(tracking.boolValue == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [String]) == [])
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])?.isEmpty == true)

        let accessedTypes = try #require(
            manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]]
        )
        #expect(accessedTypes.count == 2)
        #expect(accessedTypes.allSatisfy {
            Set($0.keys)
                == Set(["NSPrivacyAccessedAPIType", "NSPrivacyAccessedAPITypeReasons"])
        })
        let byCategory = Dictionary(
            uniqueKeysWithValues: accessedTypes.compactMap { entry in
                (entry["NSPrivacyAccessedAPIType"] as? String).map { ($0, entry) }
            }
        )
        let defaults = try #require(
            byCategory["NSPrivacyAccessedAPICategoryUserDefaults"]
        )
        #expect(
            defaults["NSPrivacyAccessedAPIType"] as? String
                == "NSPrivacyAccessedAPICategoryUserDefaults"
        )
        #expect(defaults["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["CA92.1"])
        let bootTime = try #require(
            byCategory["NSPrivacyAccessedAPICategorySystemBootTime"]
        )
        #expect(
            bootTime["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["35F9.1"]
        )
    }

    @Test
    func manifestIsCopiedExactlyOnceOnlyByTheAppResourcesPhase() throws {
        let graph = try ProjectGraph(root: repositoryRoot)
        let references = graph.fileReferences(path: "AggieParkPlace/PrivacyInfo.xcprivacy")
        #expect(references.count == 1)
        let reference = try #require(references.first)
        #expect(reference.object["lastKnownFileType"] as? String == "text.xml")
        #expect(reference.object["sourceTree"] as? String == "SOURCE_ROOT")
        #expect(graph.groupChildOccurrences(of: reference.id) == 1)
        #expect(graph.buildFileOccurrences(fileReferenceID: reference.id) == 1)

        let buildFileIDs = graph.objects.compactMap { id, object -> String? in
            guard object["isa"] as? String == "PBXBuildFile",
                  object["fileRef"] as? String == reference.id else { return nil }
            return id
        }
        let buildFileID = try #require(buildFileIDs.first)
        let phaseOccurrences = graph.objects.compactMap { id, object -> (String, Int)? in
            guard (object["isa"] as? String)?.hasSuffix("BuildPhase") == true else {
                return nil
            }
            let count = (object["files"] as? [String] ?? []).filter { $0 == buildFileID }.count
            return count > 0 ? (id, count) : nil
        }
        #expect(phaseOccurrences.reduce(0) { $0 + $1.1 } == 1)

        let app = try graph.target(named: "AggieParkPlace")
        let tests = try graph.target(named: "AggieParkPlaceTests")
        let appPhaseIDs = app.object["buildPhases"] as? [String] ?? []
        let testPhaseIDs = tests.object["buildPhases"] as? [String] ?? []
        let phaseID = try #require(phaseOccurrences.first?.0)
        #expect(phaseID == "1F4C5B722C4A001100A00001")
        #expect(appPhaseIDs.contains(phaseID))
        #expect(!testPhaseIDs.contains(phaseID))
        #expect(try graph.object(id: phaseID)["isa"] as? String == "PBXResourcesBuildPhase")

        let package = try source("Package.swift")
        #expect(!package.contains("PrivacyInfo.xcprivacy"))
    }

    @Test
    func emptyCollectedDataDeclarationIsLimitedToTheNoFirebaseBaseTarget() throws {
        let graph = try ProjectGraph(root: repositoryRoot)
        let manifest = try plist("AggieParkPlace/PrivacyInfo.xcprivacy")
        let collectedData = try #require(
            manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]]
        )

        let firebaseObjectIDs = Set(graph.objects.compactMap { id, object -> String? in
            let isa = object["isa"] as? String ?? ""
            let productName = object["productName"] as? String ?? ""
            let repositoryURL = object["repositoryURL"] as? String ?? ""
            let referenceName = object["name"] as? String ?? ""
            let referencePath = object["path"] as? String ?? ""
            let isFirebase = (isa == "XCSwiftPackageProductDependency"
                    && productName.localizedCaseInsensitiveContains("Firebase"))
                || (isa == "XCRemoteSwiftPackageReference"
                    && repositoryURL.localizedCaseInsensitiveContains("firebase"))
                || (isa == "PBXFileReference"
                    && (referenceName.localizedCaseInsensitiveContains("Firebase")
                        || referencePath.localizedCaseInsensitiveContains("Firebase")))
            return isFirebase ? id : nil
        })
        let googleServiceReferences = graph.objects.values.filter { object in
            guard object["isa"] as? String == "PBXFileReference",
                  let path = object["path"] as? String else { return false }
            return URL(fileURLWithPath: path).lastPathComponent == "GoogleService-Info.plist"
        }
        let firebaseTargetDependencies = graph.objects.values.flatMap { object -> [String] in
            guard object["isa"] as? String == "PBXNativeTarget" else { return [] }
            return object["packageProductDependencies"] as? [String] ?? []
        }.filter(firebaseObjectIDs.contains)
        let firebaseFrameworkMembers = try graph.objects.values
            .filter { $0["isa"] as? String == "PBXFrameworksBuildPhase" }
            .flatMap { $0["files"] as? [String] ?? [] }
            .filter { buildFileID in
                let buildFile = try graph.object(id: buildFileID)
                let referencedID = buildFile["productRef"] as? String
                    ?? buildFile["fileRef"] as? String
                return referencedID.map(firebaseObjectIDs.contains) ?? false
            }
        let projectMentionsFirebase = projectStrings(in: graph.root).contains {
            $0.localizedCaseInsensitiveContains("firebase")
                || $0.localizedCaseInsensitiveContains("GoogleService-Info.plist")
        }
        let firebaseArtifacts = try firebaseConfigurationArtifacts()
        let firebaseDistributionIsWired = !firebaseObjectIDs.isEmpty
            || !firebaseTargetDependencies.isEmpty
            || !firebaseFrameworkMembers.isEmpty
            || !googleServiceReferences.isEmpty
            || projectMentionsFirebase
            || !firebaseArtifacts.isEmpty
        let package = try source("Package.swift")

        #expect(!firebaseDistributionIsWired)
        #expect(!package.localizedCaseInsensitiveContains("Firebase"))
        if firebaseDistributionIsWired {
            #expect(!collectedData.isEmpty, "Firebase distributions must declare report data")
        } else {
            #expect(collectedData.isEmpty)
        }

        let app = try graph.target(named: "AggieParkPlace")
        let capabilities = try graph.systemCapabilities(targetID: app.id)
        #expect(capabilities["com.apple.Push"] == nil)

        let entitlement = try plist("AggieParkPlace/AggieParkPlace.entitlements")
        #expect(entitlement["aps-environment"] == nil)
        #expect(entitlement["com.apple.security.application-groups"] == nil)

        let info = try plist("AggieParkPlace/Info.plist")
        let backgroundModes = info["UIBackgroundModes"] as? [String] ?? []
        #expect(backgroundModes == ["location"])
        #expect(!backgroundModes.contains("remote-notification"))
    }

    @Test
    func productionRequiredReasonAPIsStayWithinTheManifestDeclaration() throws {
        let production = try productionSource()
        let compactProduction = production.filter { !$0.isWhitespace }
        #expect(production.contains("UserDefaults"))
        #expect(production.contains("ProcessInfo.processInfo.systemUptime"))

        for forbidden in [
            "UserDefaults(suiteName:",
            "suiteName:",
            "persistentDomain(",
            "setPersistentDomain(",
            "removePersistentDomain(",
            "addSuite(named:",
            "removeSuite(named:",
            "volatileDomain(forName:",
            "setVolatileDomain(",
            "removeVolatileDomain(forName:",
            "NSGlobalDomain",
            "globalDomain",
            "argumentDomain",
            "CFPreferences"
        ] {
            #expect(!compactProduction.contains(forbidden), "Forbidden defaults scope: \(forbidden)")
        }

        let otherRequiredReasonPatterns = [
            "FileManager.default.attributesOfItem",
            "attributesOfItem(atPath:",
            "attributesOfFileSystem",
            "NSFileCreationDate",
            "NSFileModificationDate",
            "NSURLCreationDateKey",
            "NSURLContentModificationDateKey",
            "creationDate",
            "modificationDate",
            "fileModificationDate",
            "contentModificationDateKey",
            "creationDateKey",
            "fileSizeKey",
            "NSFileSystemFreeSize",
            "NSFileSystemSize",
            "systemFreeSize",
            "systemSize",
            "NSURLVolumeAvailableCapacityKey",
            "NSURLVolumeTotalCapacityKey",
            "volumeAvailableCapacityKey",
            "volumeAvailableCapacityForImportantUsageKey",
            "volumeAvailableCapacityForOpportunisticUsageKey",
            "volumeTotalCapacityKey",
            "mach_absolute_time",
            "mach_continuous_time",
            "KERN_BOOTTIME",
            "getattrlist(",
            "fgetattrlist(",
            "getattrlistat(",
            "getattrlistbulk(",
            "stat(",
            "fstat(",
            "fstatat(",
            "lstat(",
            "statfs(",
            "fstatfs(",
            "statvfs(",
            "fstatvfs(",
            "activeInputModes"
        ]
        for pattern in otherRequiredReasonPatterns {
            #expect(
                !compactProduction.contains(pattern),
                "Undeclared required-reason API: \(pattern)"
            )
        }
    }

    @Test
    func readmeDocumentsDeliveryAndPrivacyBoundaries() throws {
        let readme = try source("README.md")
        for phrase in [
            "Always Location",
            "notifications",
            "Background App Refresh",
            "new region-triggered arrival detection",
            "not force-quit",
            "does not cancel local notifications that were already scheduled",
            "process-active listener",
            "best effort",
            "trusted server",
            "APNs",
            "FCM",
            "out of scope",
            "within 2 km",
            "no older than 30 seconds",
            "no worse than 100 m",
            "location, server timestamp, and pseudonymous app-generated reporter ID",
            "PrivacyInfo.xcprivacy",
            "App Store Connect privacy disclosures"
        ] {
            #expect(
                readme.localizedCaseInsensitiveContains(phrase),
                "README missing delivery/privacy contract: \(phrase)"
            )
        }
        #expect(!readme.localizedCaseInsensitiveContains("anonymous device reporter ID"))
        #expect(!readme.contains("FirebaseFirestoreSwift"))
        #expect(!readme.contains("does not trigger false-positive alerts"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )
    }

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
    }

    private func productionSource() throws -> String {
        let graph = try ProjectGraph(root: repositoryRoot)
        let app = try graph.target(named: "AggieParkPlace")
        return try graph.sourceMemberPaths(for: app)
            .sorted()
            .map(source)
            .joined(separator: "\n")
    }

    private func projectStrings(in value: Any) -> [String] {
        if let string = value as? String {
            return [string]
        }
        if let values = value as? [Any] {
            return values.flatMap(projectStrings)
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.keys + dictionary.values.flatMap(projectStrings)
        }
        return []
    }

    private func firebaseConfigurationArtifacts() throws -> [String] {
        let excludedDirectories = Set([".build", ".git", ".swiftpm", ".superpowers", "DerivedData"])
        let configurationNames = Set([
            "Package.swift",
            "Package.resolved",
            "Podfile",
            "Podfile.lock",
            "Cartfile",
            "Cartfile.resolved"
        ])
        let enumerator = try #require(
            FileManager.default.enumerator(
                at: repositoryRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: []
            )
        )
        var artifacts: [String] = []
        for case let url as URL in enumerator {
            let relativePath = String(url.path.dropFirst(repositoryRoot.path.count + 1))
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isDirectory == true, excludedDirectories.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            if url.lastPathComponent == "GoogleService-Info.plist" {
                artifacts.append(relativePath)
                continue
            }
            if values.isDirectory == true,
               ["framework", "xcframework"].contains(url.pathExtension.lowercased()),
               url.lastPathComponent.localizedCaseInsensitiveContains("firebase") {
                artifacts.append(relativePath)
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true,
                  configurationNames.contains(url.lastPathComponent) else { continue }
            let contents = try String(contentsOf: url, encoding: .utf8)
            if contents.localizedCaseInsensitiveContains("firebase")
                || contents.localizedCaseInsensitiveContains("GoogleService-Info.plist") {
                artifacts.append(relativePath)
            }
        }
        return artifacts.sorted()
    }
}
