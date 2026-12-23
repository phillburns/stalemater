<#
    StaleMater: identify and archive stale accounts in 1Password.

    stalemater.ps1 is a thin guided wrapper around the two tools:

      1. stalemater-triage.py    sorts your browser's saved logins into
                                 piles using metadata only (it never reads
                                 password values).
      2. stalemater-archive.ps1  archives the stale piles from 1Password
                                 via the official 1Password CLI, dry run
                                 first, with a keep-list protecting the
                                 logins you still use.

    This wizard just finds your browser profile, runs the triage, then
    runs the archive dry run and shows you the plan. Nothing is archived
    until you run stalemater-archive.ps1 -Go yourself and type ARCHIVE.

    Run it as your normal user, NOT as administrator:
        powershell -ExecutionPolicy Bypass
        cd <this folder>
        .\stalemater.ps1
#>

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

Write-Host "StaleMater: identify and archive stale accounts in 1Password."
Write-Host ""

# ---------- 1. Find a Chromium browser profile ----------
# All Chromium browsers (Chrome, Edge, Brave, Opera, Vivaldi) store
# logins in the same 'Login Data' format. Only the folder differs.
$browsers = @(
    @{ Name = 'Google Chrome'; Path = (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Default') }
    @{ Name = 'Microsoft Edge'; Path = (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default') }
    @{ Name = 'Brave';          Path = (Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\User Data\Default') }
    @{ Name = 'Opera';          Path = (Join-Path $env:APPDATA 'Opera Software\Opera Stable') }
    @{ Name = 'Vivaldi';        Path = (Join-Path $env:LOCALAPPDATA 'Vivaldi\User Data\Default') }
)

$found = @()
foreach ($b in $browsers) {
    if ((Test-Path (Join-Path $b.Path 'Login Data')) -or
        (Test-Path (Join-Path $b.Path 'Login Data For Account'))) {
        $found += $b
    }
}

$profileDir = $null
if ($found.Count -eq 1) {
    $profileDir = $found[0].Path
    Write-Host "Found $($found[0].Name): $profileDir"
} elseif ($found.Count -gt 1) {
    Write-Host "Found more than one browser:"
    for ($i = 0; $i -lt $found.Count; $i++) {
        Write-Host "  [$($i + 1)] $($found[$i].Name)  ($($found[$i].Path))"
    }
    $pick = Read-Host "Which browser should I read? (number)"
    $n = 0
    if ([int]::TryParse($pick, [ref]$n) -and $n -ge 1 -and $n -le $found.Count) {
        $profileDir = $found[$n - 1].Path
    }
}
if (-not $profileDir) {
    $profileDir = Read-Host "No known browser profile found. Paste the path to a Chromium profile folder"
}
if (-not (Test-Path $profileDir)) {
    Write-Host "That folder does not exist: $profileDir" -ForegroundColor Red
    exit 1
}
Write-Host ""

# ---------- 2. Triage ----------
$python = Get-Command python -ErrorAction SilentlyContinue
if (-not $python) { $python = Get-Command py -ErrorAction SilentlyContinue }
if (-not $python) {
    Write-Host "Python 3 not found. Install it from python.org or the Microsoft Store, then re-run." -ForegroundColor Red
    exit 1
}

Write-Host "Running the triage (metadata only, no password values are read)..."
& $python.Source (Join-Path $here 'stalemater-triage.py') --profile-dir $profileDir --out-dir $here
if ($LASTEXITCODE -ne 0) {
    Write-Host "Triage failed, see above." -ForegroundColor Red
    exit 1
}
Write-Host ""

# ---------- 3. Archive dry run ----------
Write-Host "Running the archive step as a DRY RUN. Nothing will change."
Write-Host "Review the plan file it writes before going any further."
Write-Host ""
& (Join-Path $here 'stalemater-archive.ps1')

Write-Host ""
Write-Host "Next steps:"
Write-Host "  1. Open stalemater-triage.csv and check the piles look right."
Write-Host "  2. Open the stalemater-archive-plan-*.csv file written above."
Write-Host "  3. Happy? Run the real archive with:"
Write-Host "         .\stalemater-archive.ps1 -Go"
Write-Host "     It will ask you to type ARCHIVE before changing anything,"
Write-Host "     and everything it archives can be restored from the Archive"
Write-Host "     in the 1Password app at any time."
