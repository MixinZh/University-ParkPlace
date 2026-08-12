import Foundation
import Testing

@Suite("RepositoryConfigurationTests")
struct RepositoryConfigurationTests {
    @Test
    func personalTeamSigningExcludesRestrictedCapabilitiesAndKeepsEntitlementsGroupOnly() throws {
        let graph = try ProjectGraph(root: repositoryRoot)
        let entitlementURL = repositoryRoot
            .appendingPathComponent("AggieParkPlace/AggieParkPlace.entitlements")
        let entitlementData = try Data(contentsOf: entitlementURL)
        let entitlement = try #require(
            PropertyListSerialization.propertyList(from: entitlementData, format: nil)
                as? [String: Any]
        )

        #expect(entitlement["com.apple.developer.usernotifications.time-sensitive"] == nil)

        let references = graph.fileReferences(
            path: "AggieParkPlace/AggieParkPlace.entitlements"
        )
        #expect(references.count == 1)
        let referenceID = try #require(references.first?.id)
        #expect(references.first?.object["lastKnownFileType"] as? String == "text.plist.entitlements")
        #expect(references.first?.object["sourceTree"] as? String == "SOURCE_ROOT")
        #expect(graph.groupChildOccurrences(of: referenceID) == 1)
        #expect(graph.buildFileOccurrences(fileReferenceID: referenceID) == 0)

