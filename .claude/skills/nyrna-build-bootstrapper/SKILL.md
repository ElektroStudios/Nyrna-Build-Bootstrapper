---
name: nyrna-build-bootstrapper
description: Maintain and review the standalone Nyrna Windows PowerShell 5.1 build bootstrapper, including dynamic Flutter and Dart SDK requirements, verified SDK provisioning, Git source acquisition, Visual Studio multi-instance MSVC/CMake/SDK discovery, isolated source snapshots, locked Pub restores, portable ZIP and Inno Setup packaging, regression testing, documentation and releases.
---
# Nyrna Build Bootstrapper engineering protocol

Use this skill for every repository task. Read the mandatory references in full before editing and consult every relevant task reference. The current source and explicit user requirements override stale descriptive baseline details; proposed enhancements are not implemented features.

## Mandatory references (all tasks)

- [Repository and contracts](references/repository-and-contracts.md): scope, build targets, inputs and outputs.
- [Coding standards](references/coding-standards.md): Windows PowerShell 5.1, defensive programming and process semantics.
- [Safety and integrity](references/safety-and-integrity.md): filesystem ownership, trust and process isolation.

## Task-specific references

- [Source acquisition](references/source-acquisition.md): standalone cloning, checkout detection, isolated snapshots and update policy.
- [Toolchain resolution](references/toolchain-resolution.md): dynamic Flutter/Dart constraints, verified SDK caches and Visual Studio selection.
- [Build and deployment](references/build-and-deployment.md): locked packages, generators, Windows CMake compilation and official packaging.
- [Testing and verification](references/testing-and-verification.md): parser fixtures, mock installers, real Windows verification and negative cases.
- [Lessons and regressions](references/lessons-and-regressions.md): historical failures, established safeguards and observed validation.
- [Delivery and release](references/delivery-and-release.md): scope, ZIP delivery, synchronized skills and documentation.

## Workflow

1. Inspect the supplied checkout, script, README and upstream inputs at the revision actually selected for the build. Distinguish implemented behavior, engineering requirements and future enhancements.
2. Define scope, required invariants, user-authorized side effects, failure/cancellation semantics and packaging targets. Preserve both acquisition modes and the isolated build contract.
3. Extract declared upstream requirements as data, not executable configuration. Validate exact/minimum semantics and supported structures. Prefer compatible installed tools and versioned caches before provisioning missing dependencies.
4. Review the selected Flutter SDK, physical VS/MSVC/CMake/SDK inventory, actual Flutter discovery order, scoped CMake configuration, lockfile restore, build generation, app-local runtime and packaging as a single pipeline. Never silence failures to obtain superficial success.
5. Test relevant positive and negative cases, including multiple VS instances and cleanup of junctions. Use isolated Windows environments for installer and build tests. Report exact test evidence and limits.
6. Update documentation and skills if contracts change; synchronize both copies and deliver only the requested changes. Do not modify Git history or remote state.

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

Only Installer and Both need Inno Setup. If portable acquisition is unavailable, select the latest compatible 6.x version offered by WinGet and validate the compiler.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

Run `tests/Test-Fallbacks.ps1` offline and test setup on a disposable Windows VM.

## Windows menus and publication

Check target-independent workspace paths before the menu. Use `Read-BuildSelection` and `Read-MenuChoice` for line input with Enter, no default, `[0] Exit` and a blank line after each response. Keep configuration labels aligned. Format displayed counts with regional N0 and fractional measurements with N1. Preserve exact versions, hashes, native tool output and machine input.

Use `Get-BuildOutputPath` for Windows publication folders. The invariant local format is `yyyy∕MM∕dd HH∶mm∶ss` with U+2215 and U+2236. Use the first free name, adding ` (2)` only on collision, then ` (3)` and so on. Never overwrite previous results or include build options, random IDs or milliseconds in the folder name. Keep private staging names unique. Run `tests/Test-Consistency.ps1` and the project-specific publication tests.

Use the same timestamp for checkout history. Show the separate Dart workspace as a configuration item and retain consent before use.


## Cross-project consistency

Keep each script self-contained. Run `tests/Test-Consistency.ps1` locally and add `-CompareSiblings` when all six projects share a parent. Update matching functions and their callers together. Use `.staging-` for publication, `.work-` for source snapshots, `.kit-` for extracted tools and `.dl-*.part` for transfers. Keep temporary names private. Clean up only owned paths and never follow directory links.
Lock the toolchain and source before modifying them. Validate a new checkout under `.clone-` before moving it into place. Only update a clean checkout by fast-forward.
