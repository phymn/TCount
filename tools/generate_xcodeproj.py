#!/usr/bin/env python3
"""Generate TCount.xcodeproj for TCount Version LiDAR.

The owner can open TCount.xcodeproj in Xcode, or regenerate it from project.yml
with XcodeGen (`xcodegen generate`).
"""
from __future__ import annotations

import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJ = ROOT / "TCount.xcodeproj"


def xid(name: str) -> str:
    return hashlib.sha1(name.encode()).hexdigest()[:24].upper()


def collect(rel: str, suffixes: tuple[str, ...]) -> list[str]:
    base = ROOT / rel
    files: list[str] = []
    if not base.exists():
        return files
    for path in sorted(base.rglob("*")):
        if path.is_file() and path.suffix in suffixes:
            files.append(str(path.relative_to(ROOT)))
    return files


core_sources = collect("TCount/Core", (".swift",))
app_sources = [p for p in collect("TCount", (".swift",)) if not p.startswith("TCount/Core/")]
metal_sources = collect("TCount", (".metal",))
app_resources = [
    "TCount/Resources/Assets.xcassets",
    "TCount/PrivacyInfo.xcprivacy",
]
if (ROOT / "TCount/Resources/PersonDetector.mlpackage").exists():
    app_resources.append("TCount/Resources/PersonDetector.mlpackage")
test_sources = collect("TCountTests", (".swift",)) + collect("Tests/TCountCoreTests", (".swift",))
# Tests import the app module (`@testable import TCount`) and must not recompile Core.
test_compile = test_sources

ids = {k: xid(k) for k in [
    "project", "main_group", "products", "core_group", "app_group", "tests_group",
    "app_target", "test_target",
    "app_sources_phase", "test_sources_phase",
    "app_resources_phase", "app_frameworks_phase", "test_frameworks_phase",
    "app_product", "test_product",
    "project_debug", "project_release", "project_configs",
    "app_debug", "app_release", "app_configs",
    "test_debug", "test_release", "test_configs",
    "app_dep_for_test", "app_proxy_test",
]}

file_ids: dict[str, str] = {}
build_ids: dict[str, str] = {}
for path in core_sources + app_sources + metal_sources + test_sources + app_resources + ["TCount/Info.plist"]:
    file_ids[path] = xid("file:" + path)
    build_ids["app:" + path] = xid("build:app:" + path)
    build_ids["test:" + path] = xid("build:test:" + path)

frameworks = [
    "ARKit.framework",
    "Vision.framework",
    "CoreML.framework",
    "Metal.framework",
    "MetalKit.framework",
    "MetalPerformanceShaders.framework",
    "Accelerate.framework",
    "AVFoundation.framework",
    "CoreVideo.framework",
    "SceneKit.framework",
    "UIKit.framework",
]
for fw in frameworks:
    file_ids[fw] = xid("fw:" + fw)
    build_ids[fw] = xid("fwbuild:" + fw)


def fileref(path: str) -> str:
    name = Path(path).name
    if path.endswith(".framework"):
        return (
            f"\t\t{file_ids[path]} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; "
            f"name = {name}; path = System/Library/Frameworks/{name}; sourceTree = SDKROOT; }};"
        )
    last = None
    if path.endswith(".xcassets"):
        last = "folder.assetcatalog"
    elif path.endswith(".mlpackage"):
        last = "folder.mlpackage"
    elif path.endswith(".plist") or path.endswith(".xcprivacy"):
        last = "text.plist.xml"
    elif path.endswith(".swift"):
        last = "sourcecode.swift"
    elif path.endswith(".metal"):
        last = "sourcecode.metal"
    known = f" lastKnownFileType = {last};" if last else ""
    return (
        f"\t\t{file_ids[path]} /* {name} */ = {{isa = PBXFileReference;{known} path = {path}; sourceTree = SOURCE_ROOT; }};"
    )


lines: list[str] = []
w = lines.append
w("// !$*UTF8*$!")
w("{")
w("\tarchiveVersion = 1;")
w("\tclasses = {")
w("\t};")
w("\tobjectVersion = 56;")
w("\tobjects = {")
w("")
w("/* Begin PBXBuildFile section */")
for path in core_sources + app_sources + metal_sources:
    w(
        f"\t\t{build_ids['app:' + path]} /* {Path(path).name} in Sources */ = "
        f"{{isa = PBXBuildFile; fileRef = {file_ids[path]} /* {Path(path).name} */; }};"
    )
for path in test_compile:
    w(
        f"\t\t{build_ids['test:' + path]} /* {Path(path).name} in Sources */ = "
        f"{{isa = PBXBuildFile; fileRef = {file_ids[path]} /* {Path(path).name} */; }};"
    )
