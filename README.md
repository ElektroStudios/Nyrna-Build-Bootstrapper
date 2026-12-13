![Nyrna — Tell games and apps it is nap time](./images/banner.png)

# Nyrna Build Bootstrapper

## Overview

This repository provides [`src/nyrna_build_bootstrapper.ps1`](src/nyrna_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the [Nyrna](https://github.com/Merrit/nyrna) build process for 64-bit Windows, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the application and generating portable ZIP archives and Windows installers.

You can download and run the script on its own: it automatically clones the official Nyrna `main` branch if no local source checkout is available beside it. Alternatively, place it in an existing Nyrna repository root or one of its subdirectories, or specify `-RepoDir` to build that particular checkout.

It complements the official build commands in [`BUILDING.md`](https://github.com/Merrit/nyrna/blob/main/BUILDING.md), the Windows [CI workflow](https://github.com/Merrit/nyrna/blob/main/.github/workflows/build-windows.yml), and the upstream [Inno Setup configuration](https://github.com/Merrit/nyrna/blob/main/packaging/windows/inno_setup.iss). It builds locally without invoking the upstream release publisher or Microsoft Store packaging.

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

Only Installer and Both need Inno Setup. If portable acquisition is unavailable, select the latest compatible 6.x version offered by WinGet and validate the compiler.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

## Motivation

I wanted to build Nyrna from the latest commits without having to wait for another official release or remember the environment setup and packaging commands every time.

Rather than manually setting up Flutter and Dart, resolving the Windows native toolchain and running the individual build commands, this script aims to provide a convenient, repeatable build experience while keeping generated files and previous distributions separate from the source checkout.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Build-Bootstrapper) for a similar approach to Windows build automation.

## Screenshots

<p align="center">
  <img src="./images/screenshot_01.png" width="48%" alt="01" />
  <img src="./images/screenshot_02.png" width="48%" alt="02" />
</p>

<p align="center">
  <img src="./images/screenshot_03.png" width="48%" alt="03" />
  <img src="./images/screenshot_04.png" width="48%" alt="04" />
</p>

<p align="center">
  <img src="./images/screenshot_05.png" width="48%" alt="05" />
  <img src="./images/screenshot_06.png" width="48%" alt="06" />
</p>

## Features

### Automatic source acquisition

- **Standalone mode:** Clones the official `https://github.com/Merrit/nyrna.git` repository at the `main` branch into a `nyrna` subdirectory alongside the script, preserving Git history, tags and submodules. A new clone is staged and validated before publication.
- **Existing checkout mode:** Builds the source containing the script (including a nested script location) or the checkout specified with `-RepoDir`, without automatically updating or changing its branch. Local edits and untracked source inputs are included in an isolated snapshot.
- **Explicit source updates:** Reuses the standalone checkout by default. `-UpdateSource` fetches and fast-forwards a clean official clone without resetting, discarding changes or switching branches.

### Interactive build configuration

The script checks workspace paths before target selection. Type the option number and press **Enter**. Enter **0** to exit. Confirm with **Y** or **N** followed by **Enter**. Empty or invalid input repeats the prompt.

| Target | Output |
| --- | --- |
| Portable | Portable ZIP archive containing the full release bundle. |
| Installer | Windows EXE installer using the upstream Inno Setup script. |
| Both | Portable ZIP archive and Windows installer. |
| Unpacked | Unpacked standard release directory without the portable marker. |

- Displays the configuration and requests Y/N confirmation before acquiring source or provisioning tools.
- Supports explicit `-Target`, `-AssumeYes` and `-NoPause` for automation.
- Optionally runs the upstream Flutter tests with `-RunTests`.

### Automatic dependency detection and installation

| Dependency&emsp;&emsp;&emsp;&emsp; | Resolution |
| --- | --- |
| Git | Reuses working Git or caches verified [MinGit](https://github.com/git-for-windows/git/releases) in the toolchain directory when required. |
| Flutter and Dart | Reads SDK constraints from `pubspec.yaml` and `pubspec.lock`, and the supported literal CI Flutter selector. Reuses compatible stable x64 SDKs or downloads an official versioned Flutter ZIP and checks its SHA-256. Dart is bundled with Flutter. |
| Visual Studio / MSVC | Inventories registered stable, prerelease and incomplete instances and verifies physical x64 toolchain files and Flutter-required component registration. |
| Windows SDK | Reuses a complete installed SDK, including one installed through another Visual Studio instance. If none is complete, resolves the component ID from the selected instance's catalog. |
| CMake | Uses the bundled CMake required by Flutter, with a minimum derived from upstream and the bootstrapper's toolchain-file mechanism. |
| Dart packages | Restores the locked dependencies from the selected checkout, using a reusable Pub cache and lockfile enforcement. |
| Inno Setup | Only required for Installer or Both. Reuses a cached or existing compatible Inno Setup 6 compiler. If missing, downloads the newest stable 6.x release with an official SHA-256 digest and extracts its compiler files using [innounp-2](https://github.com/jrathlev/InnoUnpacker-Windows-GUI/blob/master/innounp-2/bin/innounp-2.zip). Neither installer nor unpacker is installed. The upstream script is used unchanged. |

Application and SDK version requirements are extracted from the selected local revision. The bootstrapper does not pin today's Flutter, Dart, MSVC or Windows SDK release numbers. Supported Flutter constraints are stable numeric lower-inclusive ranges with an optional exclusive upper bound. An exact literal `flutter-version` from upstream CI or `-FlutterVersion` is honored when compatible. Unsupported declarations fail explicitly rather than silently selecting arbitrary versions.

A compatible installed SDK or versioned extracted cache is preferred to downloading a new toolchain. Compatibility includes the exact runtime package pins from all Flutter SDK packages listed in the selected `pubspec.lock`, not just minimum SDK versions. Newer Flutter releases may pin incompatible versions of packages such as the testing libraries. The bootstrapper checks existing SDK manifests locally, then compares candidate official release manifests in ascending numerical version order and downloads the first matching stable x64 SDK. The candidate version is derived at runtime; incompatible installed SDKs and caches are preserved. The final `flutter pub get --enforce-lockfile` remains authoritative for all dependency constraints, including nonliteral ranges. No package is upgraded to accommodate an SDK. New downloads come from the official Flutter Windows release catalog and are verified before extraction. Historical catalog entries without sufficient version or checksum metadata are skipped; the selected SDK must still satisfy all upstream constraints and pass verification. `-FlutterDir` selects an explicit existing SDK.

### Visual Studio and Windows SDK resolution

The Visual Studio provisioning approach is adapted from [OpenHashTab-Build-Bootstrapper](https://github.com/ElektroStudios/OpenHashTab-Build-Bootstrapper), with Flutter-specific registration and CMake checks.

- Inventories all registered supported instances, including incomplete and prerelease installations, using `vswhere`.
- Prefers an already complete, usable instance over modifying any installation, including reuse of a complete prerelease when the stable installation is incomplete. Flutter's own discovery preference is considered among complete instances.
- Verifies actual compiler, linker, C++ headers and x64 libraries. Reuses a complete Windows SDK regardless of which instance originally installed it, and searches registered instances for compatible app-local Visual C++ runtime DLLs.
- Adds only missing components. A C++ workload is requested only if Flutter's registration requirement cannot be satisfied by the selected existing instance. Recommended and optional workload component groups are not requested indiscriminately.
- Installs signed Microsoft Build Tools only when no registered Visual Studio instance exists and installation is permitted. Does not forcibly repair, upgrade or close running Visual Studio applications.
- Resolves missing Windows SDK component IDs from the selected instance's own catalog, rather than installing a hardcoded SDK or borrowing a component ID from another channel.
- Supports explicit instance selection, prerelease modification policy and a complete prohibition of VS changes. Rechecks missing files after setup and stops if requested components are still unavailable.
- Preserves installer error codes, restart requirements and setup log collection. A failed setup is not treated as a successful installation.
- Reads the selected Flutter SDK's supported VS generator mapping and discovery requirements, mirrors its instance selection, and confirms that selection with `flutter doctor -v`. Uses a private CMake toolchain file and process-scoped settings to select the desired instance, MSVC toolset and SDK. Verifies the actual generated CMake and MSBuild configuration before publication.

Flutter controls which bundled CMake executable and generator family it invokes. If it discovers a different Visual Studio major version from the selected complete instance, the script stops with an explicit diagnostic rather than installing unnecessary components into another instance or patching Flutter. Same-major instance selection is passed to CMake and must be confirmed by generated build metadata.

### Automated compilation and application deployment

- Creates a fresh, isolated copy of the selected source. Excludes `.git`, existing `build`, `output`, `.dart_tool`, plugin metadata, IDE metadata and `windows/flutter/ephemeral` from the snapshot. No Flutter or Inno Setup build is performed directly inside the original checkout.
- Restores packages with `flutter pub get --enforce-lockfile`, generates Dart code with `build_runner`, generates localizations and compiles the x64 Windows release using `flutter build windows --release --no-pub`. Flutter selects the native host architecture; the bootstrapper requires an x64 host and verifies the resulting x64 binaries.
- If Pub reports an exact locked Git commit missing or cannot read its locked package manifest, matches the diagnostic to the lockfile, checks the original canonical cache, fetches the exact commit only if missing, verifies its identity and package manifest, retains a local ref and retries the locked restore once per origin and commit. The fallback reads `pubspec.lock` dynamically, never substitutes dependencies or rewrites manifests, and is disabled by `-NoInstall`. If the remote no longer serves the exact commit, the build fails with an explicit upstream dependency diagnostic.
- Validates both dependency manifest hashes before publication, checks the generated Visual Studio/compiler/SDK selection and verifies required x64 executable and DLL headers, data files and assets.
- Includes the upstream application's README, license and attribution files when present, as well as compatible app-local Visual C++ runtime DLLs.
- Generates the portable ZIP with the upstream `PORTABLE` marker beside `nyrna.exe`. The standard unpacked and installer bundles do not receive that marker. The installer uses the upstream `.iss` file with local version and output-path arguments, preserving its install identity and scope.
- In standalone mode or with `-DistDir`, publishes a new timestamped directory only after checking the expected artifacts and recording source revision, dependency hashes, toolchain details and SHA-256 output fingerprints in `build-info.txt`.

### Download progress

The script prefers `curl.exe` for the Flutter SDK, Microsoft Build Tools, Inno Setup and innounp-2. Its progress meter shows transfer speed and, when the total size is known, an estimated time remaining. If curl is unavailable, the script tries foreground BITS and then `Invoke-WebRequest` with its progress display disabled locally. A curl error is reported without restarting the transfer through another tool.

Flutter downloads still reject redirects and require the published SHA-256. Build Tools, Inno Setup and innounp-2 retain their respective signature, SHA-256 and Git blob checks.

### Reliability and minimal side effects

- Shows SDK selection, download byte counts and percentage when available, SHA-256 verification, ZIP validation/extraction progress with culture-aware thousands separators, SDK probing and publication. Reuses versioned Flutter SDKs, verified download archives and the Pub cache under `nyrna-toolchain/` by default. Honors an existing whitespace-free process `PUB_CACHE` outside source/output directories; rejects an explicitly configured incompatible path instead of overriding it. Uses its own cache only when `PUB_CACHE` is unset. The build snapshot itself is fresh on every run.
- Keeps generated source code, Flutter build files, plugin links and packaging intermediates outside the original source checkout. Cleans operation-owned staging directories without following junctions or symbolic links into external caches. Does not remove previous distributions.
- Uses exclusive per-source and per-toolchain locks, separate source/cache/output paths and unique staging locations. Refuses unsafe reparse-point paths and overlapping roots. The original source is not locked against unrelated editors or Git processes; avoid concurrent modifications during the snapshot.
- Restores process-scoped environment variables, TLS settings and console encoding on exit. Package installation and normal Flutter cache initialization may modify user or system tool installations; no global PATH is deliberately rewritten by the bootstrapper.
- Supports `-NoInstall` to stop Git, Flutter, Visual Studio, Inno Setup and Pub package provisioning. Uses an offline, enforced-lockfile Pub restore in this mode. Flutter may still initialize its tool/engine cache or download platform artifacts, so this is not a network sandbox or an offline guarantee.
- No MSIX, Microsoft Store credentials, signing service, GitHub release publishing, Android toolchain, Qt, MinGW, LLVM, WiX, Java or separate Dart SDK provisioning is required by this workflow.

### Optional command-line parameters

| Parameter&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp;&emsp; | Description |
| --- | --- |
| `-RepoDir <path>` | Build an existing Nyrna checkout as-is. |
| `-DistDir <path>` | External timestamped output parent. Standalone default is `nyrna-build` beside the source. Existing checkout default is `output/` inside the source. |
| `-BaseDir <path>` | Reusable toolchain/cache directory. Defaults to `nyrna-toolchain` beside the source. Paths must be whitespace-free; no automatic relocation. |
| `-FlutterDir <path>` | Select an existing compatible, whitespace-free Flutter SDK root. |
| `-FlutterVersion <version>` | Require an exact stable Flutter version compatible with upstream. |
| `-VisualStudioPath <path>` | Select a supported registered Visual Studio instance explicitly. |
| `-AllowPrerelease` | Permit modifying a prerelease instance when necessary. A complete prerelease can already be reused without modification. |
| `-NoVisualStudioChanges` | Prevent Visual Studio installation or modification. |
| `-Target <name>` | Portable, Installer, Both or Unpacked. Omit for interactive selection. |
| `-UpdateSource` | Fast-forward the clean official standalone checkout only. |
| `-NoInstall` | Disable missing prerequisite provisioning; use an offline Pub restore. Not an offline guarantee. |
| `-RunTests` | Execute upstream Flutter tests before compilation. |
| `-AssumeYes` | Skip confirmation; requires `-Target`. |
| `-NoPause` | Skip the final pause. |

## Requirements

- 64-bit Windows 10 version 1809 or newer, or Windows 11, on x64, with Windows PowerShell 5.1. The selected Flutter SDK and Visual Studio release must also support the host OS.
- Visual Studio 2022 or newer supported by the selected Flutter SDK, with the required registered desktop C++ components. CMake 3.21 or newer is required by the bootstrapper's isolated toolchain configuration; the selected upstream minimum may be higher.
- Writable local source and distribution directories, with a separate toolchain cache. Short paths are recommended. The script directory, source, distribution, toolchain, explicit Flutter SDK and configured Pub cache paths must be whitespace-free. Paths containing command-shell metacharacters, reparse points or UNC roots are not supported.
- Internet access for the initial source checkout, missing prerequisites and uncached packages/engine artifacts. Visual Studio installation or modification requires elevation; reuse of an already complete installation does not inherently require it.
- Sufficient free disk space for the Flutter SDK, Dart package cache, source snapshot and compiled artifacts.

Git and Visual Studio do not need to be installed beforehand. Flutter and missing Inno Setup compiler files are acquired in the selected toolchain cache; WinGet is a last resort for Inno Setup 6. No separate installation of PowerShell 7 or Dart is required. Flutter Windows desktop support must be enabled; it is enabled by default in current Flutter releases. If manually disabled in an existing SDK, enable it explicitly with `flutter config --enable-windows-desktop` before retrying.

## Usage

### Windows output folders

Each new run under `-build` uses local time, for example `2026∕12∕13 00∶59∶43`. The division slash (U+2215) and ratio sign (U+2236) are part of a single folder name. If that name already exists, the next run uses `2026∕12∕13 00∶59∶43 (2)`. Earlier builds stay intact.

Inside a Nyrna checkout, packages still go to `output/`. Reports and backups use the same date format under `nyrna-build/`.

### Portable dependencies

The first MinGit download uses the latest stable x64 ZIP and verifies its SHA-256 using the official GitHub release or Scoop Main metadata. Later runs use the local executable without a release lookup. `-NoInstall` allows existing tools only. Portable acquisition does not require WinGet.

### Windows path length

New cache names for Flutter, MinGit and Inno Setup downloads use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names.

If the default toolchain path contains parentheses, the interactive confirmation offers a separate physical workspace under `%LOCALAPPDATA%\Nyrna\<16 hex digits>`. The suffix is derived from the toolchain path. Accepting places the managed Flutter SDK, default Pub cache and temporary source snapshot there. The SDK and packages persist for reuse. The original source, Git, Inno Setup, ZIP downloads and distribution stay in place. The first run may need another SDK extraction and package downloads. Existing SDKs are left untouched. No drive mappings or links are created.

For unattended builds, or if the suggested path contains whitespace or parentheses, select a safe `-BaseDir`. Explicit `-FlutterDir` and configured `PUB_CACHE` paths must also be free of whitespace and parentheses. The bootstrapper skips incompatible SDK paths during discovery.

New Flutter SDKs use `f<version>/bin` directly. Earlier SDK layouts and verified archives are still recognized. Deep entries use the Windows Unicode file APIs with the `\\?\` prefix during extraction. All SDK files are kept. PowerShell must permit Add-Type when these APIs are needed. External build tools may still impose their own limits.

Keep the script, checkout, output, toolchain, Flutter SDK and Pub cache paths free of whitespace for Dart native hooks. Use a short `-BaseDir` for deeply nested SDK files. Temporary folders use compact identifiers. Keep ordinary build paths below 260 characters for files and 248 for directories. External tools can create additional files.

### Checkout packages and ZIP extraction

Existing checkouts receive validated packages in `output/`. The build runs in an isolated snapshot that excludes previous packages.

Standalone builds and explicit `-DistDir` overrides keep their timestamped directories. In an existing checkout, the script stages packages outside the source and stores `build-info.txt` and any displaced artifacts in the sibling `nyrna-build/2026∕12∕13 00∶59∶43/` directory. Backups are under `previous/`. The configuration shows the history root. Failed publication attempts to restore the previous files. Older reports and backups are left untouched.

Flutter and innounp ZIP extraction shows grouped entry counts and refreshes at most twice per second, plus completion. Recoverable errors trigger one `Expand-Archive` retry in an empty staging directory.

### Option 1 — Run the standalone script (recommended)

**Full repository** — Clone or extract this repository to a writable path without spaces, such as `C:\Nyrna-Build-Bootstrapper`. Open a 64-bit Windows PowerShell console in the repository root and run

```powershell
powershell.exe -NoProfile -File ".\src\nyrna_build_bootstrapper.ps1"
```

**Single file** — Download [`nyrna_build_bootstrapper.ps1`](https://raw.githubusercontent.com/ElektroStudios/Nyrna-Build-Bootstrapper/main/src/nyrna_build_bootstrapper.ps1) and run this command from the folder containing the file

```powershell
powershell.exe -NoProfile -File ".\nyrna_build_bootstrapper.ps1"
```

The examples below use the repository layout. For a separate download, omit `src\` from the script path. In standalone mode the script uses its own directory as the base for default paths, regardless of the current working directory. In a full clone or ZIP this is `src/`.

If Windows blocks a downloaded script, review its contents and use `Unblock-File` on that file if appropriate. Run an administrator console if Visual Studio needs to be installed or modified.

Select the desired target, review the configuration and select Y to proceed. The resulting directory structure will be similar to:

```text
Nyrna-Build-Bootstrapper/src/
├── nyrna_build_bootstrapper.ps1
├── nyrna/
│   ├── .git/
│   ├── pubspec.yaml
│   ├── pubspec.lock
│   └── windows/
├── nyrna-toolchain/
│   ├── downloads/
│   ├── f<version>/ (new downloads)
│   ├── inno-setup-<version>-<sha256-prefix>/ (if extracted)
│   └── pub-cache/
└── nyrna-build/
    └── 2026∕12∕13 00∶59∶43/
        ├── Nyrna-Windows-Portable.zip
        ├── Nyrna-Windows-Installer.exe
        └── build-info.txt
```

### Paths containing spaces

Some Dart native hooks launch the Dart executable through the Windows command shell; an unquoted executable path containing spaces can fail even though PowerShell itself passes arguments correctly. To prevent a late failure, the bootstrapper rejects whitespace in its own directory, the resolved source, toolchain and distribution directories, explicit Flutter SDK paths (including `FLUTTER_ROOT` when used), and configured `PUB_CACHE` before provisioning. Discovered Flutter SDK candidates containing whitespace are reported and skipped. Normal system program locations (such as Visual Studio and Git under `Program Files`) are not subject to this project-path restriction.

Standalone defaults keep the cache and distribution beside the source. **No automatic relocation, drive-root fallback, cache override, move, deletion, junction, drive alias or short-name conversion is performed.** Choose a whitespace-free location yourself before retrying. Existing caches and unrelated directories remain untouched.

### Portable Inno Setup compiler

Installer/Both only: the bootstrapper first checks its cached Inno Setup 6 compiler, then an existing compatible compiler on the machine. If neither exists, it selects a stable 6.x compiler installer dynamically from the [official release catalog](https://github.com/jrsoftware/issrc/releases), checks its SHA-256 digest, and downloads the official `innounp-2.zip` from the linked author repository after resolving and verifying its Git blob identity. It extracts the `{app}` payload into a private staging directory without executing the installer, checks the compiler and support files and performs a disposable test compile with a small payload. The actual `Compiler engine version:` banner must match the selected release (not the installer archive format or executable version-resource strings). Cached and existing compilers also undergo the probe; missing or invalid files and compiler failures have explicit diagnostics. Only a validated compiler is published in the selected toolchain cache. Future runs reuse it. The portable path does not run the installer. The unpacker stays portable. `-NoInstall` prevents acquiring missing compiler files. The compiler is selected within the supported stable 6.x family without fixing an exact tool version. Only availability errors permit installation. Reject invalid metadata or compiler output.

Temporary snapshots and staging directories are normally removed after the build. Lock files may remain in the cache and the per-user bootstrapper lock directory; they are not indicators that a process is still running.

### Build a newer revision later

```powershell
.\src\nyrna_build_bootstrapper.ps1 -UpdateSource
```

This update is fast-forward-only and requires a clean checkout on the official `main` branch. Divergent history and local changes are not discarded.

### Option 2 — Build an existing Nyrna checkout

Place the script in the root of your existing Nyrna checkout or an appropriate subdirectory, or specify the source path explicitly:

```powershell
.\src\nyrna_build_bootstrapper.ps1 -RepoDir 'D:\Projects\nyrna'
```

The original source is not cloned, fetched, pulled or switched. Build intermediates remain in the temporary snapshot. Only validated packages are published to the checkout output directory. Existing local changes are included, except for excluded generated directories and Git metadata.

### Unattended build

```powershell
.\src\nyrna_build_bootstrapper.ps1 -Target Both -AssumeYes -NoPause
```

### Use an existing toolchain without modifying Visual Studio

```powershell
.\src\nyrna_build_bootstrapper.ps1 -Target Portable -NoVisualStudioChanges
```

To select a particular instance, use its actual registered installation path:

```powershell
.\src\nyrna_build_bootstrapper.ps1 -Target Portable -VisualStudioPath 'C:\Program Files\Microsoft Visual Studio\2022\Professional'
```

### Build with existing dependencies and run tests

```powershell
.\src\nyrna_build_bootstrapper.ps1 -Target Unpacked -NoInstall -RunTests -AssumeYes -NoPause
```

This requires initialized compatible tools and all locked Dart packages in the selected Pub cache. Flutter engine initialization can still require network access.

## AI Agent Support

This repository includes project-specific instructions and skills for AI-assisted development, code review, maintenance, documentation and testing.

- [`AGENTS.md`](AGENTS.md): shared engineering instructions and mandatory project skill for Codex and compatible agents.
- [`CLAUDE.md`](CLAUDE.md): Claude Code entry point for the same shared instructions.
- [`.agents/skills/nyrna-build-bootstrapper/`](.agents/skills/nyrna-build-bootstrapper/): project skill and technical references for Codex and compatible agents.
- [`.claude/skills/nyrna-build-bootstrapper/`](.claude/skills/nyrna-build-bootstrapper/): synchronized equivalent skill for Claude Code.

The guidance covers Windows PowerShell compatibility, source acquisition, dynamic Flutter and Dart SDK resolution, Visual Studio multi-instance discovery and selective component provisioning, Windows SDK selection, locked dependency restoration, Git dependency recovery, portable Inno Setup provisioning, cache and download integrity, isolated compilation, application deployment, distribution packaging, regression verification, and release preparation.

Future toolchain design requirements are distinguished from implemented features. Both skill copies must be kept synchronized.

These files are for contributors and AI agents only. They are not required to run the standalone build script and do not introduce additional runtime dependencies.

## Testing & Known Limitations

- **Visual Studio setup diagnostics:** The native installer may report cancelled background channel/feed requests and non-applicable packages during a successful setup. The bootstrapper preserves those logs, checks the installer exit code, then validates actual compiler/SDK files and Flutter discovery; an exit code of zero alone is not sufficient.

- **Validation:** Tested on Windows 10 x64, including clean virtual machines and environments with existing build tools. Development testing covered automatic prerequisite acquisition, Visual Studio and Windows SDK provisioning, dynamic Flutter SDK selection, locked Pub restoration, exact Git dependency recovery, source generation, native compilation, generation of portable ZIP and Windows installer distributions, and portable Inno Setup extraction. The included isolated regression script can be run with Windows PowerShell 5.1 without downloads or installations:

  ```powershell
  powershell.exe -NoProfile -File .\tests\Test-Bootstrapper.ps1
  ```

- **Architecture:** Targets Windows x64 only. Linux, macOS, x86, ARM64 and MSIX packaging are outside the current scope.
- **Upstream changes:** The current literal SDK ranges, workflow selector, Flutter VS discovery shape, x64 build layout and official Inno Setup source layout are supported. Other declarations or incompatible future layouts need review. The build stops instead of silently overriding them.
- **Flutter versions:** The lockfile provides minimum SDK constraints, not an exact reproducible Flutter pin. SDK version ranges alone are insufficient to establish compatibility; the bootstrapper also checks SDK package pins before downloading or reusing an SDK. These checks are a preflight rather than a complete Pub dependency solver. Even matching versions can still change compiler behavior. Use `-FlutterVersion` for an exact stable SDK selection when the upstream requirements permit it.
- **Native toolchain:** Flutter has its own VS discovery order. Cross-major instance disagreement is rejected, and same-major override is verified against the actual CMake/MSBuild outputs. Existing toolchains may have been partially modified or damaged; the script never forces a repair or installs a second instance to bypass an existing registered installation.
- **Git dependency availability:** A missing pinned Git object may result from an upstream fork branch being removed. Recovery depends on the original remote still allowing the exact commit to be fetched. The fallback retains a local ref in Pub’s verified bare cache and does not change remote refs, source branches, or dependency versions. Pub’s cache layout and missing-object or missing-file diagnostic must match the supported format. An absent manifest in the recovered commit or a repeated resolver failure stops the build; the bootstrapper never substitutes a package.
- **Dependency integrity:** New Flutter archives are verified against the official HTTPS catalog's SHA-256 values. Existing installed tools and caches are trusted and compatibility-checked, not fully rehashed. Pub lockfile enforcement is not a full security audit of dependencies.
- **Native library:** Upstream includes the precompiled `assets/lib/windows/NativeLibrary.dll`; this workflow copies the asset as upstream specifies and does not rebuild it independently. The resulting application is a complete multi-file Flutter distribution, not a standalone executable.
- **Source snapshots:** Reparse points in copied source inputs are rejected. Generated directories are omitted even if a developer placed custom files in them. A snapshot is not an atomic filesystem transaction; keep the original checkout unchanged during acquisition. Relative local dependencies outside the source snapshot are not part of the current upstream layout and are unsupported.
- **Redistribution:** The bootstrapper produces unsigned local builds, not official signed releases. Runtime DLLs are taken from the Visual Studio redistributable directories; applicable Microsoft and upstream redistribution terms must be respected.
- **Visual Studio setup without PowerShell x86**. When Windows PowerShell x86 is missing, the bootstrapper checks the required Visual C++ redistributables before an authorized Visual Studio installation or modification. It reads the selected instance's catalog. For a new installation, the signed Build Tools bootstrapper downloads a temporary runtime layout for its channel. This can transfer files even when the installed versions are sufficient. The selected components determine the runtime architectures. The x64 package can require x86 as a dependency. Each installed version is checked separately. Only missing or older runtimes are installed system-wide, using the Visual Studio cache or a verified Microsoft download. The script checks SHA-256, Microsoft Authenticode and the installed version. Both `-NoInstall` and `-NoVisualStudioChanges` disable this workaround. Other missing Windows components can still prevent setup. This is independent of the app-local runtime DLLs bundled with Nyrna.
- **Windows support:** Stripped-down Windows or Windows Server Core installations may not provide desktop components or Flutter tooling. Package installation can require network access, sufficient permissions and restart. `-NoInstall` is not a network sandbox.

Further testing and contributions are welcome.

## Disclaimer

This is an independent community tool created to provide an optional, convenient way to build Nyrna locally. It is not officially affiliated with, endorsed by, or maintained by the Nyrna project. Nyrna and its third-party dependencies remain the property of their respective authors and are subject to their own licenses.

The script is provided as-is. Review it and the source revision before running it: upstream Flutter build scripts, native build rules, Dart dependencies and code generators execute code on your system. Any redistribution of compiled Nyrna binaries must comply with the applicable upstream and third-party license terms.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.

The Nyrna banner (`images/banner.png`) contains branding associated with the [Nyrna project](https://github.com/Merrit/nyrna). The original artwork and branding may be subject to separate copyright and trademark rights. The MIT license of this repository does not extend to third-party artwork or branding; any applicable rights remain with their respective holders.
