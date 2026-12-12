# Repository and contracts

## Scope and actual baseline

The repository owns `src/nyrna_build_bootstrapper.ps1`, not the upstream Nyrna application. It automates source acquisition, prerequisite provisioning, Dart/Flutter compilation for Windows, and portable/installer/unpacked deployment. The script is a self-contained distributable file. Agent instructions and the test harness are not required at runtime. Use English throughout.

- Repository: https://github.com/ElektroStudios/Nyrna-Build-Bootstrapper
- Upstream: https://github.com/Merrit/nyrna.git, branch `main` for managed standalone acquisition.
- Related precedents: OpenHashTab-Build-Bootstrapper (VS setup), Diffly-Build-Bootstrapper (source/cache/output workflow), Picocrypt-NG-Build-Bootstrapper (verified versioned SDK acquisition), SMPlayer-Build-Bootstrapper (isolated deployment).
- Supported host: conventional x64 Windows 10/11 with 64-bit Windows PowerShell 5.1; Windows 10 1809 is the script floor, not a guarantee of support by every future upstream SDK. No ARM64 host, x86 target, Linux, macOS or MSIX pipeline in the current scope.
- The current upstream is Flutter/Dart with a native C++ Windows runner. `assets/lib/windows/NativeLibrary.dll` is shipped precompiled upstream and is not independently rebuilt here.

## Inputs, outputs and flags

Source resolution is based on explicit `-RepoDir`, then a valid enclosing source root from `$PSScriptRoot`, then a managed `nyrna` child beside the script. Never implicitly select the caller's working directory. Standalone origin/branch checks apply only to managed standalone mode. Explicit or in-tree sources are built as-is, including local modifications, without branch switching or automatic updates. A private snapshot omits known generated paths and VCS metadata; do not compile inside the original source.

Menu: 1 Portable, 2 Installer, 3 Both, 4 Unpacked, 0 Exit. No implicit default. Confirmation precedes source acquisition and provisioning. Unattended operation requires explicit `-Target` and `-AssumeYes`; `-NoPause` suppresses only the final pause. Cancellation exits successfully without provisioning. Failed native commands exit nonzero. The external distribution directory is `<version>-<target>-<timestamp>` under `-DistDir` (default `nyrna-build` beside source). `-BaseDir` defaults to sibling `nyrna-toolchain` without any fallback. Reject whitespace in the script directory, source, cache, distribution, explicitly selected SDK and configured Pub cache before provisioning. Keep all roots disjoint except for the checkout output directory. A fresh validated output must not overwrite an earlier distribution.

- Portable: `Nyrna-Windows-Portable.zip`, complete Flutter bundle with `PORTABLE` marker.
- Installer: `Nyrna-Windows-Installer.exe`, produced by the selected upstream Inno Setup script; no portable marker.
- Both: both artifacts, one compilation; neither can silently fail.
- Unpacked: `Nyrna/` directory, standard bundle without portable marker.
- `build-info.txt`: local revision (or unknown for archives), dirty state, toolchain details, manifest hashes and file fingerprints. Local absolute paths may be private; review before sharing.

`-FlutterDir` selects an explicit SDK root; `-FlutterVersion` specifies a compatible stable exact version, not a replacement for upstream constraints. `-VisualStudioPath` selects one registered supported instance and authorizes prerelease changes to that instance when other flags permit them. `-AllowPrerelease` allows modification when necessary; reuse of a complete prerelease does not require the flag. `-NoVisualStudioChanges` forbids VS install/modify. `-NoInstall` forbids prerequisite provisioning and uses offline Pub restore; it is not a network sandbox. Source clone/update with existing Git and Flutter's own engine initialization may still use the network. `-RunTests` runs upstream tests before compilation. `-UpdateSource` is standalone-only and fast-forward-only.

## Dependency scope

Actual pipeline: Git, WinGet if needed, compatible stable Flutter with its bundled Dart, registered MSVC and bundled CMake, complete Windows SDK, app-local VC runtime, locked Pub packages and Inno Setup only for Installer/Both. No Android SDK, Java, Qt, GCC/MinGW, WinLibs, LLVM, WiX, .NET SDK, UPX or Python provisioning unless a future upstream change explicitly establishes a new requirement. Do not import unrelated dependencies from sibling bootstrappers. The selected local revision defines applicable pins.

## Output, dependencies and verification

Publish validated packages to output in existing checkouts. Continue building from an isolated snapshot that excludes previous packages.

Standalone builds and explicit `-DistDir` overrides keep their timestamped directories. In an existing checkout, the script stages packages outside the source and stores `build-info.txt` and any displaced artifacts in the sibling `nyrna-build/checkout-<run>/` directory. Backups are under `previous/`. The configuration shows the history root. Failed publication attempts to restore the previous files. Older reports and backups are left untouched.

Extract Flutter and innounp ZIP files with throttled progress and grouped entry counts. Retry eligible extraction failures with Expand-Archive in a clean stage.

Use regional grouping for displayed counts and sizes. Keep versions, checksums, identifiers and machine inputs literal. Run the offline scripts in `tests/` individually with `-NoProfile` (`Test-Bootstrapper.ps1`, `Test-Downloads.ps1`, `Test-Extraction.ps1`, `Test-Menu.ps1`, `Test-Output.ps1`).

## Git working tree

Keep bootstrapper reports, backups and private packaging stages outside the upstream checkout. Never edit upstream Git ignore rules, index or tracked files to hide generated artifacts. Compare Git status before and after a repeated build, including untracked files. Preserve pre-existing changes and recovery files. Keep validated Nyrna packages under output and build from an isolated snapshot. Save reports and displaced artifacts in the sibling nyrna-build directory. Verify Git status, collisions and rollback in an isolated checkout. Run `tests/Test-GitStatus.ps1` with Git available.

## Repository layout

Keep `src/nyrna_build_bootstrapper.ps1` self-contained and keep `tests/` at the repository root. Update README links, test paths and `.sonarcloud.properties` together. Run `tests/Test-Layout.ps1` after layout changes. Anchor standalone paths to the script directory even inside `src/`. Never use the presence of tests or a README to select the parent directory. Preserve explicit overrides and upstream checkout behavior. Preserve the release asset filename.
