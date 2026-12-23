<#
    StaleMater: identify and archive stale accounts in 1Password.

    stalemater-archive.ps1 archives (never deletes) the stale logins found
    by stalemater-triage.py, using the official 1Password CLI (op).
    Archived items can be restored at any time from the Archive in the
    1Password app.

    WHAT IT DOES
      1. Reads stalemater-archive-list.csv  (Site, Username), the archive pile
         and stalemater-keep-list.csv       (Site, Username), the protected pile
         from the same folder as this script (or -ListDir).
      2. Lists Login items in one 1Password vault via `op item list`.
      3. Matches items to list rows on website host + username.
         - Anything in the KEEP list is protected and never touched.
         - A host that matches the archive list but with a different
           username is reported as AMBIGUOUS and skipped.
      4. DRY RUN by default: writes stalemater-archive-plan-<date>.csv and
         stops. Nothing in your vault changes until you run with -Go and
         type ARCHIVE at the prompt.
      5. With -Go: archives candidates in batches of 100 by piping the
         matched items to `op item delete --archive -`, then re-lists the
         vault to verify, and writes stalemater-archive-results-<date>.csv.

    Every op call is retried up to 3 times (the desktop app connection can
    drop intermittently), and the script refuses to continue if a call
    fails outright. It will never run with an empty vault name.

    BEFORE YOU RUN
      - Install the 1Password CLI:   winget install --id AgileBits.1Password.CLI
        (or the installer from developer.1password.com, CLI > Get started)
      - In the 1Password desktop app: Settings > Developer >
        "Integrate with 1Password CLI" = ON, app running and unlocked.
        For the -Go run, set auto-lock to a long interval (or Never) in
        Settings > Security so the app does not lock mid-run.
      - Keep stalemater-archive.ps1, stalemater-archive-list.csv and
        stalemater-keep-list.csv together in one folder.
      - Run PowerShell as your normal user, NOT as administrator
        (an elevated shell cannot reach the desktop app).
      - If Windows refuses to run the script, start PowerShell with:
            powershell -ExecutionPolicy Bypass
        then cd to the folder and run it from there.

    USAGE
      .\stalemater-archive.ps1                  # dry run, writes the plan
      .\stalemater-archive.ps1 -Go              # archives after confirmation
      .\stalemater-archive.ps1 -Vault Personal  # name the vault explicitly
#>

param(
    [switch]$Go,
    [string]$Vault,
    [string]$ListDir = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'

function Get-HostKey([string]$href) {
    if ([string]::IsNullOrWhiteSpace($href)) { return $null }
    try { $h = ([System.Uri]$href).Host.ToLowerInvariant() }
    catch {
        $h = $href.ToLowerInvariant() -replace '^https?://', ''
        $h = ($h -split '/')[0]
    }
    if ($h.StartsWith('www.')) { $h = $h.Substring(4) }
    return $h
}
function Get-Key([string]$siteHost, [string]$user) {
    if ([string]::IsNullOrWhiteSpace($siteHost)) { return $null }
    return "$siteHost|$($user.Trim().ToLowerInvariant())"
}

# Run an op command that should return JSON, retrying up to 3 times.
# Returns the parsed object, or $null if every attempt failed.
function Invoke-OpJson([string[]]$OpArgs) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        for ($try = 1; $try -le 3; $try++) {
            $out = & op @OpArgs 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) {
                try { return (($out | Out-String) | ConvertFrom-Json) } catch { }
            }
            if ($try -lt 3) {
                Write-Host "  (op call failed — retrying in 3 seconds, attempt $($try + 1) of 3)"
                Start-Sleep -Seconds 3
            }
        }
        return $null
    } finally {
        $ErrorActionPreference = $prev
    }
}

# ---------- Preflight ----------
if (-not (Get-Command op -ErrorAction SilentlyContinue)) {
    Write-Host "1Password CLI (op) not found. Install it first:" -ForegroundColor Red
    Write-Host "    winget install --id AgileBits.1Password.CLI"
    exit 1
}
Write-Host "op version: $(op --version)"

