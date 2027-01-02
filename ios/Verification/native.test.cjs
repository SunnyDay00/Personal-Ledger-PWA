// Parse the project with the repository's local tools. No builds, network or real accounts.
const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync, existsSync, readdirSync } = require("node:fs");
const { resolve } = require("node:path");
const { DOMParser } = require("@xmldom/xmldom");
const plist = require("plist");
const xcode = require("xcode");

const ios = resolve(__dirname, "..");
const read = name => readFileSync(resolve(ios, name), "utf8");
const project = xcode.project(resolve(ios, "PersonalLedger.xcodeproj/project.pbxproj"));
project.parseSync();
const objects = project.hash.project.objects;
const root = objects.PBXProject[project.hash.project.rootObject];
const targetID = root.targets[0].value;
const target = objects.PBXNativeTarget[targetID];
const info = plist.parse(read("NativeApp/Info.plist"));
const app = read("NativeApp/LedgerApplication.swift");
const ui = name => read("LedgerUI/Sources/LedgerUI/" + name + ".swift");
const start = ui("Launch/LedgerLaunch");
const launch = ui("Launch/LedgerRoot");
const database = read("LedgerCore/Sources/LedgerCore/LedgerDatabase.swift");
const phases = name => objects["PBX" + name + "BuildPhase"];
const phaseFiles = name => {
    const phase = target.buildPhases.map(p => phases(name)[p.value]).find(Boolean);
    return phase.files.map(f => objects.PBXBuildFile[f.value]);
};
const paths = name => phaseFiles(name).map(f => objects.PBXFileReference[f.fileRef].path);
const configs = item => objects.XCConfigurationList[item.buildConfigurationList].buildConfigurations
    .map(id => objects.XCBuildConfiguration[id.value]);
function ordered(source, ...parts) {
    let pos = 0;
    for (const part of parts) {
        const i = source.indexOf(part, pos);
        assert.ok(i >= 0, "Missing or out of order: " + part);
        pos = i + part.length;
    }
}

test("Shared scheme, product and both configurations point at the native application", () => {
    assert.equal(root.targets.length, 3);
    assert.deepEqual(target.dependencies, []);
    assert.equal(target.name, "PersonalLedger");
    const product = objects.PBXFileReference[target.productReference];
    assert.equal(product.path, "PersonalLedger.app");
    const scheme = new DOMParser().parseFromString(
        read("PersonalLedger.xcodeproj/xcshareddata/xcschemes/PersonalLedger.xcscheme"), "application/xml");
    const refs = Array.from(scheme.getElementsByTagName("BuildableReference"));
    assert.equal(refs.length, 3);
    for (const element of refs) {
        assert.equal(element.getAttribute("BlueprintIdentifier"), targetID);
        assert.equal(element.getAttribute("BuildableName"), product.path);
        assert.equal(element.getAttribute("ReferencedContainer"), "container:PersonalLedger.xcodeproj");
    }
    for (const owner of [root, target]) assert.deepEqual(configs(owner).map(c => c.name), ["Debug", "Release"]);
    for (const c of configs(root)) {
        assert.equal(c.buildSettings.IPHONEOS_DEPLOYMENT_TARGET, "26.0");
        assert.equal(c.buildSettings.SWIFT_VERSION, "6.0");
    }
});

test("Original iOS identity, localizations, supported rotations and URL scheme", () => {
    const old = plist.parse(read("App/App/Info.plist"));
    for (const key of ["CFBundleDisplayName", "CFBundleURLTypes", "CFBundleLocalizations",
        "UISupportedInterfaceOrientations", "UISupportedInterfaceOrientations~ipad", "UILaunchStoryboardName"]) {
        assert.deepEqual(info[key], old[key]);
    }
    assert.equal(info.CFBundleIdentifier, "$(PRODUCT_BUNDLE_IDENTIFIER)");
    assert.equal(info.CFBundleVersion, "$(CURRENT_PROJECT_VERSION)");
    assert.equal(info.CFBundleShortVersionString, "$(MARKETING_VERSION)");
    for (const {buildSettings:s} of configs(target)) {
        assert.equal(s.PRODUCT_BUNDLE_IDENTIFIER, old.CFBundleURLTypes[0].CFBundleURLName);
        assert.equal(s.MARKETING_VERSION, old.CFBundleShortVersionString);
        assert.ok(s.CURRENT_PROJECT_VERSION > Number(old.CFBundleVersion));
        assert.equal(s.INFOPLIST_FILE, "NativeApp/Info.plist");
        assert.equal(s.TARGETED_DEVICE_FAMILY, '"1,2"');
        assert.equal(s.SUPPORTS_MACCATALYST, "NO");
    }
});

