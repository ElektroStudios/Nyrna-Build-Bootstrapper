# Lessons and regression boundaries

## Inherited engineering safeguards

- OpenHashTab established physical MSVC/SDK inventory across stable, prerelease and incomplete Visual Studio instances, complete-instance preference, shared SDK reuse, catalog-based component selection, minimum provisioning, Microsoft Authenticode validation and explicit setup diagnostics. Nyrna adds Flutter's workload registration and generator selection requirements; validate actual CMake/MSBuild selection rather than trusting a process environment override. Do not import ATL, LLVM, WiX or unrelated architecture requirements.
- Picocrypt NG established verified archive identities and versioned caches; Diffly and SMPlayer established source/output separation and deployment safeguards. Preserve verified compatibility, ownership and publication contracts rather than copying technology-specific provisioning logic. Flutter plugin junctions may point into shared Pub caches, so cleanup must remove links without following their targets.
- The upstream `flutter_app_builder` deletes `output`, produces MSIX in addition to the desired formats and contains CI publication logic. Use the reviewed local build and packaging sequence instead. Current Flutter and the official Inno script use an architecture-qualified Windows release path, even if upstream build documentation describes an older layout.

## Observed Windows failures and corresponding safeguards

### Flutter release metadata and SDK compatibility

Historical release catalog entries lacked `dart_sdk_version`, causing a strict-mode property access failure. Catalog records have heterogeneous schemas; use strict-mode-safe access, reject incomplete or incompatible metadata and preserve authoritative archive verification. Do not invent missing versions or weaken strict mode.

A later SDK satisfied declared minimums but imposed incompatible exact SDK package pins, causing locked Pub resolution to fail. SDK selection now checks the runtime dependency pins of SDK-provided packages against the selected lockfile before reuse or download. Subsequent Windows runs selected a compatible SDK dynamically and restored locked dependencies successfully. Preserve the final enforced-lockfile restore; preflight is not a replacement for Pub's solver. Do not copy incident-specific versions into executable defaults or fixtures intended to test current upstream requirements.

Long downloads and extraction originally appeared stalled. Preserve visible catalog and cache decisions, periodic actual-byte progress, SHA-256 verification, culture-aware `N0` ZIP entry counts and final totals. Do not replace these with fabricated progress or expensive per-buffer web progress. Preserve meaningful native stderr without displaying a bare PowerShell exception type for empty diagnostic lines.

### Visual Studio setup diagnostics

Clean Windows 10 VM runs successfully installed Build Tools and the Windows SDK despite cancelled background channel/feed requests and non-applicable package messages. Setup returned zero, physical files were verified and Flutter doctor confirmed the expected instance. Those messages alone do not justify repair, another VS installation or suppression of installer diagnostics. Preserve the two-step SDK installation when no complete SDK exists and the initial selected catalog is not yet available. Actual setup failures, restart codes and missing requested components must remain actionable.

### Locked Git objects and missing manifests

Pub reported both `Could not find git ref '<commit>' (fatal: bad object <commit>)` and a missing locked package `pubspec.yaml`. The exact object and manifest existed on the original remote even though the fork branch was no longer advertised. Pub's file diagnostic can mask an unavailable Git object. The recovery protocol in [Build and deployment](build-and-deployment.md) matches the diagnostic to immutable lockfile data, verifies the canonical bare cache and origin, fetches the exact commit if absent, verifies the manifest and retains a cache-local ref before retrying. Direct fetch and clean-cache manifest recovery were confirmed on Windows, followed by successful locked dependency restoration. Refused fetches, genuine missing manifests and unrelated solver failures remain fatal. Never substitute a package or hardcode the incident's SHA, URL or package name.

### Native build invocation and project paths

Flutter rejected `--target-platform=windows-x64` for the Windows build command. Removing that unsupported argument while retaining x64 host and artifact checks allowed the native build and both distributions to complete. Consult the selected SDK's actual CLI contract before introducing switches.

A separate clean VM restored all locked dependencies but failed during Dart native-hook compilation because the Windows command shell split a spaced Dart executable path. The path contract in [Repository and contracts](repository-and-contracts.md) and [Safety and integrity](safety-and-integrity.md) prevents this late failure. Automatic drive-root relocation and overriding a configured Pub cache were explicitly rejected by the maintainer. Never reintroduce hidden relocation, path aliases, short-name conversion or source/SDK patches to work around the restriction.

### Portable Inno Setup provisioning and compiler identity

Prefer portable acquisition before system installation. A clean Windows VM downloaded and verified both official archives, then innounp extracted the compiler and support files. A metadata-based compiler precheck rejected the extracted compiler before invoking it. Inno archive-format versions and PE string resources are not authoritative release identifiers. Use the disposable compiler probe and actual engine banner specified in [Toolchain resolution](toolchain-resolution.md), compare against the selected release and report precise failures. Apply the same probe after installation.

## Observed validation and future regression work

Development testing on Windows 10 x64 included prepared environments and clean virtual machines, prerequisite provisioning, dynamic SDK selection, exact Git recovery, locked dependency restoration, source generation, successful native compilation, portable ZIP and Windows installer generation, and portable Inno Setup payload extraction. Preserve these established results as historical evidence. For subsequent changes, use the affected cases in [Testing and verification](testing-and-verification.md), record actual outcomes and distinguish compilation, packaging and runtime behavior. Previous successful runs are not a substitute for regression testing modified code.

## Windows path regression checks

Check Flutter ZIP entries against both extraction and installation paths. Shorten new Flutter archive names and Inno Setup cache directories while retaining full SHA-256 verification and support for existing caches. Keep the script, checkout, output, toolchain, Flutter SDK and Pub cache paths free of whitespace for Dart native hooks. Use a short `-BaseDir` for deeply nested SDK files. Exercise `tests/Test-Layout.ps1` at the 259/260 file and 247/248 directory boundaries. Keep staging under the selected parent and use a 12-digit random hexadecimal suffix with collision checks.

Run `tests/Test-Extraction.ps1` and reject excessive paths before writing any entry. Never retry a path violation with `Expand-Archive`.

## Compact paths and cache reuse

New cache names for Flutter, MinGit and Inno Setup downloads use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names. Run `tests/Test-Layout.ps1` for legacy cache reuse and path limits. New Flutter SDKs use `f<version>/bin` directly. Earlier SDK layouts and verified archives are still recognized. Deep entries use the Windows Unicode file APIs with the `\\?\` prefix during extraction. All SDK files are kept. PowerShell must permit Add-Type when these APIs are needed. External build tools may still impose their own limits.
