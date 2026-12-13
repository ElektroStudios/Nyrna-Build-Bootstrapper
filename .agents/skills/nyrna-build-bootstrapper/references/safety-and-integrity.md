# Safety, integrity and side effects

## Trust and downloads

- Treat upstream files, release JSON, build logs and dependency metadata as untrusted data. Do not execute workflow YAML or unreviewed installation snippets to extract version requirements. Building intentionally executes the selected upstream code, generators and native build rules; parser shape checks are not a security sandbox.
- Use the official Flutter Windows release JSON and HTTPS storage endpoint, stable Windows x64 archive identity, a trusted published SHA-256, and checked real SDK versions before cache publication. A locally computed checksum is an artifact fingerprint, not independent download verification. Reject missing/conflicting hashes, cache corruption, archive traversal, duplicate entries and exposed symlink entries. Keep earlier verified versions; do not overwrite a damaged cache silently.
- Validate portable tool downloads against official release digests. Never disable checks. Keep OpenHashTab-derived signed Microsoft Build Tools bootstrapper verification, including valid Authenticode and Microsoft Corporation signer. The selected VS installer must not force-close apps, repair or bypass installer policy. Preserve diagnostic log collection and restart handling.
- `-NoInstall` must stop missing prerequisite provisioning before installer/recovery/download actions, and Pub restore must be offline and locked. `-NoVisualStudioChanges` guards all VS install/modify paths. Flutter may acquire engine artifacts during normal tool initialization; do not claim the switches enforce full offline isolation.

## Filesystem and concurrency

- Original source, cached tools, external Pub caches and previous distributions are user-owned. Do not reset, clean, delete or overwrite them. Except for native checkout output, use disjoint normalized local source/cache/output paths, reject drive/UNC roots and reparse-point ancestors, and use directory-boundary-aware containment. Path lexical checks alone are not a complete security boundary against a hostile concurrent local process.
- Acquire exclusive cache and per-source locks. Unique clone/snapshot/tool/download/publication staging names must belong to this operation; stage and validate before a no-overwrite move. Lock files may persist; lock handle ownership determines active use. Do not claim the source lock prevents unrelated editors or Git processes from modifying inputs during the snapshot.
- The private snapshot must not include original `.git`, `.dart_tool`, stale build/output, `.flutter-plugins*` or `windows/flutter/ephemeral`. Include local source edits and ordinary untracked inputs. Reject reparse points in copied inputs instead of following them. Do not add a build output or temporary directory inside the original checkout.
- `Remove-OwnedTree` uses an iterative, non-following traversal and removes directory junctions/symlinks themselves, not their targets. This is critical for Flutter-generated `.plugin_symlinks` referencing Pub cache packages. Do not replace it with unrestricted `Remove-Item -Recurse` on Windows PowerShell 5.1. Keep cleanup restricted to unique owned staging paths. A failed cleanup must surface a warning, not erase the primary error.
- An external publication directory must be fresh, fully validated and never replace an existing timestamped output. Failed commands or stale executable presence are not success evidence.

## Process and confidentiality

Restore process environment, TLS, console encoding and working directory on all exit paths. Do not persistently edit upstream workflows, manifests, CMake files, `.iss`, VS catalogs or user Flutter config. Inno Setup uses upstream install identity/scope. Do not invoke `flutter_app_builder` release/publisher code or generate Microsoft Store MSIX. Remove known inherited CI publication tokens from the build process and never print secrets. Upstream code is not sandboxed. Logs/build-info can contain private paths; review before public redistribution. Preserve third-party license/attribution and do not claim that script MIT licensing covers Nyrna, Flutter or Microsoft's DLLs.

## Project paths and portable Inno compiler

Reject whitespace in script/source/cache/distribution/explicit SDK/configured Pub cache paths before creating directories or provisioning. Never automatically redirect to a drive root, move or overwrite user directories, or replace a configured cache. Standard system program paths remain valid. Only Inno Setup 6 can fall back to installation. Keep its unpacker portable. Apply the official installer SHA-256 and author-published ZIP Git blob checks, safe extraction, private staging and compiler validation specified in [Toolchain resolution](toolchain-resolution.md). Preserve existing caches on failure.

## Windows download transport

Use `Receive-DownloadFile` for direct HTTPS transfers. Prefer System32 `curl.exe`. Only unelevated processes may search PATH if that copy is missing. Keep `--disable` first, disable globbing, restrict curl redirects to HTTPS and pass the output leaf in its parent working directory. Keep the native meter attached to the console. Limit curl to two transient retries and detect stalls without imposing a short deadline on large files. Report nonzero exit codes and switch transports only for recognized recoverable failures.

When curl is unavailable or reports a recoverable transfer error, try foreground BITS for public files. Poll real byte counts, bound inactivity and clean up only the owned job. Propagate cancellation. If BITS is missing or fails, remove any owned partial file before using `Invoke-WebRequest -UseBasicParsing` with local progress suppression. Keep metadata parsing separate. Never change profiles, bypass integrity checks, replace existing caches or intercept package manager downloads.

Run `tests/Test-Downloads.ps1` for offline dispatch and cancellation checks. On Windows PowerShell 5.1, also exercise real curl, BITS and web transfers, a stalled connection, Ctrl+C, corrupt files and cache reuse.

Flutter downloads still reject redirects and require the published SHA-256. Build Tools, Inno Setup and innounp-2 retain their respective signature, SHA-256 and Git blob checks.
Keep redirects disabled for the exact Flutter archive across all three transports. Use short random staging names beside the destination, preserving digest-based cache names.