test("Native scene and resources have no alternate web entry or build scripts", () => {
    assert.equal(info.UIMainStoryboardFile, undefined);
    const manifest = info.UIApplicationSceneManifest;
    assert.equal(manifest.UIApplicationSupportsMultipleScenes, false);
    const scene = manifest.UISceneConfigurations.UIWindowSceneSessionRoleApplication[0];
    assert.equal(scene.UISceneDelegateClassName, "$(PRODUCT_MODULE_NAME).LedgerSceneDelegate");
    assert.deepEqual(paths("Sources"), ["LedgerApplication.swift"]);
    assert.equal(target.buildPhases.length, 3);
    assert.deepEqual(paths("Resources"), ["App/App/Assets.xcassets", "App/App/Base.lproj/LaunchScreen.storyboard"]);
    for (const path of paths("Resources")) assert.ok(existsSync(resolve(ios, path)));
    for (const set of ["AppIcon.appiconset", "Splash.imageset"]) {
        const folder = "App/App/Assets.xcassets/" + set;
        for (const image of JSON.parse(read(folder + "/Contents.json")).images) {
            assert.ok(existsSync(resolve(ios, folder, image.filename)));
        }
    }
    ordered(app, "@main", "class LedgerApplication", "class LedgerSceneDelegate", "UIHostingController(rootView: LedgerRoot(");
    assert.doesNotMatch(app + launch, /Capacitor|WKWebView|MainViewController|UIWebView/);
});

