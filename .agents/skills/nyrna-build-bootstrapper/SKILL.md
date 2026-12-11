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
- [Lessons and regressions](references/lessons-and-regressions.md): inherited safeguards and actual validation boundaries.
- [Delivery and release](references/delivery-and-release.md): scope, ZIP delivery, synchronized skills and documentation.

## Mandatory side-effect constraints

- Reject whitespace in project paths and explicit SDK/Pub cache settings before provisioning. Do not automatically redirect or move any directory or override a configured cache.
- Inno Setup is never installed. Reuse an existing compatible compiler or extract a verified official stable 6.x installer with the verified author-published innounp-2 ZIP into the selected cache. No install fallback.

## Workflow

1. Inspect the supplied checkout, script, README and upstream inputs at the revision actually selected for the build. Distinguish implemented behavior, engineering requirements and future enhancements.
2. Define scope, required invariants, user-authorized side effects, failure/cancellation semantics and packaging targets. Preserve both acquisition modes and the isolated build contract.
3. Extract declared upstream requirements as data, not executable configuration. Validate exact/minimum semantics and supported structures. Prefer compatible installed tools and versioned caches before provisioning missing dependencies.
4. Review the selected Flutter SDK, physical VS/MSVC/CMake/SDK inventory, actual Flutter discovery order, scoped CMake configuration, lockfile restore, build generation, app-local runtime and packaging as a single pipeline. Never silence failures to obtain superficial success.
5. Test relevant positive and negative cases, including multiple VS instances and cleanup of junctions. Use isolated Windows environments for installer and build tests. Report exact test evidence and limits.
6. Update documentation and skills if contracts change; synchronize both copies and deliver only the requested changes. Do not modify Git history or remote state.
