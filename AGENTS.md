# Nyrna Build Bootstrapper

## Mandatory project skill

Use `nyrna-build-bootstrapper` for every repository task, including implementation, review, defect investigation, testing, refactoring, documentation and release preparation.

Select exactly one local copy:
- OpenAI Codex and compatible agents: `.agents/skills/nyrna-build-bootstrapper/SKILL.md`.
- Claude Code: `.claude/skills/nyrna-build-bootstrapper/SKILL.md`.
- Other agents: use native discovery or the `.agents/skills/` copy.

If the preferred copy is unavailable, use the identical alternative. Never load both copies. Resolve references relative to the selected skill. Report inaccessible instructions; do not claim compliance with unread material.

## Non-negotiable requirements

- Read the skill and mandatory references in full, then all relevant task references. Inspect the actual script, README and selected upstream revision before relying on descriptive baselines. Explicit user requirements take precedence over general defaults.
- Maintain a self-contained, interactive bootstrapper for x64 Windows and Windows PowerShell 5.1. Preserve standalone, nested in-tree and explicit checkout usage, the four build targets, confirmation, cancellation and command-line contracts. Agent files and tests are not runtime dependencies.
- Derive requirements dynamically from the local upstream revision: application version, manifest and lockfile SDK constraints, exact runtime dependency pins of SDK-provided packages, literal CI selectors, CMake minimum and upstream packaging layout. Inspect the chosen Flutter SDK's real Visual Studio discovery requirements and supported generators. Do not equate latest with compatible or pin today's SDK/toolchain versions. Reject ambiguous, conflicting, missing or unsupported declarations before the affected provisioning or build step.
- Preserve the OpenHashTab-derived multi-instance VS safeguards. Inventory stable, prerelease and incomplete registrations and physical MSVC, CMake, SDK and runtime files; reuse a complete supported instance and shared SDK before adding components. Request only missing components/workloads required by Flutter. Do not install a second instance to bypass an existing registered installation, indiscriminately add optional workloads, force upgrades/repairs or terminate running applications. Respect `-NoInstall`, `-NoVisualStudioChanges`, `-VisualStudioPath` and prerelease mutation rules. Verify the actual CMake/MSBuild selection rather than assuming environment variables force it.
- Use official HTTPS sources, published SHA-256 for new Flutter archives, Microsoft Authenticode validation for Build Tools, and WinGet's normal package integrity checks. Revalidate actual tools after provisioning. Retain versioned caches and fail on corruption rather than overwriting unknown content.
- Preserve the project path contract in `repository-and-contracts.md` and the safety rules in `safety-and-integrity.md`: reject unsupported paths before provisioning; never silently relocate directories or override configured caches.
- Keep the unpacker portable. Install Inno Setup only as a last resort. Follow the verified portable acquisition and compiler validation protocol in `toolchain-resolution.md`; WinGet is a fallback for Git and Inno Setup 6.
- Keep original upstream source files, generated code and build output separate. Build an operation-owned snapshot that includes local source edits while excluding known generated paths. Preserve the upstream lockfile and Inno Setup script; use only the selected source's build commands. Do not invoke the upstream release publisher or delete its output directory. Never follow Flutter plugin junctions into shared caches during cleanup.
- Keep process environment changes scoped and restored, temporary files operation-owned and native exit codes explicit. Validate fresh artifacts, the portable marker and runtime files. Do not claim real Windows tests that were not observed.
- Keep README and both skill trees consistent with actual behavior. Do not commit, push, tag, publish, release or change version without explicit authorization. Deliver a ZIP when requested; both skill copies must be byte-identical.

## Repository layout

Maintain the standalone entry point at `src/nyrna_build_bootstrapper.ps1`. Keep `tests/` at the root and run the PowerShell tests from there. Resolve standalone defaults beside the script, including when it lives in `src/`. Keep existing checkout behavior and explicit overrides.
