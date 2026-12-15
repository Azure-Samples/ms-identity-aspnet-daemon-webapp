. "$PSScriptRoot\Harness.ps1"

function Equal($Actual, $Expected) {
    if ($Actual -cne $Expected) { throw "Expected $Expected; got $Actual" }
}
function Rejects([scriptblock]$Action, [string]$Reason) {
    try { & $Action } catch {
        if ($_.Exception.Message -like "*$Reason*") { return }
        throw
    }
    throw "Expected rejection: $Reason"
}

$project = [xml](Get-Content $manifest -Raw)
foreach ($package in $sources.Keys) { Assert-Stable (Get-Current $project $package) }
$project.SelectSingleNode("//*[local-name()='PackageReference' and @Include='Microsoft.Identity.Client']").RemoveAll()
Rejects { Get-Current $project 'Microsoft.Identity.Client' } 'one direct reference'
Equal (Get-Decision '4.1.0' '4.1.0' $false $true) 'current'
Equal (Get-Decision '4.1.0' '4.2.0' $true $true) 'overlap'
Equal (Get-Decision '4.9.0' '4.10.0' $false $true) 'update'
Rejects { Get-Decision '4.9.0' '4.10.0' $false $false } 'migration'
Rejects { Get-Decision '4.9.0' '4.8.0' $false $true } 'downgrade'
Rejects { Get-Decision '4.9.0' '4.10.0-preview' $false $true } 'stable'
Rejects { Get-Current $project 'bootstrap' } 'outside'
Write-Host 'PASS: discovery, invalid selector, current, overlap, upgrade, runtime loss, downgrade, prerelease.'

& {
    function Invoke-GhJson([string[]]$Arguments) {
        $url = $Arguments[-1]
        if ($url -match '/pulls\?') {
            return ,@(@([pscustomobject]@{number=12; html_url='fixture:12'}), @([pscustomobject]@{number=13; html_url='fixture:13'}))
        }
        if ($url -match '/12/files') { return ,(ConvertFrom-Json '[[{"filename":"README.md"}]]' -NoEnumerate) }
        if ($url -match '/13/files') {
            return ,(ConvertFrom-Json '[[{"filename":"moved.csproj","previous_filename":"UserSync/UserSync.csproj"}]]' -NoEnumerate)
        }
        throw 'Unexpected overlap query'
    }
    Equal (Test-Overlap) $true
}

& {
    function Invoke-RestMethod($Uri) {
        if ($Uri -notlike 'https://azuresearch-usnc.nuget.org/query?*') { throw 'Unexpected feed' }
        return @{ data = @(@{ id = 'Microsoft.Identity.Client'; version = '4.9.0' }) }
    }
    function Invoke-GhJson([string[]]$Arguments) {
        switch ($Arguments[-1]) {
            'repos/AzureAD/microsoft-authentication-library-for-dotnet/releases/tags/4.9.0' {
                return @{ tag_name='4.9.0'; draft=$false; prerelease=$false }
            }
            'repos/AzureAD/microsoft-authentication-library-for-dotnet/commits/4.9.0' { return @{sha='f' * 40} }
            default { throw 'Unexpected evidence query' }
        }
    }
    function Invoke-WebRequest($Uri, $OutFile) {
        if ($Uri -cne 'https://api.nuget.org/v3-flatcontainer/microsoft.identity.client/4.9.0/microsoft.identity.client.4.9.0.nupkg') { throw 'Unexpected artifact' }
        $zip = [IO.Compression.ZipFile]::Open($OutFile, 'Update')
        try { $null = $zip.CreateEntry("lib/$asset/Microsoft.Identity.Client.dll") } finally { $zip.Dispose() }
    }
    $asset = 'net45'
    $release = Get-Evidence 'Microsoft.Identity.Client'
    Equal $release.Version '4.9.0'
    Equal $release.Compatible $true
    $asset = 'net462'
    Equal (Get-Evidence 'Microsoft.Identity.Client').Compatible $false
    function Invoke-GhJson { throw 'Missing release evidence' }
    Rejects { Get-Evidence 'Microsoft.Identity.Client' } 'Missing release evidence'
    Write-Host 'PASS: feed, release/source verification, package asset policy and missing evidence fixtures.'
}

$fixture = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid()))
try {
    $null = New-Item -ItemType Directory -Path "$fixture\UserSync"
    Copy-Item $manifest "$fixture\UserSync\UserSync.csproj"
    Push-Location $fixture
    try {
        git init -q
        if ($LASTEXITCODE) { throw 'Fixture init failed' }
        git add -- $manifest
        if ($LASTEXITCODE) { throw 'Fixture staging failed' }
        git -c user.email=test@example.invalid -c user.name=fixture commit -qm fixture
        if ($LASTEXITCODE) { throw 'Fixture commit failed' }
        $old = Get-Current ([xml](Get-Content $manifest -Raw)) 'Microsoft.Identity.Client'
        $new = "$(([version]$old).Major + 1).0.0"
        Set-Candidate 'Microsoft.Identity.Client' $old $new
        Assert-Candidate 'Microsoft.Identity.Client' $old $new
        Add-Content $manifest '<!-- disallowed edit -->'
        Rejects { Assert-Candidate 'Microsoft.Identity.Client' $old $new } 'Unexpected candidate diff'
        Write-Host 'PASS: exact candidate accepted, extra manifest edit rejected.'
    } finally { Pop-Location }
} finally { Remove-Item -LiteralPath $fixture.FullName -Recurse -Force }
