# Claude Instructions

Shared repository instructions:

@AGENTS.md

## Project skills

Use the mandatory project skill specified in `AGENTS.md`.
Prefer `.claude/skills/nyrna-build-bootstrapper/SKILL.md`.
If unavailable, fall back to `.agents/skills/nyrna-build-bootstrapper/SKILL.md`.
Never load both copies simultaneously. Resolve references relative to the selected skill directory. Read all mandatory and relevant task references before making changes.

Report inaccessible instructions explicitly; never invent their contents or claim compliance with unread material.

## Repository layout

Maintain the standalone entry point at `src/nyrna_build_bootstrapper.ps1`. Keep `tests/` at the root and run the PowerShell tests from there. Preserve the existing source, cache and output locations when changing script paths.