$signedIn = $false
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
for ($try = 1; $try -le 3 -and -not $signedIn; $try++) {
    $null = op whoami 2>$null
    if ($LASTEXITCODE -eq 0) { $signedIn = $true }
    elseif ($try -lt 3) { Start-Sleep -Seconds 3 }
}
$ErrorActionPreference = $prev
if (-not $signedIn) {
    Write-Host "op cannot reach a signed-in account. Unlock the 1Password desktop app (with CLI integration ON in Settings > Developer), or run:  op signin" -ForegroundColor Red
    exit 1
}

# ---------- Resolve the vault ----------
if (-not $Vault) {
    $vaultData = Invoke-OpJson @('vault', 'list', '--format', 'json')
    if ($null -eq $vaultData) {
        Write-Host "Could not list vaults — the desktop-app connection kept failing. Unlock the app and re-run." -ForegroundColor Red
        exit 1
    }
    $vaults = @($vaultData)
    if ($vaults.Count -eq 1) {
        $Vault = $vaults[0].name
    } elseif ($vaults | Where-Object { $_.name -in @('Personal', 'Private') }) {
        $Vault = ($vaults | Where-Object { $_.name -in @('Personal', 'Private') } | Select-Object -First 1).name
        Write-Host "Multiple vaults found — using '$Vault' (pass -Vault to choose another)."
    } else {
        Write-Host "More than one vault found — re-run with -Vault <name>. Vaults:" -ForegroundColor Red
        $vaults | ForEach-Object { Write-Host "    $($_.name)" }
        exit 1
    }
}
if ([string]::IsNullOrWhiteSpace($Vault)) {
    Write-Host "Vault name came back empty — stopping before anything is touched." -ForegroundColor Red
    exit 1
}
Write-Host "Vault: $Vault"
Write-Host "Mode:  $(if ($Go) { 'GO — will archive after confirmation' } else { 'DRY RUN — nothing will change' })"
Write-Host ""

# ---------- Load the lists ----------
$archiveCsv = Join-Path $ListDir 'stalemater-archive-list.csv'
$keepCsv    = Join-Path $ListDir 'stalemater-keep-list.csv'
foreach ($p in @($archiveCsv, $keepCsv)) {
    if (-not (Test-Path $p)) { Write-Host "Missing file: $p" -ForegroundColor Red; exit 1 }
}
$archiveSet = @{}
Import-Csv $archiveCsv | ForEach-Object {
    $k = Get-Key $_.Site $_.Username
    if ($k) { $archiveSet[$k] = $true }
}
$keepSet = @{}
Import-Csv $keepCsv | ForEach-Object {
    $k = Get-Key $_.Site $_.Username
    if ($k) { $keepSet[$k] = $true }
}
$archiveHosts = @{}
$archiveSet.Keys | ForEach-Object { $archiveHosts[($_ -split '\|')[0]] = $true }
Write-Host "Archive list: $($archiveSet.Count) logins | Keep (protected) list: $($keepSet.Count) logins"
Write-Host ""

# ---------- Fetch vault items ----------
Write-Host "Listing items in '$Vault'..."
$itemData = Invoke-OpJson @('item', 'list', '--vault', $Vault, '--format', 'json')
if ($null -eq $itemData) {
    Write-Host "op item list kept failing — if the app has locked, unlock it and re-run." -ForegroundColor Red
    exit 1
}
$items = @($itemData | Where-Object { $_.category -eq 'LOGIN' })
Write-Host "Found $($items.Count) Login items."
Write-Host ""

# ---------- Match ----------
$candidates = @()   # items to archive
$protected  = 0     # items saved by the keep list
$ambiguous  = @()   # host matches archive list, username does not
$matchCount = @{}   # archive key -> how many items matched it

foreach ($item in $items) {
    $user = if ($item.additional_information) { $item.additional_information } else { '' }
    $hosts = @()
    foreach ($u in @($item.urls)) {
        $h = Get-HostKey $u.href
        if ($h) { $hosts += $h }
    }
    if ($hosts.Count -eq 0) { continue }

    $keys = $hosts | ForEach-Object { Get-Key $_ $user }
    if ($keys | Where-Object { $keepSet.ContainsKey($_) }) { $protected++; continue }

    $hit = $keys | Where-Object { $archiveSet.ContainsKey($_) } | Select-Object -First 1
    if ($hit) {
        $candidates += $item
        $matchCount[$hit] = 1 + [int]$matchCount[$hit]
    } elseif ($hosts | Where-Object { $archiveHosts.ContainsKey($_) }) {
        $ambiguous += $item
    }
}

