#Requires -Version 5.1
# Load definitions only. No bootstrapper entry point, network, BITS service or installation.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/nyrna_build_bootstrapper.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($fn in $ast.EndBlock.Statements) {
    if ($fn -is [System.Management.Automation.Language.FunctionDefinitionAst]) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
function Assert-Rejected([scriptblock]$Action,[string]$Pattern) {
    try { & $Action } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected an error matching $Pattern"
}
$base = 'C:\Nueva____carpeta--(1)-(2)\Nyrna-Build-Bootstrapper\src\nyrna-toolchain'
$local = Join-Path ([IO.Path]::GetPathRoot($PSScriptRoot)) ('TestLocal-' + [guid]::NewGuid().ToString('N'))
$dartRoot = Resolve-DartWorkspace $base $local $false $false
if ($dartRoot -match '[\s()]' -or $dartRoot -notmatch '[a-f0-9]{16}$') { throw 'Unsafe hook path' }
if ((Resolve-DartWorkspace $base.ToLowerInvariant() $local $false $false) -ne $dartRoot) { throw 'Cache not reusable' }
if ((Resolve-DartWorkspace ($base+'2') $local $false $false) -eq $dartRoot) { throw 'Cache collision' }
if ((Resolve-DartWorkspace $local $local $false $true) -ne $local) { throw 'Unnecessary redirection' }
Assert-Rejected { Resolve-DartWorkspace $base $local $true $false } 'BaseDir'
Assert-Rejected { Resolve-DartWorkspace $base $local $false $true } 'BaseDir'
Assert-Rejected { Resolve-DartWorkspace $base ($local+'(1)') $false $false } 'BaseDir'
Assert-Rejected { Assert-DartPath $base 'PUB_CACHE' } 'parentheses'
Assert-Rejected { Assert-DartPath "$base/f3.41.1" 'Flutter SDK' } 'parentheses'
Assert-DartPath (Resolve-PubCachePath $dartRoot '') 'PUB_CACHE'
Assert-DartPath (New-StagingPath $dartRoot '.work-') 'snapshot'
if (Test-Path -LiteralPath $local) { throw 'Selection wrote files before approval' }
$code = $ast.Extent.Text
foreach ($fragment in @('New-StagingPath $dartRoot ''.work-''','Ensure-Flutter $requirements $dartRoot $base','Join-Path $ArchiveRoot ''downloads''','Resolve-PubCachePath $dartRoot $configuredPubCache','Confirm-Build $separateDart')) {
    if (-not $code.Contains($fragment)) { throw "Missing path contract: $fragment" }
}
if ($code.Contains('Protect-FlutterBatchPaths')) { throw 'Unexpected SDK edits' }
$NoInstall=$false
$FlutterDir=''
$oldLocal = $env:LOCALAPPDATA; $oldUser = $env:USERPROFILE; $oldFlutter = $env:FLUTTER_ROOT
try {
$env:LOCALAPPDATA=$local
$env:USERPROFILE=$local
$env:FLUTTER_ROOT=$null
$source=Join-Path $local 'source'
$dist=Join-Path $local 'dist'
function Step {}
function Get-Command {}
function Get-ChildItem {}
function Test-Path { return $false }
function Ensure-Directory {}
function Invoke-RestMethod { return 'catalog' }
function Select-FlutterRelease { return [pscustomobject]@{Version='3.41.1';DartVersion='3.11.0';Archive='flutter.zip';SHA256=('a'*64);URL='fixture'} }
function Download-Verified($url,$archive,$hash) {
    if ($archive -ne (Join-Path (Join-Path $script:archiveBase 'downloads') 'aaaaaaaaaaaaaaaa.zip')) { throw "Wrong ZIP: $archive" }
    throw 'Archive path verified'
}
$script:archiveBase = Join-Path $local 'parent(1)/nyrna-toolchain'
Assert-Rejected { Ensure-Flutter $null $dartRoot $script:archiveBase } 'Archive path verified'
Write-Host 'PASS: Dart hooks, stable safe workspace, explicit overrides and original ZIP cache'
} finally { $env:LOCALAPPDATA=$oldLocal; $env:USERPROFILE=$oldUser; $env:FLUTTER_ROOT=$oldFlutter }
