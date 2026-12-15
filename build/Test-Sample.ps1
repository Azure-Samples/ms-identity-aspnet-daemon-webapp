[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$out = Join-Path $root 'artifacts\sample'
[void](New-Item $out -ItemType Directory -Force)
$results = [ordered]@{ 'net461-build' = 'NOT RUN'; 'interactive-challenge' = 'NOT RUN'; 'daemon-sync' = 'NOT RUN'; 'consent-required' = 'NOT RUN' }
$stage = 'net461-build'
$diagnostic = ''
try {
    $locator = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $msbuild = & $locator -latest -products '*' -requires Microsoft.VisualStudio.Web.BuildTools -find 'MSBuild\Current\Bin\MSBuild.exe' | Select-Object -First 1
    if (!$msbuild) {
        $msbuild = & $locator -latest -products '*' -requires Microsoft.VisualStudio.Component.Web -find 'MSBuild\Current\Bin\MSBuild.exe' | Select-Object -First 1
    }
    if (!$msbuild) { throw 'NoWebBuildTools' }
    $project = Join-Path $PSScriptRoot 'offline\Functional.csproj'
    $config = Join-Path $PSScriptRoot 'NuGet.Config'
    $log = & $msbuild $project /restore /t:Rebuild /nologo /v:quiet /p:Configuration=Release "/p:RestoreConfigFile=$config" 2>&1
    if ($LASTEXITCODE -ne 0) {
        $diagnostic = (@([regex]::Matches(($log -join "`n"), '\b(?:MSB|NU|CS)\d{4}\b') | ForEach-Object Value | Sort-Object -Unique) -join ',')
        throw 'BuildFailed'
    }
    $results[$stage] = 'PASS'
    foreach ($stage in @('interactive-challenge','daemon-sync','consent-required')) {
        $test = Join-Path $PSScriptRoot 'offline\bin\Release\UserSync.Functional.exe'
        if (!(Test-Path -LiteralPath $test -PathType Leaf)) { throw 'NoTestExecutable' }
        & $test $stage
        if ($LASTEXITCODE -ne 0) { throw 'TestFailed' }
        if ($stage -eq 'consent-required') {
            & cscript.exe //nologo (Join-Path $PSScriptRoot 'offline\Consent.wsf')
            if ($LASTEXITCODE -ne 0) { throw 'BrowserCallbackFailed' }
        }
        $results[$stage] = 'PASS'
    }
} catch {
    $results[$stage] = 'FAIL'
    if (!$diagnostic) { $diagnostic = $_.Exception.GetType().Name }
} finally {
    [ordered]@{ scenarios = $results; diagnostic = $diagnostic } | ConvertTo-Json | Set-Content (Join-Path $out 'results.json') -Encoding UTF8
    $results.GetEnumerator() | ForEach-Object { Write-Host "$($_.Key): $($_.Value)" }
    if ($diagnostic) { Write-Host "Diagnostic: $diagnostic" }
}
if (@($results.Values -eq 'PASS').Count -ne 4) { exit 1 }