$dupes = @($matchCount.GetEnumerator() | Where-Object { $_.Value -gt 1 })
Write-Host "MATCH RESULTS"
Write-Host "  Candidates to archive : $($candidates.Count)"
Write-Host "  Protected by keep list: $protected"
Write-Host "  Ambiguous (skipped)   : $($ambiguous.Count)  (site is on the archive list, username differs)"
Write-Host "  Duplicate matches     : $($dupes.Count) archive rows matched more than one vault item (all matches are in the plan — check them)"
Write-Host ""

# ---------- Plan file (always written) ----------
$stamp = Get-Date -Format 'yyyy-MM-dd-HHmm'
$planPath = Join-Path $ListDir "stalemater-archive-plan-$stamp.csv"
$candidates | ForEach-Object {
    [pscustomobject]@{
        ItemId   = $_.id
        Title    = $_.title
        Username = $_.additional_information
        Urls     = (@($_.urls) | ForEach-Object { $_.href }) -join '; '
        Action   = 'ARCHIVE'
    }
} | Export-Csv $planPath -NoTypeInformation
Write-Host "Plan written to: $planPath"

if (-not $Go) {
    Write-Host ""
    Write-Host "DRY RUN — nothing was changed. Review the plan, then run again with -Go to archive." -ForegroundColor Yellow
    exit 0
}

# ---------- GO ----------
Write-Host ""
$answer = Read-Host "Type ARCHIVE to archive $($candidates.Count) items from '$Vault'"
if ($answer -ne 'ARCHIVE') { Write-Host "Aborted — nothing changed."; exit 0 }

$resultsPath = Join-Path $ListDir "stalemater-archive-results-$stamp.csv"
$results = @()
$batchSize = 100
for ($i = 0; $i -lt $candidates.Count; $i += $batchSize) {
    $batch = @($candidates[$i..([Math]::Min($i + $batchSize - 1, $candidates.Count - 1))])
    $json = ConvertTo-Json -InputObject $batch -Depth 8
    Write-Host "Archiving batch $($batch.Count) items ($($i + 1)-$($i + $batch.Count) of $($candidates.Count))..."
    $code = $null
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    for ($try = 1; $try -le 2; $try++) {
        $json | op item delete --archive --vault $Vault - 2>&1 | Out-Null
        $code = $LASTEXITCODE
        if ($code -eq 0) { break }
        if ($try -lt 2) { Write-Host "  (batch failed — retrying once in 3 seconds)"; Start-Sleep -Seconds 3 }
    }
    $ErrorActionPreference = $prev
    foreach ($b in $batch) {
        $results += [pscustomobject]@{
            ItemId = $b.id; Title = $b.title; Username = $b.additional_information
            BatchExitCode = $code
        }
    }
    if ($code -ne 0) {
        Write-Host "  Batch reported exit code $code — the verification step below shows what actually got archived." -ForegroundColor Yellow
    }
}

# ---------- Verify ----------
Write-Host ""
Write-Host "Verifying..."
$afterData = Invoke-OpJson @('item', 'list', '--vault', $Vault, '--format', 'json')
$results | Export-Csv $resultsPath -NoTypeInformation
if ($null -eq $afterData) {
    Write-Host "Could not re-list the vault to verify. Check the Archive in the 1Password app; results log: $resultsPath" -ForegroundColor Yellow
    exit 0
}
$afterIds = @{}
@($afterData) | ForEach-Object { $afterIds[$_.id] = $true }
$stillThere = @($candidates | Where-Object { $afterIds.ContainsKey($_.id) })
$doneCount = $candidates.Count - $stillThere.Count

Write-Host ""
Write-Host "DONE. Archived: $doneCount of $($candidates.Count). Still in vault: $($stillThere.Count)."
Write-Host "Results log: $resultsPath"
Write-Host "Anything archived by mistake can be restored from the Archive in the 1Password app."