test("Local Swift products and all declared app resources exist", () => {
    const [dependency] = target.packageProductDependencies;
    assert.equal(phaseFiles("Frameworks")[0].productRef, dependency.value);
    const product = objects.XCSwiftPackageProductDependency[dependency.value];
    assert.equal(product.package, root.packageReferences[0].value);
    assert.equal(objects.XCLocalSwiftPackageReference[product.package].relativePath, "LedgerUI");
    assert.equal(product.productName, "LedgerUI");
    assert.match(read("LedgerUI/Package.swift"), /\.package\(path: "\.\.\/LedgerCore"\)/);
    for (const name of ["LedgerCore", "LedgerUI"]) {
        const manifest = read(name + "/Package.swift");
        assert.match(manifest, /\.iOS\("26\.0"\)/);
        assert.doesNotMatch(manifest, /\.package\(url:/);
        const copies = [...manifest.matchAll(/\.copy\("([^"]+)"\)/g)];
        assert.ok(copies.length >= (name === "LedgerCore" ? 4 : 5));
        for (const [, path] of copies) assert.ok(existsSync(resolve(ios, name, "Sources", name, path)), path);
    }
    assert.match(launch, /LedgerShell\(model: home\)/);
    assert.doesNotMatch(ui("LedgerShell"), /page\(\.|hostOverlay|EmptyView/);
});

test("Launch reuses the native database and never opens a web container", () => {
    ordered(start, "try await database.openNativeStore()", "try await showHome", "private func stop(");
    assert.doesNotMatch(start + launch + database, /LegacyReader|WebKit|confirmNewInstallation|确认迁移|确认是新装/);
    assert.doesNotMatch(database, /accountRequest\(|URLSession|syncAccount\(/);
    assert.doesNotMatch(start.split("private func stop(")[1], /openNativeStore|showHome\(/);
});

test("Only an empty native store can initialize, with no staging or orphan rows", () => {
    ordered(database, "public func openNativeStore()", "if try isActive()", "try currentDataset()",
        "throw LedgerFailure.incomplete", "return", "storage.transaction", "!isActive()",
        "SELECT staging", "SELECT record_id FROM records LIMIT 1", "throw LedgerFailure.incomplete",
        "try putSettings", "SET active=?", "AND active IS NULL AND staging IS NULL");
    assert.doesNotMatch(database, /SET active=staging|DELETE FROM records/);
});

test("Cold and warm scene delivery consumes a request once before reading an image", () => {
    ordered(app, "connectionOptions.shortcutItem", "launch.open(item)", "connectionOptions.urlContexts", "launch.open(url)");
    ordered(app, "openURLContexts", "launch?.open(url)", "performActionFor", "completionHandler(launch?.open(shortcutItem)");
    ordered(start, "pasteboard.hasImages", "pasteboard.image?.pngData()");
    ordered(start, "func deliver()", "guard active, case .ready", "pending = nil", "guard home.canOpenShortcut",
        "request.clipboard = readImage()", "home.receive(request)");
    assert.doesNotMatch(start, /pasteboard\.(items|string|strings|urls)\b/);
    assert.match(ui("LedgerHomeModel"), /routes\.entry == nil/);
});

test("Legacy entry fields reach a new editable draft without saving", () => {
    const old = read("../components/Layout.tsx").split("const openAddFromUrl")[1].split("Handle Deep Links")[0];
    const queryNames = [...new Set(Array.from(old.matchAll(/params\.get\('([^']+)'\)/g), m => m[1]))];
    const parser = ui("Launch/EntryLink");
    const fields = [...new Set(Array.from(parser.matchAll(/(?:label|value)\("([^"]+)"\)/g), m => m[1]))];
    assert.deepEqual(fields.sort(), queryNames.sort());
    assert.equal(fields.length, 7);
    ordered(parser, '"personalledger"', '"add"', 'value("ledgerId") ?? value("ledger_id")');
    ordered(ui("LedgerHomeModel"), "beginEntry(request.type", "request.prefill?.ledgerName",
        "entryTarget = named.recordID", "entryPrefill = request.prefill");
    ordered(ui("Entry/EntryDraft"), "original == nil ? prefill : nil", "seed?.note", "seed?.amount", "seed?.categoryName");
    assert.doesNotMatch(parser + app + start, /saveEntry|saveFromEntry|apply\(|syncAccount|\.submit\(/);
});

test("Package checks use an iOS simulator test bundle hosted by the original application target", () => {
    const id = root.targets[1].value;
    const tests = objects.PBXNativeTarget[id];
    assert.equal(tests.name, "LedgerReviewTests");
    assert.equal(objects.PBXTargetDependency[tests.dependencies[0].value].target, targetID);
    for (const config of configs(tests)) {
        assert.equal(config.buildSettings.SUPPORTED_PLATFORMS, "iphonesimulator");
        assert.equal(config.buildSettings.TEST_HOST, '"$(BUILT_PRODUCTS_DIR)/PersonalLedger.app/PersonalLedger"');
    }
    const references = phaseName => {
        const phases = objects["PBX" + phaseName + "BuildPhase"];
        const phase = tests.buildPhases.map(p => phases[p.value]).find(Boolean);
        return phase.files.map(f => objects.PBXFileReference[objects.PBXBuildFile[f.value].fileRef].path).sort();
    };
    const allTests = ["LedgerCore", "LedgerUI"].flatMap(name => {
        const folder = name + "/Tests/" + name + "Tests";
        return readdirSync(resolve(ios, folder)).filter(s => s.endsWith(".swift")).map(s => folder + "/" + s);
    });
    assert.deepEqual(references("Sources"), allTests.sort());
    assert.deepEqual(references("Resources").map(s => s.split("/").pop()), ["HomeReview.json", "ReviewImage.png"]);
    const scheme = new DOMParser().parseFromString(
        read("PersonalLedger.xcodeproj/xcshareddata/xcschemes/PersonalLedgerReview.xcscheme"), "application/xml");
    const entry = scheme.getElementsByTagName("TestableReference")[0];
    assert.equal(entry.getAttribute("skipped"), "NO");
    assert.equal(entry.getElementsByTagName("BuildableReference")[0].getAttribute("BlueprintIdentifier"), id);
});

test("Only the simulator review scheme drives the app with XCUITest", () => {
    const id = root.targets[2].value;
    const tests = objects.PBXNativeTarget[id];
    assert.equal(tests.name, "LedgerGestureTests");
    assert.equal(tests.productType, '"com.apple.product-type.bundle.ui-testing"');
    assert.equal(objects.PBXTargetDependency[tests.dependencies[0].value].target, targetID);
    for (const config of configs(tests)) {
        assert.equal(config.buildSettings.SUPPORTED_PLATFORMS, "iphonesimulator");
        assert.equal(config.buildSettings.TEST_TARGET_NAME, target.name);
    }
    const scheme = new DOMParser().parseFromString(
        read("PersonalLedger.xcodeproj/xcshareddata/xcschemes/PersonalLedgerReview.xcscheme"), "application/xml");
    const entry = scheme.getElementsByTagName("TestableReference")[1];
    assert.equal(entry.getAttribute("skipped"), "NO");
    assert.equal(entry.getElementsByTagName("BuildableReference")[0].getAttribute("BlueprintIdentifier"), id);
    const interaction = read("Verification/UITests/BottomBarUITests.swift");
    ordered(interaction, "app.launch()", "thenDragTo:", "drag(home, add)", "drag(home, ledgers)", "stats.press", "add.tap()");
});

test("Native navigation owns the subpages and tab transitions leave the glass bar mounted", () => {
    for (const name of ["Settings/SettingsView", "Onboarding/OnboardingView"]) {
        const page = ui(name);
        ordered(page, "NavigationStack(path: navigation)", ".navigationDestination(for:", "if path.isEmpty");
        assert.match(page, /\.toolbar\(\.hidden, for: \.navigationBar\)/);
    }
    const shell = ui("LedgerShell");
    ordered(shell, "content(book: book", "value: model.tab", "bottomBar(book:", "value: model.routes.surface");
    assert.match(shell, /accessibilityReduceMotion/);
    ordered(shell, "keyboardWillShowNotification", "keyboardVisible = true", "keyboardDidHideNotification", "keyboardVisible = false");
    assert.match(shell, /model.routes.hidesBar .*\|\| keyboardVisible/);
    ordered(ui("Settings/AutoRecordEditor"), ".fullScreenCover", "get: { state.presenting }", "state.dismiss()", "AutoRecordForm(", ".presentationBackground(.clear)");
    assert.match(ui("Settings/AutoRecordEditor"), /state.presenting && model.errorMessage != nil/);
    assert.match(shell, /transaction.disablesAnimations = true/);
    for (const name of ["HomeView", "Statistics/StatisticsView"]) {
        assert.doesNotMatch(ui(name), /appeared \? 0 : viewport.size.height/);
    }
    assert.match(ui("HomeView"), /\.numericText\(value:/);
    assert.match(ui("NativeBottomBar"), /UIGlassEffect\(style: \.regular\)/);
    for (const name of ["HomeHeader", "Entry/EntryKeypad", "Settings/SettingsView", "Settings/AssistantSettingsView", "AttachmentViewer"]) {
        assert.match(ui(name), /\.ledgerActivityRotation\(\)/);
        assert.doesNotMatch(ui(name), /TimelineView\(\.animation\)/);
    }
    assert.match(ui("OriginalStyle"), /scene == \.active && !reduced/);
});

test("Switching tabs reuses the prepared pages and avoids synchronous audio work", () => {
    const model = ui("LedgerHomeModel");
    const select = model.split("public func select(")[1].split("func selectAssistant")[0];
    assert.doesNotMatch(select, /changeQuery\(|HomeProjection\(|StatsProjection\(|LedgerCardData\.list\(|\.refresh\(/);
    assert.match(select, /guard next != tab else/);
    assert.match(select, /pages\?\.returnHome\(\)/);
    const shell = ui("LedgerShell");
    assert.doesNotMatch(shell, /StatsProjection\(|LedgerCardData\.list\(/);
    assert.match(shell, /model\.ledgerCards/);
    assert.match(ui("HomeFeedback"), /await audio\.play\(sound\)/);
    assert.match(ui("NativeBottomBar"), /layer\.shadowPath/);
});

test("Only the iOS app and its review scheme are built on the native branch", () => {
    const workflow = name => read("../.github/workflows/" + name + ".yml");
    const native = workflow("native-ledger");
    for (const name of ["android-build", "ios-build"]) {
        assert.ok(workflow(name).includes("github.ref != 'refs/heads/codex/ios-26-native-parity'"));
    }
    assert.match(native, /branches: \[codex\/ios-26-native-parity\]/);
    assert.match(native, /xcode-version: '26'/);
    assert.ok(native.includes("【模拟器验收】") && native.includes('["simulator"]') && native.includes('["simulator","device"]'));
    const device = read("Verification/device.sh");
    const simulator = read("Verification/simulator.sh");
    assert.doesNotMatch(native + device + simulator, /\bnpm\b|npx|pod install|gradlew|cap sync|\.xcworkspace/);
    ordered(simulator, "simctl create", "-scheme PersonalLedgerReview", "build-for-testing", "test-without-building", "xcresulttool export attachments");
    ordered(device, "-scheme PersonalLedger", "generic/platform=iOS", "CODE_SIGNING_ALLOWED=NO", "PersonalLedger-iOS26-unsigned.ipa");
});
