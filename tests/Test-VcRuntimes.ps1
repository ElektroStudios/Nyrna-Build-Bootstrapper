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
$id = 'Microsoft.VisualCpp.Redist.14.Latest'
$dependencies = @{}
$dependencies[$id] = ''
$packages = @([pscustomobject]@{id='vc';dependencies=[pscustomobject]$dependencies},
    [pscustomobject]@{id='sdk';dependencies=[pscustomobject]@{vc=[pscustomobject]@{type='Optional'}}})
foreach ($arch in 'x86','x64') {
    $edges = @{}
    if ($arch -eq 'x64') { $edges[$id] = [pscustomobject]@{chip='x86'} }
    $packages += [pscustomobject]@{id=$id;chip=$arch;version='14.99.12345';dependencies=[pscustomobject]$edges
        payloads=@([pscustomobject]@{fileName="VC_redist.$arch.exe";sha256=('a'*64)})}
}
$catalog = [pscustomobject]@{packages=$packages}
$required = @(Get-SetupRuntimeArchitectures $catalog @('--add','vc'))
if (($required -join ',') -ne 'x86,x64') { throw 'Required x86 dependency was lost' }
if (@(Get-SetupRuntimeArchitectures $catalog @('--add','sdk')).Count) { throw 'Optional dependency selected' }
$packages[3].dependencies = [pscustomobject]@{}
if ((@(Get-SetupRuntimeArchitectures $catalog @('--add','vc')) -join ',') -ne 'x64') { throw 'Unexpected x86' }
$installedVersions = @{x64=[version]'14.99.12346'}
function Get-VcRuntimeVersion($Arch) { $installedVersions[$Arch] }
$plan = @(Get-SetupRuntimePlan $catalog $required)
if ($plan.Count -ne 1 -or $plan[0].Arch -ne 'x86') { throw 'Unnecessary runtime installation' }
function Start-Process { [pscustomobject]@{ExitCode=$exitStatus} }
$exitStatus = 3010
Assert-Rejected { Install-SetupRuntime $plan[0] $path } 'restart'
$exitStatus = 0
Assert-Rejected { Install-SetupRuntime $plan[0] $path } 'post-install'
$installedVersions.x86 = [version]'14.99.12345'
if (@(Get-SetupRuntimePlan $catalog $required).Count) { throw 'Equal or newer runtime selected' }
$installedVersions.x64 = [version]'14.10.1'
$packages[3].payloads[0].sha256 = 'bad'
Assert-Rejected { Get-SetupRuntimePlan $catalog $required } 'SHA-256'
function Get-VsCatalog { throw 'Unexpected setup' }
function Test-MissingX86PowerShell { $missingHost }
$missingHost=$true
$NoInstall=$true
$NoVisualStudioChanges=$false
Initialize-VcRuntimes 'setup' 'vs' @('--add','vc')
$NoInstall=$false
$NoVisualStudioChanges=$true
Initialize-VcRuntimes 'setup' 'vs' @('--add','vc')
$NoVisualStudioChanges=$false
$missingHost=$false
Initialize-VcRuntimes 'setup' 'vs' @('--add','vc')
# Exercise both setup paths with a synthetic cache and mocked OS operations.
$missingHost=$true
$packages[3].dependencies = [pscustomobject]$edges
$fakeRoot = Join-Path ([IO.Path]::GetTempPath()) ('vc test ' + [guid]::NewGuid().ToString('N'))
$env:ProgramData = $fakeRoot
$state = @{layout=0;installs=0}
function Get-VsCatalog { $catalog }
function Receive-DownloadFile { throw 'Unexpected network' }
function Get-AuthenticodeSignature { [pscustomobject]@{Status=$trust;SignerCertificate=[pscustomobject]@{Subject='O=Microsoft Corporation'}} }
function Start-Process($FilePath,$ArgumentList,$WorkingDirectory,[switch]$PassThru,[switch]$Wait) {
    if ($ArgumentList -match '--layout "([^"]+)"') {
        $state.layout++
        $dir=$Matches[1]
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText((Join-Path $dir 'Catalog.json'),($catalog | ConvertTo-Json -Depth 10))
    } else {
        if ((Split-Path -Leaf $FilePath) -ne 'VC_redist.x64.exe') { throw 'Wrong architecture' }
        $installedVersions.x64=[version]'14.99.12345'
        $state.installs++
    }
    [pscustomobject]@{ExitCode=0}
}
try {
    $file=Join-Path $fakeRoot "Microsoft\VisualStudio\Packages\$id,version=14.99.12345,chip=x64\VC_redist.x64.exe"
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
    [IO.File]::WriteAllText($file,'synthetic')
    $packages[3].payloads[0].sha256 = (Get-FileHash -LiteralPath $file).Hash
    $trust='Invalid'
    Assert-Rejected { Initialize-VcRuntimes 'setup' 'vs' @('--add','vc') } 'signature'
    $trust='Valid'
    Initialize-VcRuntimes 'setup' 'vs' @('--add','vc')
    Initialize-VcRuntimes 'bootstrapper' '' @('--add','vc')
    if ($state.layout -ne 1 -or $state.installs -ne 1) { throw 'Unexpected provisioning count' }
} finally { if ([IO.Directory]::Exists($fakeRoot)) { [IO.Directory]::Delete($fakeRoot,$true) } }
Write-Host 'PASS: Visual C++ runtime selection, verification and setup guards.'