for path in app_resources:
    w(
        f"\t\t{build_ids['app:' + path]} /* {Path(path).name} in Resources */ = "
        f"{{isa = PBXBuildFile; fileRef = {file_ids[path]} /* {Path(path).name} */; }};"
    )
for fw in frameworks:
    w(
        f"\t\t{build_ids[fw]} /* {fw} in Frameworks */ = "
        f"{{isa = PBXBuildFile; fileRef = {file_ids[fw]} /* {fw} */; }};"
    )
w("/* End PBXBuildFile section */")
w("")
w("/* Begin PBXContainerItemProxy section */")
w(f"\t\t{ids['app_proxy_test']} /* PBXContainerItemProxy */ = {{")
w("\t\t\tisa = PBXContainerItemProxy;")
w(f"\t\t\tcontainerPortal = {ids['project']} /* Project object */;")
w("\t\t\tproxyType = 1;")
w(f"\t\t\tremoteGlobalIDString = {ids['app_target']};")
w("\t\t\tremoteInfo = TCount;")
w("\t\t};")
w("/* End PBXContainerItemProxy section */")
w("")
w("/* Begin PBXFileReference section */")
w(
    f"\t\t{ids['app_product']} /* TCount.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; "
    f"includeInIndex = 0; path = TCount.app; sourceTree = BUILT_PRODUCTS_DIR; }};"
)
w(
    f"\t\t{ids['test_product']} /* TCountTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; "
    f"includeInIndex = 0; path = TCountTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};"
)
for path in core_sources + app_sources + metal_sources + test_sources + app_resources + ["TCount/Info.plist"]:
    w(fileref(path))
for fw in frameworks:
    w(fileref(fw))
w("/* End PBXFileReference section */")
w("")
w("/* Begin PBXFrameworksBuildPhase section */")
w(f"\t\t{ids['app_frameworks_phase']} /* Frameworks */ = {{")
w("\t\t\tisa = PBXFrameworksBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for fw in frameworks:
    w(f"\t\t\t\t{build_ids[fw]} /* {fw} in Frameworks */,")
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w(
    f"\t\t{ids['test_frameworks_phase']} /* Frameworks */ = {{isa = PBXFrameworksBuildPhase; "
    f"buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};"
)
w("/* End PBXFrameworksBuildPhase section */")
w("")
w("/* Begin PBXGroup section */")
w(f"\t\t{ids['main_group']} = {{")
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
w(f"\t\t\t\t{ids['core_group']} /* Core */,")
w(f"\t\t\t\t{ids['app_group']} /* TCount */,")
w(f"\t\t\t\t{ids['tests_group']} /* Tests */,")
w(f"\t\t\t\t{ids['products']} /* Products */,")
w("\t\t\t);")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f"\t\t{ids['products']} /* Products */ = {{")
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
w(f"\t\t\t\t{ids['app_product']} /* TCount.app */,")
w(f"\t\t\t\t{ids['test_product']} /* TCountTests.xctest */,")
w("\t\t\t);")
w("\t\t\tname = Products;")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f"\t\t{ids['core_group']} /* Core */ = {{")
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
for path in core_sources:
    w(f"\t\t\t\t{file_ids[path]} /* {Path(path).name} */,")
w("\t\t\t);")
w("\t\t\tname = Core;")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f"\t\t{ids['app_group']} /* TCount */ = {{")
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
for path in app_sources + metal_sources + app_resources + ["TCount/Info.plist"]:
    w(f"\t\t\t\t{file_ids[path]} /* {Path(path).name} */,")
w("\t\t\t);")
w("\t\t\tname = TCount;")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f"\t\t{ids['tests_group']} /* Tests */ = {{")
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
for path in test_sources:
    w(f"\t\t\t\t{file_ids[path]} /* {Path(path).name} */,")
