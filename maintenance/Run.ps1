param([Parameter(Mandatory)][ValidateSet('plan','candidate','prepare','recheck')][string]$Phase)
. "$PSScriptRoot\Harness.ps1"

if ($env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or $env:GITHUB_REF -cne 'refs/heads/main' -or
    !(($env:GITHUB_REPOSITORY -ceq 'Azure-Samples/ms-identity-aspnet-daemon-webapp' -and $env:MODE -ceq 'upstream') -or
      ($env:GITHUB_REPOSITORY -ceq 'hossnrabbit/ms-identity-aspnet-daemon-webapp' -and $env:MODE -ceq 'fork-test'))) {
    throw 'Not an authorized repository, ref or dispatch mode'
}
Assert-Base
$package = $env:PACKAGE
$old = Get-Current ([xml](Get-Content $manifest -Raw)) $package
if ($Phase -eq 'recheck') {
    if (Test-Overlap) { throw 'Overlapping PR appeared before publication' }
    return
}
if ($Phase -eq 'plan') {
    if (Test-Overlap) { $decision = 'overlap' }
    else {
        $release = Get-Evidence $package
        $decision = Get-Decision $old $release.Version $false $release.Compatible
        "version=$($release.Version)" >> $env:GITHUB_OUTPUT
        "evidence=$($release.Evidence)" >> $env:GITHUB_OUTPUT
        "$package $old -> $($release.Version): $($release.Evidence)" >> $env:GITHUB_STEP_SUMMARY
    }
    "decision=$decision" >> $env:GITHUB_OUTPUT
    "Decision: $decision" >> $env:GITHUB_STEP_SUMMARY
    return
}
if ($Phase -eq 'candidate') {
    $release = Get-Evidence $package
    if ($release.Version -cne $env:VERSION -or !$release.Compatible -or $release.Evidence -cne $env:EVIDENCE) {
        throw 'Candidate release evidence changed since planning'
    }
}
Set-Candidate $package $old $env:VERSION
Assert-Candidate $package $old $env:VERSION
$blob = git hash-object --path=$manifest $manifest
if ($LASTEXITCODE -ne 0 -or $blob -cnotmatch '^[a-f0-9]{40}$') { throw 'Cannot fingerprint candidate' }
if ($Phase -eq 'candidate') { "blob=$blob" >> $env:GITHUB_OUTPUT; return }
if ($blob -cne $env:VALIDATED_BLOB) { throw 'Publisher reconstruction differs from validated candidate' }
git add -- $manifest
if ($LASTEXITCODE -ne 0) { throw 'Cannot stage manifest' }
git -c user.name='id4s-sample-maintenance-automation[bot]' -c user.email='id4s-sample-maintenance-automation[bot]@users.noreply.github.com' commit -m "Update $package to $env:VERSION"
if ($LASTEXITCODE -ne 0) { throw 'Cannot commit candidate' }