        let infoReference = try #require(
            graph.fileReferences(path: "AggieParkPlace/Info.plist").first
        )
        #expect(graph.groupChildOccurrences(of: infoReference.id) == 1)
        #expect(graph.buildFileOccurrences(fileReferenceID: infoReference.id) == 0)

        let app = try graph.target(named: "AggieParkPlace")
        let test = try graph.target(named: "AggieParkPlaceTests")
        let appConfigurations = try graph.configurations(for: app)
        #expect(Set(appConfigurations.map(\.name)) == Set(["Debug", "Release"]))
        for configuration in appConfigurations {
            #expect(
                configuration.settings["CODE_SIGN_ENTITLEMENTS"] as? String
                    == "AggieParkPlace/AggieParkPlace.entitlements"
            )
        }
        for configuration in try graph.configurations(for: test) {
            #expect(configuration.settings["CODE_SIGN_ENTITLEMENTS"] == nil)
        }
        #expect(
            Set(graph.configurationIDs(settingEntitlements: "AggieParkPlace/AggieParkPlace.entitlements"))
                == Set(try graph.configurationIDs(for: app))
        )

        let capabilities = try graph.systemCapabilities(targetID: app.id)
        #expect(capabilities["com.apple.UserNotifications.time-sensitive"] == nil)
        #expect(capabilities["com.apple.Push"] == nil)
    }

    @Test
    func sourceAndTestMembershipsAreExactAndIsolated() throws {
        let graph = try ProjectGraph(root: repositoryRoot)
        let app = try graph.target(named: "AggieParkPlace")
        let test = try graph.target(named: "AggieParkPlaceTests")
        let appMembers = try graph.sourceMemberPaths(for: app)
        let testMembers = try graph.sourceMemberPaths(for: test)
        let appSources = try productionSwiftInventory()
        let testSources = try swiftInventory(under: "Tests/AggieParkPlaceCoreTests")

        for name in appSources {
            #expect(appMembers.filter { $0 == name }.count == 1, "Bad app membership for \(name)")
            #expect(!testMembers.contains(name), "App source leaked into tests: \(name)")
        }
        for name in testSources {
            #expect(testMembers.filter { $0 == name }.count == 1, "Bad test membership for \(name)")
            #expect(!appMembers.contains(name), "Test source leaked into app: \(name)")
        }
        #expect(appMembers.count == appSources.count, "Unexpected or duplicate app Sources entries")
        #expect(testMembers.count == testSources.count, "Unexpected or duplicate test Sources entries")
        #expect(Set(appMembers) == Set(appSources), "App Sources do not match repository inventory")
        #expect(Set(testMembers) == Set(testSources), "Test Sources do not match repository inventory")
    }

    @Test
    func projectAndHostedTestConfigurationRemainIntact() throws {
        let graph = try ProjectGraph(root: repositoryRoot)
        #expect(graph.objectVersion == "56")
        #expect(graph.root["rootObject"] as? String == "1F4C5B6A2C4A001100A00001")
        let project = try graph.projectObject()
        #expect(project["compatibilityVersion"] as? String == "Xcode 14.0")
        let attributes = try #require(project["attributes"] as? [String: Any])
        #expect(String(describing: attributes["LastUpgradeCheck"] ?? "") == "1600")

        let package = try source("Package.swift")
        #expect(package.contains("platforms: [.macOS(.v13), .iOS(.v15)]"))

        let app = try graph.target(named: "AggieParkPlace")
        let test = try graph.target(named: "AggieParkPlaceTests")
        #expect(app.id == "1F4C5B732C4A001100A00001")
        #expect(test.id == "1F4C5B922C4A001100A00001")
        #expect(
            app.object["buildPhases"] as? [String]
                == [
                    "1F4C5B702C4A001100A00001",
                    "1F4C5B712C4A001100A00001",
                    "1F4C5B722C4A001100A00001"
                ]
        )
        #expect(
            test.object["buildPhases"] as? [String]
                == [
                    "1F4C5B8F2C4A001100A00001",
                    "1F4C5B902C4A001100A00001",
                    "1F4C5B912C4A001100A00001"
                ]
        )
        for configuration in try graph.configurations(for: app) {
            #expect(configuration.settings["IPHONEOS_DEPLOYMENT_TARGET"] as? String == "15.0")
            #expect(configuration.settings["SWIFT_VERSION"] as? String == "5.0")
        }
        for configuration in try graph.configurations(for: test) {
            #expect(configuration.settings["BUNDLE_LOADER"] as? String == "$(TEST_HOST)")
            #expect(configuration.settings["GENERATE_INFOPLIST_FILE"] as? String == "YES")
            #expect(configuration.settings["IPHONEOS_DEPLOYMENT_TARGET"] as? String == "15.0")
            #expect(configuration.settings["PRODUCT_BUNDLE_IDENTIFIER"] as? String == "com.mixinzhao.AggieParkPlaceTests")
            #expect(configuration.settings["SDKROOT"] as? String == "iphoneos")
            #expect(configuration.settings["SWIFT_VERSION"] as? String == "5.0")
            #expect(
                configuration.settings["TEST_HOST"] as? String
                    == "$(BUILT_PRODUCTS_DIR)/AggieParkPlace.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/AggieParkPlace"
            )
        }

        let dependencyIDs = test.object["dependencies"] as? [String] ?? []
        #expect(dependencyIDs.count == 1)
        let dependency = try graph.object(id: #require(dependencyIDs.first))
        #expect(dependency["target"] as? String == app.id)
        let proxy = try graph.object(id: #require(dependency["targetProxy"] as? String))
        #expect(proxy["remoteGlobalIDString"] as? String == app.id)
        #expect(proxy["remoteInfo"] as? String == "AggieParkPlace")

        let scheme = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "AggieParkPlace.xcodeproj/xcshareddata/xcschemes/AggieParkPlace.xcscheme"
            ),
            encoding: .utf8
        )
        #expect(scheme.components(separatedBy: "<TestableReference").count - 1 == 1)
        let testableStart = try #require(scheme.range(of: "<TestableReference"))
        let testableEnd = try #require(
            scheme.range(of: "</TestableReference>", range: testableStart.lowerBound..<scheme.endIndex)
        )
        let testable = scheme[testableStart.lowerBound..<testableEnd.upperBound]
        #expect(testable.contains("BlueprintIdentifier = \"\(test.id)\""))
        #expect(testable.contains("BuildableName = \"AggieParkPlaceTests.xctest\""))
        #expect(testable.contains("skipped = \"NO\""))
        #expect(testable.contains("parallelizable = \"YES\""))
    }

    @Test
    func notificationAndBackgroundCapabilitiesStayNarrow() throws {
        let appSource = try source("AggieParkPlaceApp.swift")
        let info = try plist("AggieParkPlace/Info.plist")
        let backgroundModes = info["UIBackgroundModes"] as? [String] ?? []

        #expect(backgroundModes == ["location"])
        #expect(!appSource.contains("options: [.alert, .sound, .badge, .timeSensitive]"))
        #expect(!appSource.contains("options: [.timeSensitive"))

        let entitlement = try plist("AggieParkPlace/AggieParkPlace.entitlements")
        #expect(entitlement["aps-environment"] == nil)
    }

    @Test
    func notificationSettingsUIUsesCurrentIOS15CompatibleState() throws {
        let appSource = try source("AggieParkPlaceApp.swift")

        #expect(!appSource.contains("geo.notificationDenied"))
        #expect(appSource.contains("if !geo.notificationDeliveryWarnings.isEmpty"))
        #expect(!appSource.contains(".fontWeight("))
    }

    @Test
    func productionSourcesContainNoNetworkBackendActivationPath() throws {
        let production = try productionSwiftInventory()
            .map(source)
            .joined(separator: "\n")
        let networkBackendTokens = [
            "URLSession",
            "URLRequest",
            "NSURLConnection",
            "NWConnection",
            "NWListener",
            "NWBrowser",
            "WebSocket",
            "import Network",
            "import CloudKit",
            "CKContainer",
            "Data(contentsOf:",
            "String(contentsOf:"
        ]
        for token in networkBackendTokens {
            #expect(!production.contains(token), "Production network path found: \(token)")
        }

        let normalized = production.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        )
        let backendConformance = #"(?:class|struct|actor|enum|extension|protocol)\s+(?!EnforcementBackend\b)[^{}]*:\s*[^{}]*\bEnforcementBackend\b"#
        #expect(
            normalized.range(of: backendConformance, options: .regularExpression) == nil,
            "The base target must not contain a concrete or derived enforcement backend"
        )
        #expect(production.contains("static let backend: EnforcementBackend? = nil"))
    }

    @Test
    func repositoryTracksDependencyLocksAndIgnoresLocalSecretArtifacts() throws {
        let ignoredLines = Set(
            try source(".gitignore")
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        )

        #expect(!ignoredLines.contains("Package.resolved"))
        for pattern in [
            ".claude/",
            ".env",
            ".env.*",
            "!.env.example",
            "Secrets.xcconfig",
            "AuthKey_*.p8",
            "*.p12",
            "*.mobileprovision"
        ] {
            #expect(ignoredLines.contains(pattern), ".gitignore missing \(pattern)")
        }

        let project = try source("AggieParkPlace.xcodeproj/project.pbxproj")
        let package = try source("Package.swift")
        let hasRemoteDependency = project.contains("XCRemoteSwiftPackageReference")
            || containsRemotePackageDeclaration(package)
        if hasRemoteDependency {
            let lockfileCandidates = [
                repositoryRoot.appendingPathComponent("Package.resolved"),
                repositoryRoot.appendingPathComponent(
                    "AggieParkPlace.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
                )
            ]
            #expect(
                lockfileCandidates.contains { FileManager.default.fileExists(atPath: $0.path) },
                "Remote dependencies require a checked-in Package.resolved"
            )
        }
    }

    @Test
    func remoteDependencyDetectionCoversMultilineAndRegistryDeclarations() {
        #expect(containsRemotePackageDeclaration("""
        dependencies: [
            .package(
                url: "https://example.com/example-package.git",
                from: "1.0.0"
            )
        ]
        """))
        #expect(containsRemotePackageDeclaration("""
        dependencies: [
            .package(
                id: "com.example.example-package",
                from: "1.0.0"
            )
        ]
        """))
        #expect(!containsRemotePackageDeclaration("""
        dependencies: [
            .package(path: "../LocalPackage")
        ]
        """))
    }

    @Test
    func securityPolicyProvidesAPrivateDataMinimizingReportPath() throws {
        let policy = try source("SECURITY.md")
        let disclaimers = try source("DISCLAIMERS")

        for phrase in [
            "mixinzh@outlook.com",
            "Do not open a public issue",
            "Do not include real user location data",
            "latest commit on `main`",
            "coordinated disclosure"
        ] {
            #expect(
                policy.localizedCaseInsensitiveContains(phrase),
                "SECURITY.md missing \(phrase)"
            )
        }
        #expect(!disclaimers.localizedCaseInsensitiveContains("bugs or security concerns"))
        #expect(disclaimers.contains("Open a public issue for non-security bugs"))
    }

    @Test
    func githubVerificationIsReadOnlyAndPinsEveryActionByFullCommit() throws {
        let workflow = try source(".github/workflows/verify.yml")

        #expect(workflow.contains("pull_request:"))
        #expect(workflow.contains("push:"))
        #expect(workflow.contains("contents: read"))
        #expect(workflow.contains("persist-credentials: false"))
        #expect(workflow.contains("Require a tracked lockfile for remote packages"))
        #expect(workflow.contains("git ls-files -- Package.resolved"))
        #expect(workflow.contains("Run app-hosted tests"))
        #expect(workflow.contains("name=iPhone 17 Pro"))
        #expect(workflow.contains("DEVELOPER_DIR: /Applications/Xcode_26.6.app/Contents/Developer"))
        #expect(workflow.contains("OS=26.5"))
        #expect(workflow.contains("--disable-automatic-resolution"))
        #expect(workflow.contains("--no-parallel"))
        #expect(workflow.contains("-disableAutomaticPackageResolution"))
        #expect(workflow.contains("-onlyUsePackageVersionsFromResolvedFile"))
        #expect(workflow.contains("-parallel-testing-enabled NO"))
        #expect(!workflow.contains("pull_request_target:"))

        let actionLines = workflow.split(separator: "\n").filter {
            $0.contains("uses:")
        }
        #expect(!actionLines.isEmpty)
        for line in actionLines {
            let action = line.split(separator: "@", maxSplits: 1)
            #expect(action.count == 2, "Action is not pinned: \(line)")
            guard action.count == 2 else { continue }
            let reference = action[1].split(whereSeparator: { $0.isWhitespace })[0]
            #expect(reference.count == 40, "Action needs a full commit SHA: \(line)")
            #expect(
                reference.allSatisfy { $0.isHexDigit },
                "Action reference is not a commit SHA: \(line)"
            )
        }

        let dependabot = try source(".github/dependabot.yml")
        #expect(dependabot.contains("package-ecosystem: \"github-actions\""))
        #expect(dependabot.contains("package-ecosystem: \"swift\""))
    }

    @Test
    func paymentHandoffUsesPinnedHTTPSInsteadOfAHijackableCustomScheme() throws {
        let appSource = try source("AggieParkPlaceApp.swift")

        #expect(appSource.contains("https://aimsmobilepay.com"))
        #expect(!appSource.contains("aimsmobilepay://"))
    }

    @Test
    func readmeDocumentsTheRealArrivalContract() throws {
        let readme = try source("README.md")
        for phrase in [
            "1 campus sentinel",
            "16 persistent",
            "up to 3 dynamic",
            "2,500 m",
            "250 m",
            "wake hints",
            "three qualifying observations",
            "20 continuous seconds",
            "125 m",
            "1.5 m/s",
            "point-centered circles",
            "Always Location",
            "Background App Refresh",
            "force-quit",
            "prompt-free",
            "Diagnostics",
            "Send test notification",
            "Time Sensitive",
            "Scheduled Summary",
            "fails closed",
            "authenticated",
            "attested"
        ] {
            #expect(readme.localizedCaseInsensitiveContains(phrase), "README missing \(phrase)")
        }
        #expect(!readme.contains("19 campus regions"))
        #expect(!readme.contains("150 m"))
        #expect(!readme.contains("FirebaseCore"))
        #expect(!readme.contains("FirebaseFirestore"))
        #expect(!readme.contains("FirebaseFirestoreSwift"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(path),
            encoding: .utf8
        )
    }

    private func containsRemotePackageDeclaration(_ manifest: String) -> Bool {
        manifest.range(
            of: #"\.package\s*\(\s*(?:url|id)\s*:"#,
            options: .regularExpression
        ) != nil
    }

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )
    }

    private func productionSwiftInventory() throws -> [String] {
        let rootEntries = try FileManager.default.contentsOfDirectory(
            at: repositoryRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        )
        let rootSources = rootEntries.compactMap { url -> String? in
            guard url.pathExtension == "swift", url.lastPathComponent != "Package.swift" else {
                return nil
            }
            return url.lastPathComponent
        }
        return try (rootSources
            + swiftInventory(under: "AggieParkPlace")
            + swiftInventory(under: "Sources/AggieParkPlaceCore"))
            .sorted()
    }

    private func swiftInventory(under relativeDirectory: String) throws -> [String] {
        let directory = repositoryRoot.appendingPathComponent(relativeDirectory)
        let enumerator = try #require(
            FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
            )
        )
        var paths: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            paths.append(String(url.path.dropFirst(repositoryRoot.path.count + 1)))
        }
        return paths.sorted()
    }
}

struct ProjectGraph {
    struct Target {
        let id: String
        let object: [String: Any]
    }

    struct Configuration {
        let name: String
        let settings: [String: Any]
    }

    let root: [String: Any]
    let objects: [String: [String: Any]]

    init(root repositoryRoot: URL) throws {
        let data = try Data(
            contentsOf: repositoryRoot.appendingPathComponent(
                "AggieParkPlace.xcodeproj/project.pbxproj"
            )
        )
        let propertyList = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )
        root = propertyList
        let rawObjects = try #require(propertyList["objects"] as? [String: Any])
        objects = try rawObjects.reduce(into: [:]) { result, entry in
            result[entry.key] = try #require(entry.value as? [String: Any])
        }
    }

    var objectVersion: String {
        String(describing: root["objectVersion"] ?? "")
    }

    func object(id: String) throws -> [String: Any] {
        try #require(objects[id], "Missing PBX object \(id)")
    }

    func projectObject() throws -> [String: Any] {
        try object(id: #require(root["rootObject"] as? String))
    }

    func target(named name: String) throws -> Target {
        let project = try projectObject()
        let targetIDs = project["targets"] as? [String] ?? []
        for id in targetIDs {
            let value = try object(id: id)
            if value["name"] as? String == name {
                return Target(id: id, object: value)
            }
        }
        Issue.record("Missing target \(name)")
        throw ProjectGraphError.missingTarget(name)
    }

    func configurations(for target: Target) throws -> [Configuration] {
        let listID = try #require(target.object["buildConfigurationList"] as? String)
        let list = try object(id: listID)
        return try (list["buildConfigurations"] as? [String] ?? []).map { id in
            let configuration = try object(id: id)
            return Configuration(
                name: configuration["name"] as? String ?? "",
                settings: configuration["buildSettings"] as? [String: Any] ?? [:]
            )
        }
    }

    func configurationIDs(for target: Target) throws -> [String] {
        let listID = try #require(target.object["buildConfigurationList"] as? String)
        let list = try object(id: listID)
        return list["buildConfigurations"] as? [String] ?? []
    }

    func configurationIDs(settingEntitlements path: String) -> [String] {
        objects.compactMap { id, object in
            guard object["isa"] as? String == "XCBuildConfiguration",
                  let settings = object["buildSettings"] as? [String: Any],
                  settings["CODE_SIGN_ENTITLEMENTS"] as? String == path else { return nil }
            return id
        }
    }

    func sourceMemberPaths(for target: Target) throws -> [String] {
        let phaseIDs = target.object["buildPhases"] as? [String] ?? []
        let sourcePhases = try phaseIDs.map(object).filter {
            $0["isa"] as? String == "PBXSourcesBuildPhase"
        }
        #expect(sourcePhases.count == 1)
        let buildFileIDs = sourcePhases.flatMap { $0["files"] as? [String] ?? [] }
        return try buildFileIDs.map { buildFileID in
            let buildFile = try object(id: buildFileID)
            let fileReference = try object(
                id: #require(buildFile["fileRef"] as? String)
            )
            _ = fileReference
            return try canonicalPath(
                forFileReferenceID: #require(buildFile["fileRef"] as? String)
            )
        }
    }

    func canonicalPath(forFileReferenceID fileReferenceID: String) throws -> String {
        let reference = try object(id: fileReferenceID)
        let path = try #require(reference["path"] as? String)
        guard reference["sourceTree"] as? String == "<group>" else { return path }
        guard let parentID = parentGroupID(containing: fileReferenceID) else { return path }
        let base = try canonicalGroupPath(id: parentID, visited: [])
        return base.isEmpty ? path : "\(base)/\(path)"
    }

    private func canonicalGroupPath(id: String, visited: Set<String>) throws -> String {
        guard !visited.contains(id) else { throw ProjectGraphError.groupCycle(id) }
        var visited = visited
        visited.insert(id)
        let group = try object(id: id)
        let ownPath = group["path"] as? String ?? ""
        guard group["sourceTree"] as? String == "<group>",
              let parentID = parentGroupID(containing: id) else { return ownPath }
        let parentPath = try canonicalGroupPath(id: parentID, visited: visited)
        if parentPath.isEmpty { return ownPath }
        if ownPath.isEmpty { return parentPath }
        return "\(parentPath)/\(ownPath)"
    }

    private func parentGroupID(containing childID: String) -> String? {
        objects.first { _, object in
            guard object["isa"] as? String == "PBXGroup" else { return false }
            return (object["children"] as? [String] ?? []).contains(childID)
        }?.key
    }

    func fileReferences(path: String) -> [(id: String, object: [String: Any])] {
        objects.compactMap { id, object in
            guard object["isa"] as? String == "PBXFileReference",
                  object["path"] as? String == path else { return nil }
            return (id, object)
        }
    }

    func groupChildOccurrences(of id: String) -> Int {
        objects.values.reduce(0) { count, object in
            guard object["isa"] as? String == "PBXGroup" else { return count }
            return count + (object["children"] as? [String] ?? []).filter { $0 == id }.count
        }
    }

    func buildFileOccurrences(fileReferenceID: String) -> Int {
        objects.values.filter {
            $0["isa"] as? String == "PBXBuildFile"
                && $0["fileRef"] as? String == fileReferenceID
        }.count
    }

    func systemCapabilities(targetID: String) throws -> [String: Any] {
        let project = try projectObject()
        let attributes = try #require(project["attributes"] as? [String: Any])
        let targetAttributes = try #require(attributes["TargetAttributes"] as? [String: Any])
        let target = try #require(targetAttributes[targetID] as? [String: Any])
        return target["SystemCapabilities"] as? [String: Any] ?? [:]
    }
}

enum ProjectGraphError: Error {
    case missingTarget(String)
    case groupCycle(String)
}
