# Mega Life Launcher - signs pc.json: writes pc.json.sig next to it. Run it every time pc.json changes,
# then upload BOTH files to GitHub (MegaLife-pc-Launcher-verison). Without a valid pc.json.sig the
# launchers refuse the file list and download nothing.
#   powershell -ExecutionPolicy Bypass -File tools\sign-manifest.ps1 release\pc.json
param(
    [Parameter(Mandatory = $true)][string]$Manifest,
    [string]$KeyFile = (Join-Path $env:USERPROFILE 'MegaLife-signing\pcjson_private_key.xml')
)
$ErrorActionPreference = 'Stop'
$Manifest = (Resolve-Path $Manifest).Path
if (-not (Test-Path $KeyFile)) { throw "Private key not found: $KeyFile (run tools\new-signing-key.ps1 once)." }

# same canonical bytes as ManifestSignature.Canonical: no BOM, no CR, no trailing whitespace
$raw = [IO.File]::ReadAllBytes($Manifest)
$start = 0
if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { $start = 3 }
$list = New-Object System.Collections.Generic.List[byte]
for ($i = $start; $i -lt $raw.Length; $i++) { if ($raw[$i] -ne 13) { $list.Add($raw[$i]) } }
while ($list.Count -gt 0 -and ($list[$list.Count - 1] -eq 10 -or $list[$list.Count - 1] -eq 32 -or $list[$list.Count - 1] -eq 9)) { $list.RemoveAt($list.Count - 1) }
$canon = $list.ToArray()

# refuse a pc.json that would make launchers download something without a SHA-256
$text = [Text.Encoding]::UTF8.GetString($canon)
$m = $text | ConvertFrom-Json
$problems = @()
function Need($name, $entry) {
    if ($null -eq $entry) { return }
    if ($entry.url -and $entry.url -notmatch '^\s*$') {
        if ($entry.url -notmatch '^https://') { $script:problems += "$name.url is not https" }
        if ($entry.url -match 'mediafire\.com') { $script:problems += "$name.url is on MediaFire (refused by the launcher: use cdn.mega-life.top or a GitHub release)" }
        if ($entry.sha256 -notmatch '^[0-9a-fA-F]{64}$') { $script:problems += "$name has no sha256 (Get-FileHash -Algorithm SHA256 <file>)" }
    }
    if ($entry.mirror -and $entry.mirror -match 'mediafire\.com') { $script:problems += "$name.mirror is on MediaFire (remove it or use a GitHub release)" }
}
Need 'launcher' $m.launcher
Need 'early_launcher' $m.early_launcher
Need 'pack' $m.pack
Need 'base' $m.base
if ($m.tiers) { foreach ($t in $m.tiers) { if ($t.enabled) { Need ("tiers[" + $t.id + "]") $t } } }
if ($problems.Count -gt 0) { $problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }; throw "pc.json NOT signed: fix the lines above first." }

$csp = New-Object System.Security.Cryptography.CspParameters
$csp.ProviderType = 24
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider($csp)
$rsa.PersistKeyInCsp = $false
$rsa.FromXmlString([IO.File]::ReadAllText($KeyFile))
$sha = [System.Security.Cryptography.SHA256]::Create()
$hash = $sha.ComputeHash($canon)
$oid = [System.Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256')
$sig = $rsa.SignHash($hash, $oid)
if (-not $rsa.VerifyHash($hash, $oid, $sig)) { throw "signature check failed" }
$rsa.Dispose()
[IO.File]::WriteAllText($Manifest + '.sig', [Convert]::ToBase64String($sig), (New-Object System.Text.ASCIIEncoding))
Write-Host "Signed: $Manifest.sig  (upload pc.json AND pc.json.sig)"
