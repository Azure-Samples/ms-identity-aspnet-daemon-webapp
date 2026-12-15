$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$manifest = 'UserSync/UserSync.csproj'
$sources = [ordered]@{
    'Microsoft.Identity.Client' = 'AzureAD/microsoft-authentication-library-for-dotnet'
    'Microsoft.IdentityModel.Protocols.OpenIdConnect' = 'AzureAD/azure-activedirectory-identitymodel-extensions-for-dotnet'
    'Microsoft.IdentityModel.Tokens.Saml' = 'AzureAD/azure-activedirectory-identitymodel-extensions-for-dotnet'
    'Microsoft.Owin.Security.ActiveDirectory' = 'aspnet/AspNetKatana'
    'Microsoft.Owin.Security.Cookies' = 'aspnet/AspNetKatana'
    'Microsoft.Owin.Security.OpenIdConnect' = 'aspnet/AspNetKatana'
}

function Assert-Stable([string]$Version) {
    if ($Version -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') {
        throw "Expected an exact stable three-part package version: $Version"
    }
}

function Get-Current([xml]$Project, [string]$Package) {
    if (!$sources.Contains($Package)) { throw 'Package outside maintenance scope' }
    $frameworks = @($Project.SelectNodes("//*[local-name()='TargetFrameworkVersion']"))
    if ($frameworks.Count -ne 1 -or $frameworks[0].InnerText -cne 'v4.6.1') { throw 'Unreviewed sample target framework' }
    $nodes = @($Project.SelectNodes("/*[local-name()='Project']/*[local-name()='ItemGroup']/*[local-name()='PackageReference' and @Include='$Package']"))
    if ($nodes.Count -ne 1) { throw "Expected one direct reference to $Package" }
    $version = [string]$nodes[0].Version
    Assert-Stable $version
    return $version
}

function Get-Decision($Current, $Latest, [bool]$Overlap, [bool]$Compatible) {
    Assert-Stable $Current
    Assert-Stable $Latest
    if ([version]$Latest -lt [version]$Current) { throw 'Feed would downgrade the package' }
    if ($Overlap) { return 'overlap' }
    if ($Latest -eq $Current) { return 'current' }
    if (!$Compatible) { throw 'No compatible .NET Framework asset: migration requires separate reviewed sample, test, and CI policy' }
    return 'update'
}

function Invoke-GhJson([string[]]$Arguments) {
    $json = & gh api @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'GitHub evidence query failed' }
    return ,($json -join "`n" | ConvertFrom-Json -NoEnumerate)
}

function Test-Overlap {
    $repo = $env:GITHUB_REPOSITORY
    $prs = Invoke-GhJson @('--paginate','--slurp',"repos/$repo/pulls?state=open&base=main&per_page=100")
    foreach ($page in $prs) {
        foreach ($pr in $page) {
            $files = Invoke-GhJson @('--paginate','--slurp',"repos/$repo/pulls/$($pr.number)/files?per_page=100")
            $count = 0
            foreach ($batch in $files) {
                foreach ($file in $batch) {
                    if ($file.filename -ceq $manifest -or $file.psobject.Properties['previous_filename']?.Value -ceq $manifest) {
                        Write-Host "Overlapping manifest change: $($pr.html_url)"
                        return $true
                    }
                    $count++
                }
            }
            if ($count -ge 3000) { throw 'Cannot exclude overlap: PR file listing capped' }
        }
    }
    return $false
}

function Assert-Base {
    $branch = Invoke-GhJson @("repos/$env:GITHUB_REPOSITORY/branches/main")
    if ($branch.commit.sha -cne $env:GITHUB_SHA) { throw 'Default branch moved; dispatch again' }
}

function Get-Evidence([string]$Package) {
    $id = $Package.ToLowerInvariant()
    $query = "https://azuresearch-usnc.nuget.org/query?q=packageid:$id&prerelease=false&semVerLevel=2.0.0"
    $hit = @((Invoke-RestMethod $query).data | Where-Object id -eq $Package)
    if ($hit.Count -ne 1) { throw 'Missing unique NuGet search result' }
    $version = $hit[0].version
    Assert-Stable $version
    $source = $sources[$Package]
    $tag = if ($source -ceq 'aspnet/AspNetKatana') { "v$version" } else { $version }
    $release = Invoke-GhJson @("repos/$source/releases/tags/$tag")
    if ($release.tag_name -cne $tag -or $release.draft -or $release.prerelease) { throw 'Missing stable source release' }
    $commit = (Invoke-GhJson @("repos/$source/commits/$tag")).sha
    if ($commit -cnotmatch '^[a-f0-9]{40}$') { throw 'Missing release source revision' }

    $uri = "https://api.nuget.org/v3-flatcontainer/$id/$version/$id.$version.nupkg"
    $temp = New-TemporaryFile
    try {
        Invoke-WebRequest $uri -OutFile $temp.FullName
        $zip = [IO.Compression.ZipFile]::OpenRead($temp.FullName)
        try {
            $assets = @($zip.Entries | ForEach-Object {
                if ($_.FullName -match "^lib/(net[0-9]{2,3})/$([regex]::Escape($Package))\.dll$") { $Matches[1] }
            })
        } finally { $zip.Dispose() }
    } finally { Remove-Item -LiteralPath $temp.FullName }
    $compatible = @($assets | Where-Object { $_ -match '^net(20|35|40|45|451|452|46|461)$' }).Count -gt 0
    $evidence = "$uri ; https://github.com/$source/releases/tag/$tag ; https://github.com/$source/tree/$commit ; Framework assets: $($assets -join ',')"
    return @{ Version = $version; Compatible = $compatible; Evidence = $evidence }
}

function Set-Candidate([string]$Package, [string]$Old, [string]$New) {
    $path = (Resolve-Path $manifest).Path
    # One-byte encoding preserves BOM and checkout line endings byte-for-byte.
    $encoding = [Text.Encoding]::Latin1
    $text = $encoding.GetString([IO.File]::ReadAllBytes($path))
    if ((Get-Current ([xml](Get-Content $path -Raw)) $Package) -cne $Old -or
        (Get-Decision $Old $New $false $true) -cne 'update') { throw 'Invalid candidate' }
    $pattern = [regex]::new("(<PackageReference Include=`"$([regex]::Escape($Package))`">\s*<Version>)$([regex]::Escape($Old))(</Version>)")
    if ($pattern.Matches($text).Count -ne 1) { throw 'Ambiguous package edit' }
    $text = $pattern.Replace($text, '${1}' + $New + '${2}')
    [IO.File]::WriteAllBytes($path, $encoding.GetBytes($text))
}

function Assert-Candidate([string]$Package, [string]$Old, [string]$New) {
    $paths = @(git diff HEAD --name-only)
    if ($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -cne $manifest) { throw 'Diff outside the single manifest' }
    $lines = @(git diff HEAD --no-ext-diff --unified=0 -- $manifest | Select-Object -Skip 5)
    if ($LASTEXITCODE -ne 0 -or $lines.Count -ne 2 -or $lines[0].TrimStart('-',' ') -cne "<Version>$Old</Version>" -or
        $lines[1].TrimStart('+',' ') -cne "<Version>$New</Version>" -or
        (Get-Current ([xml](Get-Content $manifest -Raw)) $Package) -cne $New) { throw 'Unexpected candidate diff' }
}
