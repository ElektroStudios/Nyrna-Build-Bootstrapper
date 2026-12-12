# PowerShell coding standards and engineering discipline

## Language and formatting

- Windows PowerShell 5.1 is the compatibility floor. Verify syntax, parameter availability and .NET Framework APIs, not merely PowerShell 7 behavior. No null-coalescing, ternary operator, pipeline chain operators or newer-only filesystem APIs. Preserve UTF-8 BOM and existing line endings for `.ps1`, four-space indentation and English identifiers, messages, comments and help. Markdown uses UTF-8. Avoid unrelated formatting churn and decorative emoji.
- Preserve `#Requires`, `CmdletBinding`, help, parameter contracts, `Set-StrictMode -Version Latest` and terminating error policy. Required data must be present; fail explicitly rather than quietly substituting defaults. Use clear functions and document nontrivial ownership and failure semantics.

## Functions and native execution

- Retain `Run` / `Capture` separation. Run displays native stdout without leaking it into the return value; Capture returns intended text only and validates the exit status. Preserve narrow accepted exit codes, including documented WinGet already-installed result and known Visual Studio restart/blocking statuses. A successful package-manager exit is not proof of a working tool.
- Use absolute verified executable paths, argument arrays, `-LiteralPath` where available and explicit path joins. No `Invoke-Expression`, string-evaluated shell commands or implicit expansion of remote data. Windows PowerShell 5.1 has legacy native argument quoting; review spaces, trailing backslashes and `.bat` behavior. `Start-Process -ArgumentList` is not an argv-preserving API; quote selected VS path and use `-Wait -PassThru` as appropriate.
- Capture `$LASTEXITCODE` immediately. Preserve `$ErrorActionPreference` with `try/finally` around native invocations; native stderr can be ordinary diagnostics, but never suppress nonzero exit codes. Avoid incidental success output. Use `@(...)` for possibly empty or scalar collections; validate strict-mode property access and compare numeric versions as `[version]`.
- Prefer focused, deterministic functions and bounded discovery. Parse the reviewed YAML/Dart/CMake declarations as data, not as scripts. Distinguish an upstream minimum from a CI exact selector and implementation compatibility boundary. Do not invent a default release number when parsing fails.

## Environment and failure behavior

- Keep process changes to PATH, PUB_CACHE, Flutter analytics/CI variables, CMake/VS variables, TLS and console encoding scoped and restored, including originally unset values. No deliberate permanent PATH edits, forced VS repairs or global Flutter upgrades. Installer operations and normal Flutter cache initialization can change the user/system environment; disclose honestly.
- Dispose locks and restore pushed locations. Clean only operation-owned paths, without following reparse points. Flutter plugin links can point into an external cache; do not reintroduce recursive PowerShell deletion of those trees. Preserve the primary error when cleanup fails and report cleanup warnings separately.
- Keep `Step` headings with a blank line and `=== ... ===`, menu order and confirmation, aligned configuration, clear diagnostics, and one final pause. Do not force elevation when a complete toolchain is already available. Native WinGet output remains attached to its console; restore output encoding in `finally`.
- No unrelated dependency migration, global package upgrades, hidden retries, broad redesign or weakened checks. Fix root causes with narrowly scoped recovery for verified recoverable conditions; document and test exceptions. For documentation-only changes, review links, contracts and synchronization without running provisioning or builds unnecessarily. Tests may extract function definitions through AST without executing the top-level script; runtime remains a single file.

## Console input

Read an entire line with `Read-Host`. Wait for Enter before acting on a menu selection or Y/N confirmation. Reject blank input and invalid or multiple choices. Never use a default or act on a single keystroke. Keep 0 as an explicit exit. Print one blank line after each response and avoid a second separator when a stage follows. Test the menu in a terminal, including editing a choice before pressing Enter.
