![Nyrna — Tell games and apps it is nap time](./images/banner.png)

# Nyrna Build Bootstrapper

## Overview

This repository provides [`src/nyrna_build_bootstrapper.ps1`](src/nyrna_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the [Nyrna](https://github.com/Merrit/nyrna) build process for 64-bit Windows, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the application and generating portable ZIP archives and Windows installers.

## Motivation

I wanted to build Nyrna from the latest commits without having to wait for another official release or remember the environment setup and packaging commands every time.

Rather than manually setting up Flutter and Dart, resolving the Windows native toolchain and running the individual build commands, this script aims to provide a convenient, repeatable build experience while keeping generated files and previous distributions separate from the source checkout.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Bootstrapper&type=public&sort=name) for a similar approach to Windows build automation.

## Screenshots

_These screenshots may show an earlier version of the script._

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

## Build targets

| # | Target | Output |
|---|---|---|
| 1 | `Portable` | `Nyrna-Windows-Portable.zip` with the `PORTABLE` marker |
| 2 | `Installer` | `Nyrna-Windows-Installer.exe` |
| 3 | `Both` | Portable ZIP and installer |
| 4 | `Unpacked` | `Nyrna/` without the portable marker |

Choose **Portable** to keep settings with the application. **Unpacked** gives you the standard release directory without running an installer.

## Requirements

- **System:** Windows 10 version 1809+ or Windows 11 (x64) with 64-bit Windows PowerShell 5.1.
- **Workspace:** A short, writable local directory path **without spaces** for the script, checkout, tools and output.
- **Network:** Internet access for the first build and any uncached dependencies.
- **Permissions:** Administrator privileges for installing or modifying Visual Studio components.

## Automatic setup

**You do not need to install Visual Studio beforehand.** The script checks for Visual Studio 2022 or newer and adds any missing C++ tools and Windows SDK components. If Visual Studio is absent, it installs Visual Studio Build Tools automatically.

The script checks for CMake 3.21 or newer, selects a Flutter SDK with a compatible Dart version and restores the locked packages. It prepares Inno Setup only for builds that include an installer.

If 32-bit PowerShell is missing, the script checks the x86 and x64 Visual C++ runtimes before Visual Studio setup and updates missing or outdated runtimes system-wide.

The script reuses compatible tools and cached downloads. It can install WinGet automatically if a package needs it.

## Usage

### Run the standalone script

Save [nyrna_build_bootstrapper.ps1](https://raw.githubusercontent.com/ElektroStudios/Nyrna-Build-Bootstrapper/main/src/nyrna_build_bootstrapper.ps1) in a writable folder, review it and open PowerShell there. If you cloned this repository, open PowerShell in `src/`.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\nyrna_build_bootstrapper.ps1"
```

Type a menu number and press **Enter**. Review the configuration, then enter **Y** to start or **N** to cancel. Choose **0** to exit the menu.

The script uses the official `main` branch by default. To test a local revision, pass its checkout root with `-RepoDir`. The build runs on a snapshot, so Flutter's generated project files stay outside the original source tree.

| Folder beside the standalone script | Contents |
| --- | --- |
| `nyrna/` | Reusable source checkout |
| `nyrna-toolchain/` | Build tools and cached downloads |
| `nyrna-build/` | A new dated folder for each successful build |

In an existing checkout, packages go to `output/`. Reports and backups stay in `nyrna-build/`.

If the default toolchain path contains parentheses, the script can offer a separate Dart workspace under `%LOCALAPPDATA%`. For unattended builds, choose a toolchain path without spaces or parentheses, as in the last example below.

### Examples

Run these commands from the folder containing the script.

```powershell
# Build the portable ZIP without modifying Visual Studio
.\nyrna_build_bootstrapper.ps1 -Target Portable -NoVisualStudioChanges

# Test a local checkout and produce an unpacked release
.\nyrna_build_bootstrapper.ps1 -RepoDir 'D:\Projects\nyrna' -Target Unpacked -RunTests

# Package both formats using a dedicated toolchain directory
.\nyrna_build_bootstrapper.ps1 -Target Both -BaseDir 'D:\BuildTools\Nyrna'
```

## Command-line options

| Parameter | Description |
| --- | --- |
| `-Target <name>` | Select `Portable`, `Installer`, `Both`, `Unpacked`. Omit for the menu. |
| `-RepoDir <path>` | Build an existing source checkout. |
| `-BaseDir <path>` | Choose a separate toolchain cache. |
| `-DistDir <path>` | Publish to dated folders under an external directory. |
| `-FlutterDir <path>` | Use an existing Flutter SDK. |
| `-FlutterVersion <version>` | Require an exact compatible stable Flutter release. |
| `-RunTests` | Run Flutter tests before compilation. |
| `-VisualStudioPath <path>` | Select a registered Visual Studio instance. |
| `-NoVisualStudioChanges` | Prevent Visual Studio installation or modification. |
| `-AllowPrerelease` | Allow changes to a prerelease instance. |
| `-UpdateSource` | Update the managed source by fast-forward only. Local changes block the update. |
| `-NoInstall` | Disable automatic installation of missing prerequisites, including WinGet. |
| `-AssumeYes` | Skip the main confirmation with an explicit `-Target`. |
| `-NoPause` | Skip the final Enter prompt. |

## Known Limitations

- **Source snapshots:** The source snapshot excludes dependencies outside the checkout and rejects symbolic links and junctions.
- **Native library:** The build uses the precompiled `NativeLibrary.dll` supplied by Nyrna. It does not rebuild that library from source.

## AI Agent Support

Contributors can use [AGENTS.md](AGENTS.md) or [CLAUDE.md](CLAUDE.md) for project guidance and [tests/](tests/) for regression checks. These files are optional when running the standalone script.

## Disclaimer

**The script is provided as-is. Use it at your own risk.** Review the source and dependencies before building. Flutter code generators and native build scripts execute code on your computer.

This independent community project is unaffiliated with the upstream developers. Redistribution of compiled binaries is subject to the applicable upstream and third-party licenses.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.

The Nyrna banner (`images/banner.png`) contains branding associated with the [Nyrna project](https://github.com/Merrit/nyrna). The original artwork and branding may be subject to separate copyright and trademark rights. The MIT license of this repository does not extend to third-party artwork or branding; any applicable rights remain with their respective holders.