w("\t\t\t);")
w("\t\t\tname = Tests;")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w("/* End PBXGroup section */")
w("")
w("/* Begin PBXNativeTarget section */")
w(f"\t\t{ids['app_target']} /* TCount */ = {{")
w("\t\t\tisa = PBXNativeTarget;")
w(f"\t\t\tbuildConfigurationList = {ids['app_configs']} /* Build configuration list for PBXNativeTarget \"TCount\" */;")
w("\t\t\tbuildPhases = (")
w(f"\t\t\t\t{ids['app_sources_phase']} /* Sources */,")
w(f"\t\t\t\t{ids['app_frameworks_phase']} /* Frameworks */,")
w(f"\t\t\t\t{ids['app_resources_phase']} /* Resources */,")
w("\t\t\t);")
w("\t\t\tbuildRules = ();")
w("\t\t\tdependencies = ();")
w("\t\t\tname = TCount;")
w("\t\t\tproductName = TCount;")
w(f"\t\t\tproductReference = {ids['app_product']} /* TCount.app */;")
w('\t\t\tproductType = "com.apple.product-type.application";')
w("\t\t};")
w(f"\t\t{ids['test_target']} /* TCountTests */ = {{")
w("\t\t\tisa = PBXNativeTarget;")
w(f"\t\t\tbuildConfigurationList = {ids['test_configs']} /* Build configuration list for PBXNativeTarget \"TCountTests\" */;")
w("\t\t\tbuildPhases = (")
w(f"\t\t\t\t{ids['test_sources_phase']} /* Sources */,")
w(f"\t\t\t\t{ids['test_frameworks_phase']} /* Frameworks */,")
w("\t\t\t);")
w("\t\t\tbuildRules = ();")
w("\t\t\tdependencies = (")
w(f"\t\t\t\t{ids['app_dep_for_test']} /* PBXTargetDependency */,")
w("\t\t\t);")
w("\t\t\tname = TCountTests;")
w("\t\t\tproductName = TCountTests;")
w(f"\t\t\tproductReference = {ids['test_product']} /* TCountTests.xctest */;")
w('\t\t\tproductType = "com.apple.product-type.bundle.unit-test";')
w("\t\t};")
w("/* End PBXNativeTarget section */")
w("")
w("/* Begin PBXProject section */")
w(f"\t\t{ids['project']} /* Project object */ = {{")
w("\t\t\tisa = PBXProject;")
w("\t\t\tattributes = {")
w("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
w("\t\t\t\tLastSwiftUpdateCheck = 1600;")
w("\t\t\t\tLastUpgradeCheck = 1600;")
w("\t\t\t\tTargetAttributes = {")
w(f"\t\t\t\t\t{ids['app_target']} = {{ CreatedOnToolsVersion = 16.0; }};")
w(f"\t\t\t\t\t{ids['test_target']} = {{ CreatedOnToolsVersion = 16.0; TestTargetID = {ids['app_target']}; }};")
w("\t\t\t\t};")
w("\t\t\t};")
w(f"\t\t\tbuildConfigurationList = {ids['project_configs']} /* Build configuration list for PBXProject \"TCount\" */;")
w('\t\t\tcompatibilityVersion = "Xcode 14.0";')
w("\t\t\tdevelopmentRegion = en;")
w("\t\t\thasScannedForEncodings = 0;")
w("\t\t\tknownRegions = (en, Base);")
w(f"\t\t\tmainGroup = {ids['main_group']};")
w(f"\t\t\tproductRefGroup = {ids['products']} /* Products */;")
w('\t\t\tprojectDirPath = "";')
w('\t\t\tprojectRoot = "";')
w("\t\t\ttargets = (")
w(f"\t\t\t\t{ids['app_target']} /* TCount */,")
w(f"\t\t\t\t{ids['test_target']} /* TCountTests */,")
w("\t\t\t);")
w("\t\t};")
w("/* End PBXProject section */")
w("")
w("/* Begin PBXResourcesBuildPhase section */")
w(f"\t\t{ids['app_resources_phase']} /* Resources */ = {{")
w("\t\t\tisa = PBXResourcesBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for path in app_resources:
    w(f"\t\t\t\t{build_ids['app:' + path]} /* {Path(path).name} in Resources */,")
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w("/* End PBXResourcesBuildPhase section */")
w("")
w("/* Begin PBXSourcesBuildPhase section */")
w(f"\t\t{ids['app_sources_phase']} /* Sources */ = {{")
w("\t\t\tisa = PBXSourcesBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for path in core_sources + app_sources + metal_sources:
    w(f"\t\t\t\t{build_ids['app:' + path]} /* {Path(path).name} in Sources */,")
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w(f"\t\t{ids['test_sources_phase']} /* Sources */ = {{")
w("\t\t\tisa = PBXSourcesBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for path in test_compile:
    w(f"\t\t\t\t{build_ids['test:' + path]} /* {Path(path).name} in Sources */,")
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w("/* End PBXSourcesBuildPhase section */")
w("")
w("/* Begin PBXTargetDependency section */")
w(
    f"\t\t{ids['app_dep_for_test']} /* PBXTargetDependency */ = {{isa = PBXTargetDependency; "
    f"target = {ids['app_target']} /* TCount */; targetProxy = {ids['app_proxy_test']} /* PBXContainerItemProxy */; }};"
)
w("/* End PBXTargetDependency section */")
w("")

project_common = """
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				COPY_PHASE_STRIP = NO;
				DEBUG_INFORMATION_FORMAT = dwarf;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_C_LANGUAGE_STANDARD = gnu17;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MARKETING_VERSION = 1.0.0;
				CURRENT_PROJECT_VERSION = 1;
				SDKROOT = iphoneos;
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = 1;
"""

w("/* Begin XCBuildConfiguration section */")
w(
    f"\t\t{ids['project_debug']} /* Debug */ = {{isa = XCBuildConfiguration; buildSettings = {{{project_common}"
    "\t\t\t\tENABLE_TESTABILITY = YES;\n"
    "\t\t\t\tMTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;\n"
    "\t\t\t\tONLY_ACTIVE_ARCH = YES;\n"
    "\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;\n"
    '\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";\n'
    "\t\t\t}; name = Debug; };"
)
w(
    f"\t\t{ids['project_release']} /* Release */ = {{isa = XCBuildConfiguration; buildSettings = {{{project_common}"
    "\t\t\t\tMTL_ENABLE_DEBUG_INFO = NO;\n"
    "\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;\n"
    "\t\t\t}; name = Release; };"
)

app_settings = """
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = TCount/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks";
				MARKETING_VERSION = 1.0.0;
				PRODUCT_BUNDLE_IDENTIFIER = com.phymn.TCountLiDAR;
				PRODUCT_NAME = TCount;
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = 1;
"""
w(f"\t\t{ids['app_debug']} /* Debug */ = {{isa = XCBuildConfiguration; buildSettings = {{{app_settings}\t\t\t}}; name = Debug; }};")
w(f"\t\t{ids['app_release']} /* Release */ = {{isa = XCBuildConfiguration; buildSettings = {{{app_settings}\t\t\t}}; name = Release; }};")

test_settings = """
				BUNDLE_LOADER = "$(TEST_HOST)";
				CODE_SIGN_STYLE = Automatic;
				GENERATE_INFOPLIST_FILE = YES;
				PRODUCT_BUNDLE_IDENTIFIER = com.phymn.TCountLiDARTests;
				PRODUCT_NAME = "$(TARGET_NAME)";
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = 1;
				TEST_HOST = "$(BUILT_PRODUCTS_DIR)/TCount.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/TCount";
"""
w(f"\t\t{ids['test_debug']} /* Debug */ = {{isa = XCBuildConfiguration; buildSettings = {{{test_settings}\t\t\t}}; name = Debug; }};")
w(f"\t\t{ids['test_release']} /* Release */ = {{isa = XCBuildConfiguration; buildSettings = {{{test_settings}\t\t\t}}; name = Release; }};")
w("/* End XCBuildConfiguration section */")
w("")
w("/* Begin XCConfigurationList section */")
for key, debug, release, label in [
    ("project_configs", "project_debug", "project_release", 'PBXProject "TCount"'),
    ("app_configs", "app_debug", "app_release", 'PBXNativeTarget "TCount"'),
    ("test_configs", "test_debug", "test_release", 'PBXNativeTarget "TCountTests"'),
]:
    w(f"\t\t{ids[key]} /* Build configuration list for {label} */ = {{")
    w("\t\t\tisa = XCConfigurationList;")
    w("\t\t\tbuildConfigurations = (")
    w(f"\t\t\t\t{ids[debug]} /* Debug */,")
    w(f"\t\t\t\t{ids[release]} /* Release */,")
    w("\t\t\t);")
    w("\t\t\tdefaultConfigurationIsVisible = 0;")
    w("\t\t\tdefaultConfigurationName = Release;")
    w("\t\t};")
w("/* End XCConfigurationList section */")
w("\t};")
w(f"\trootObject = {ids['project']} /* Project object */;")
w("}")

PROJ.mkdir(exist_ok=True)
(PROJ / "project.pbxproj").write_text("\n".join(lines) + "\n")

workspace = PROJ / "project.xcworkspace"
workspace.mkdir(exist_ok=True)
(workspace / "contents.xcworkspacedata").write_text(
    """<?xml version="1.0" encoding="UTF-8"?>
<Workspace
   version = "1.0">
   <FileRef
      location = "self:">
   </FileRef>
</Workspace>
"""
)

scheme_dir = PROJ / "xcshareddata" / "xcschemes"
scheme_dir.mkdir(parents=True, exist_ok=True)
(scheme_dir / "TCount.xcscheme").write_text(
    f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ids["app_target"]}"
               BuildableName = "TCount.app"
               BlueprintName = "TCount"
               ReferencedContainer = "container:TCount.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES"
      shouldAutocreateTestPlan = "YES">
      <Testables>
         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{ids["test_target"]}"
               BuildableName = "TCountTests.xctest"
               BlueprintName = "TCountTests"
               ReferencedContainer = "container:TCount.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ids["app_target"]}"
            BuildableName = "TCount.app"
            BlueprintName = "TCount"
            ReferencedContainer = "container:TCount.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{ids["app_target"]}"
            BuildableName = "TCount.app"
            BlueprintName = "TCount"
            ReferencedContainer = "container:TCount.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
)
print(f"Wrote {PROJ / 'project.pbxproj'}")
print(
    f"Core sources: {len(core_sources)}  App sources: {len(app_sources)}  "
    f"Metal: {len(metal_sources)}  Tests: {len(test_sources)}"
)
