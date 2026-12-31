# ==============================================================================
# Antigravity Multi-Account & Multi-Instance Switcher (agys)
# Centralized MyEnv Module - Full Isolation Architecture
# ==============================================================================

# Win32 Credential Manager P/Invoke Helper (UTF-8 Compatible)
$agyVaultDefinition = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public class AgyCredVault {
    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredRead(string target, int type, int reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredWrite([In] ref CREDENTIAL userCredential, [In] uint flags);

    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredDelete(string target, int type, int reservedFlag);

    [DllImport("advapi32.dll", EntryPoint = "CredFree", SetLastError = true)]
    public static extern void CredFree(IntPtr cred);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL {
        public int Flags;
        public int Type;
        public string TargetName;
        public string Comment;
        public long LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist;
        public int AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    public static string Read(string target) {
        IntPtr p;
        if (!CredRead(target, 1, 0, out p)) return null;
        try {
            var c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            if (c.CredentialBlobSize <= 0 || c.CredentialBlob == IntPtr.Zero) return string.Empty;
            byte[] b = new byte[c.CredentialBlobSize];
            Marshal.Copy(c.CredentialBlob, b, 0, c.CredentialBlobSize);
            if (b.Length >= 2 && b[1] == 0) {
                return Encoding.Unicode.GetString(b);
            }
            return Encoding.UTF8.GetString(b);
        } finally {
            CredFree(p);
        }
    }

    public static bool Write(string target, string userName, string password) {
        if (password == null) password = string.Empty;
        byte[] blob = Encoding.UTF8.GetBytes(password);
        IntPtr blobPtr = Marshal.AllocHGlobal(blob.Length);
        try {
            Marshal.Copy(blob, 0, blobPtr, blob.Length);
            CREDENTIAL cred = new CREDENTIAL();
            cred.Type = 1; // Generic
            cred.TargetName = target;
            cred.UserName = userName;
            cred.CredentialBlobSize = blob.Length;
            cred.CredentialBlob = blobPtr;
            cred.Persist = 2; // Local machine
            return CredWrite(ref cred, 0);
        } finally {
            Marshal.FreeHGlobal(blobPtr);
        }
    }

    public static bool Delete(string target) {
        return CredDelete(target, 1, 0);
    }
}
'@

if (-not ('AgyCredVault' -as [type])) {
    $helpersDll = Join-Path $PSScriptRoot "MyEnv.Helpers.dll"
    if (-not (Test-Path -LiteralPath $helpersDll)) {
        $helpersDll = "$env:USERPROFILE\Documents\myenv\powershell\MyEnv.Helpers.dll"
    }
    if (Test-Path -LiteralPath $helpersDll) {
        [System.Reflection.Assembly]::LoadFrom($helpersDll) | Out-Null
    }
}
if (-not ('AgyCredVault' -as [type])) {
    Add-Type -TypeDefinition $agyVaultDefinition -Language CSharp
}

# Load modular complete credential & session isolation engine (legacy + unified + concurrency)
$agyCredIsoPath = Join-Path $PSScriptRoot "antigravity-cred-isolation.ps1"
if (-not (Test-Path -LiteralPath $agyCredIsoPath)) {
    $agyCredIsoPath = "$env:USERPROFILE\Documents\myenv\powershell\antigravity-cred-isolation.ps1"
}
if (Test-Path -LiteralPath $agyCredIsoPath) {
    . $agyCredIsoPath
}

function Initialize-AgyInstance {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Index
    )

    $realUserProfile = Get-AgyRealUserProfile
    $instancesRoot = Join-Path $realUserProfile ".gemini\instances"
    $instanceDir = Join-Path $instancesRoot "agy$Index"
    $geminiDir = Join-Path $instanceDir ".gemini"
    $cliDir = Join-Path $geminiDir "antigravity-cli"
    $convDir = Join-Path $cliDir "conversations"
    $tokensDir = Join-Path $realUserProfile ".gemini\tokens"
    $legacyToken = Join-Path $tokensDir "agy$Index.token"
    $instanceToken = Join-Path $instanceDir "token.json"
    $legacyUnifiedToken = Join-Path $tokensDir "agy$Index.unified.token"
    $instanceUnifiedToken = Join-Path $instanceDir "token-unified.json"

    $isNew = $false
    if (-not (Test-Path -LiteralPath $instanceDir)) {
        $isNew = $true
        Write-Host "[agy$Index] First-time setup: Initializing isolated environment for agy$Index..." -ForegroundColor Yellow
        New-Item -ItemType Directory -Path $convDir -Force | Out-Null

        # Link SSH directory for shared Git/SSH keys
        $realSsh = Join-Path $realUserProfile ".ssh"
        $instanceSsh = Join-Path $instanceDir ".ssh"
        if ((Test-Path -LiteralPath $realSsh) -and (-not (Test-Path -LiteralPath $instanceSsh))) {
            cmd /c "mklink /J `"$instanceSsh`" `"$realSsh`"" 2>$null | Out-Null
        }

        # Link global myenv config (rules, skills, MCP configuration)
        $myenvConfig = Join-Path $realUserProfile "Documents\myenv\gemini"
        $instanceConfig = Join-Path $geminiDir "config"
        if ((Test-Path -LiteralPath $myenvConfig) -and (-not (Test-Path -LiteralPath $instanceConfig))) {
            cmd /c "mklink /J `"$instanceConfig`" `"$myenvConfig`"" 2>$null | Out-Null
        }

        # Seed settings.json from global template if available
        $globalSettings = Join-Path $realUserProfile ".gemini\antigravity-cli\settings.json"
        $instanceSettings = Join-Path $cliDir "settings.json"
        if ((Test-Path -LiteralPath $globalSettings) -and (-not (Test-Path -LiteralPath $instanceSettings))) {
            Copy-Item -LiteralPath $globalSettings -Destination $instanceSettings -Force -ErrorAction SilentlyContinue
        }

        Write-Host "[agy$Index] Created isolated .gemini profile at: $instanceDir" -ForegroundColor Green
    }

    # Automatically migrate legacy/mirrored tokens if present
    if ((-not (Test-Path -LiteralPath $instanceToken)) -and (Test-Path -LiteralPath $legacyToken)) {
        Copy-Item -LiteralPath $legacyToken -Destination $instanceToken -Force -ErrorAction SilentlyContinue
    }
    if ((-not (Test-Path -LiteralPath $instanceUnifiedToken)) -and (Test-Path -LiteralPath $legacyUnifiedToken)) {
        Copy-Item -LiteralPath $legacyUnifiedToken -Destination $instanceUnifiedToken -Force -ErrorAction SilentlyContinue
    }

    return [PSCustomObject]@{
        InstanceDir          = $instanceDir
        InstanceToken        = $instanceToken
        LegacyToken          = $legacyToken
        InstanceUnifiedToken = $instanceUnifiedToken
        LegacyUnifiedToken   = $legacyUnifiedToken
        IsNew                = $isNew
    }
}

function Invoke-AgyIsolatedSlot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SlotName,
        [string[]]$ArgsList
    )

    $isMain = ($SlotName -ieq 'main' -or $SlotName -ieq 'agy')
    $displaySlot = if ($isMain) { "agy" } else { $SlotName }

    if (-not $isMain -and $SlotName -match '^agy(\d+)$') {
        [void](Initialize-AgyInstance -Index ([int]$Matches[1]))
    }

    $paths = Get-AgySlotPaths -SlotName $SlotName
    $agyExe = Resolve-AgyExecutable

    # Parse explicit login or logout requests
    $isLoginRequest = $false
    $isLogoutRequest = $false
    $filteredArgs = @()

    if ($null -ne $ArgsList) {
        foreach ($arg in $ArgsList) {
            if ($arg -in @('login', '--login', '-login', '/login', 'auth', '--auth', '-auth', 'reauth', '--reauth')) {
                $isLoginRequest = $true
                continue
            }
            if ($arg -in @('logout', '--logout', '-logout', '/logout', 'clear', '--clear', '-clear', 'reset', '--reset')) {
                $isLogoutRequest = $true
                continue
            }
            $filteredArgs += $arg
        }
    }

    # =========================================================================
    # CASE 1: Logout / Reset
    # =========================================================================
    if ($isLogoutRequest) {
        $existing = Get-AgySlotCredentials -SlotName $SlotName
        $slotEmail = $existing.Email
        Clear-AgySlotCredentials -SlotName $SlotName

        # Clear active Credential Manager entries ONLY if they belong to this slot
        Invoke-WithAgyCredMutex -Action {
            $state = Read-AgyCredState
            $live = Read-AgyLiveCredSnapshot
            $ownsLive = ($state.OwnerSlot -ieq $paths.SlotName) -or ($slotEmail -and $live.Email -and ($live.Email -ieq $slotEmail))
            if ($ownsLive) {
                Apply-AgyCredSnapshot -UnifiedToken $null -LegacyToken $null -UnifiedMarkerPath $paths.UnifiedMarker
                if ($state.OwnerSlot -ieq $paths.SlotName) {
                    $state.OwnerSlot = ""
                    $state.OwnerEmail = ""
                    $state.Generation = [long]$state.Generation + 1
                    Write-AgyCredState -State $state
                }
            }
        } | Out-Null

        Write-Host "[$displaySlot] Logged out successfully. Isolated credentials cleared." -ForegroundColor Green
        Write-Host "[$displaySlot] Run '$displaySlot login' to connect a Google Account." -ForegroundColor Cyan
        $global:LASTEXITCODE = 0
        return
    }

    # For 'main' on very first run after upgrade, adopt existing global credential if main has none yet
    $creds = Get-AgySlotCredentials -SlotName $SlotName
    if ($isMain -and -not $creds.HasAny -and -not $isLoginRequest) {
        $liveBootstrap = Read-AgyLiveCredSnapshot
        if ($liveBootstrap.HasAny) {
            Save-AgySlotCredentials -SlotName "main" -UnifiedToken $liveBootstrap.Unified -LegacyToken $liveBootstrap.Legacy
            $creds = Get-AgySlotCredentials -SlotName "main"
        }
    }

    # =========================================================================
    # CASE 2: Explicit Login or Unconfigured Slot
    # =========================================================================
    if ($isLoginRequest -or -not $creds.HasAny) {
        if ($isLoginRequest) {
            Write-Host "[$displaySlot] Re-authentication requested." -ForegroundColor Yellow
        } else {
            Write-Host "[$displaySlot] Slot is not configured with a Google Account yet." -ForegroundColor Yellow
        }
        Write-Host "[$displaySlot] Opening Antigravity CLI for isolated Google Authentication..." -ForegroundColor Cyan
        Write-Host "[$displaySlot] >>> IMPORTANT: In your browser, choose 'Use another account' to connect the distinct Gmail for $displaySlot! <<<" -ForegroundColor Magenta

        $scope = Enter-AgyCredentialScope -SlotName $SlotName -ClearForLogin
        $savedEnv = Save-AndClearAgySessionEnv
        $exitInfo = $null
        try {
            $env:USERPROFILE = $paths.ProfileDir
            $env:HOME        = $paths.ProfileDir
            if ($isLoginRequest) {
                if ($filteredArgs.Count -gt 0) {
                    & $agyExe login @filteredArgs
                } else {
                    & $agyExe login
                }
            } else {
                if ($filteredArgs.Count -gt 0) {
                    & $agyExe @filteredArgs
                } else {
                    & $agyExe
                }
            }
            $global:LASTEXITCODE = $LASTEXITCODE
        } finally {
            Restore-AgySessionEnv -SavedEnv $savedEnv
            $exitInfo = Exit-AgyCredentialScope -Scope $scope
        }

        $updatedCreds = Get-AgySlotCredentials -SlotName $SlotName
        if ($updatedCreds.HasAny) {
            $newEmail = $updatedCreds.Email
            $authTag  = $updatedCreds.AuthType

            # Check for duplicate accounts across other slots (including main)
            $otherDupes = @()
            $realProfile = Get-AgyRealUserProfile
            $checkSlots = @("main")
            $parentInstances = Join-Path $realProfile ".gemini\instances"
            if (Test-Path -LiteralPath $parentInstances) {
                Get-ChildItem -LiteralPath $parentInstances -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                    if ($_.Name -match '^agy\d+$') { $checkSlots += $_.Name }
                }
            }
            foreach ($other in $checkSlots) {
                if ($other -ieq $paths.SlotName) { continue }
                $oc = Get-AgySlotCredentials -SlotName $other
                if ($oc.Email -and $newEmail -and ($oc.Email -ieq $newEmail)) {
                    $otherDupes += (if ($other -ieq 'main') { 'agy' } else { $other })
                }
            }

            if ($newEmail) {
                if ($otherDupes.Count -gt 0) {
                    Write-Host "`n[!] WARNING: Account $newEmail is ALREADY linked to: $($otherDupes -join ', ')!" -ForegroundColor Yellow
                    Write-Host "    To keep $displaySlot completely separate, run '$displaySlot login' and pick a different Google Account.`n" -ForegroundColor Yellow
                } else {
                    Write-Host "[$displaySlot] Linked successfully to unique account: $newEmail ($authTag)" -ForegroundColor Green
                }
            } else {
                Write-Host "[$displaySlot] Session token captured and stored successfully ($authTag)." -ForegroundColor Green
            }
        } else {
            Write-Warning "[$displaySlot] No session token was detected in Credential Manager after exit."
        }
        return
    }

    # =========================================================================
    # CASE 3: Normal Execution with Isolated Credentials (Unified + Legacy)
    # =========================================================================
    if ($creds.Email -and -not $isMain) {
        Write-Host "[$displaySlot] Account: $($creds.Email) ($($creds.AuthType))" -ForegroundColor Cyan
    }

    $scope = Enter-AgyCredentialScope -SlotName $SlotName
    $savedEnv = Save-AndClearAgySessionEnv
    try {
        $env:USERPROFILE = $paths.ProfileDir
        $env:HOME        = $paths.ProfileDir

        if ($MyInvocation.ExpectingInput) {
            $input | & $agyExe @filteredArgs
        } else {
            if ($filteredArgs.Count -gt 0) {
                & $agyExe @filteredArgs
            } else {
                & $agyExe
            }
        }
        $global:LASTEXITCODE = $LASTEXITCODE
    } finally {
        Restore-AgySessionEnv -SavedEnv $savedEnv
        [void](Exit-AgyCredentialScope -Scope $scope)
    }
}

function Invoke-AgyInstance {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Index,
        [string[]]$ArgsList
    )
    Invoke-AgyIsolatedSlot -SlotName "agy$Index" -ArgsList $ArgsList
}

function global:agy {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        $RemainingArgs
    )
    $argArr = @()
    if ($null -ne $RemainingArgs) {
        $argArr = @($RemainingArgs | ForEach-Object { [string]$_ })
    }
    Invoke-AgyIsolatedSlot -SlotName "main" -ArgsList $argArr
}

# ==============================================================================
# Overview & Management Function: agys
# ==============================================================================

function Get-AgyInstanceList {
    $realUserProfile = Get-AgyRealUserProfile
    $instancesRoot = Join-Path $realUserProfile ".gemini\instances"
    $tokensDir = Join-Path $realUserProfile ".gemini\tokens"

    $slots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if (Test-Path -LiteralPath $instancesRoot) {
        Get-ChildItem -LiteralPath $instancesRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Name -match '^agy(\d+)$') { $slots.Add($_.Name) | Out-Null }
        }
    }
    if (Test-Path -LiteralPath $tokensDir) {
        Get-ChildItem -LiteralPath $tokensDir -Filter "*.token" -ErrorAction SilentlyContinue | ForEach-Object {
            $base = $_.Name -replace '\.unified\.token$', '' -replace '\.token$', ''
            if ($base -match '^agy(\d+)$') { $slots.Add($base) | Out-Null }
        }
    }

    $sortedSlots = @("main") + @($slots | Sort-Object { if ($_ -match '^agy(\d+)$') { [int]$Matches[1] } else { 999999 } })

    $items = @()
    $emailCounts = @{}

    foreach ($slot in $sortedSlots) {
        $creds = Get-AgySlotCredentials -SlotName $slot
        # For 'main' before first explicit save, preview live Credential Manager email without modifying state
        $email = $creds.Email
        $authType = $creds.AuthType
        if ($slot -ieq 'main' -and -not $creds.HasAny) {
            $livePreview = Read-AgyLiveCredSnapshot
            if ($livePreview.HasAny) {
                $email = $livePreview.Email
                $authType = if ($livePreview.Unified) { "Unified*" } else { "Legacy*" }
            }
        }

        if ($email) {
            $ek = $email.ToLowerInvariant()
            if (-not $emailCounts.ContainsKey($ek)) { $emailCounts[$ek] = 0 }
            $emailCounts[$ek]++
        }

        $sessionsCount = 0
        $convDir = Join-Path $creds.Paths.CliDir "conversations"
        if (Test-Path -LiteralPath $convDir) {
            $sessionsCount = (Get-ChildItem -LiteralPath $convDir -Filter "*.db" -ErrorAction SilentlyContinue).Count
        }

        $created = "-"
        if ($slot -ine 'main' -and (Test-Path -LiteralPath $creds.Paths.ProfileDir)) {
            $created = (Get-Item -LiteralPath $creds.Paths.ProfileDir).CreationTime.ToString("yyyy-MM-dd HH:mm")
        } elseif ($slot -ieq 'main') {
            $created = "(default)"
        }

        $status = "Needs Login"
        if ($email) {
            $status = "Active"
        } elseif ($creds.HasAny) {
            $status = "Legacy/NoEmail"
        }

        $items += [PSCustomObject]@{
            Slot     = if ($slot -ieq 'main') { 'agy' } else { $slot }
            Email    = if ($email) { $email } else { "-" }
            Auth     = $authType
            Sessions = $sessionsCount
            Status   = $status
            Created  = $created
            RawEmail = $email
        }
    }

    $hasDuplicates = $false
    $results = @()
    foreach ($it in $items) {
        $dupeFlag = "-"
        if ($it.RawEmail) {
            $ek = $it.RawEmail.ToLowerInvariant()
            if ($emailCounts[$ek] -gt 1) {
                $dupeFlag = "[!] Shared ($($emailCounts[$ek]) slots)"
                $hasDuplicates = $true
            }
        }
        $results += [PSCustomObject]@{
            Slot      = $it.Slot
            Email     = $it.Email
            Auth      = $it.Auth
            Sessions  = $it.Sessions
            Status    = $it.Status
            Duplicate = $dupeFlag
            Created   = $it.Created
        }
    }

    Write-Host "`n==========================================================================================" -ForegroundColor Cyan
    Write-Host "                    Antigravity Multi-Instance & Account Manager (agys)                    " -ForegroundColor Cyan
    Write-Host "==========================================================================================" -ForegroundColor Cyan

    if ($results.Count -eq 0) {
        Write-Host "No agy instances initialized yet. Type 'agy1' or 'agy2' to create your first instance.`n" -ForegroundColor Yellow
    } else {
        $results | Format-Table -AutoSize
    }

    if ($hasDuplicates) {
        Write-Host "[!] Warning: Multiple slots are using the exact same Google Account." -ForegroundColor Yellow
        Write-Host "    To separate them with distinct accounts, run: agy<N> login (e.g. 'agy2 login') and choose 'Use another account'.`n" -ForegroundColor Gray
    }

    Write-Host "Quick Commands:" -ForegroundColor Gray
    Write-Host "  agy<N>             : Run instance <N> (e.g. agy1, agy2, agy100)" -ForegroundColor Gray
    Write-Host "  agy<N> login       : Sign in with a distinct Google Account for slot <N>" -ForegroundColor Gray
    Write-Host "  agy<N> logout      : Disconnect account from slot <N>" -ForegroundColor Gray
    Write-Host "  agys -l            : List all instances, accounts, and session counts" -ForegroundColor Gray
    Write-Host "  agys -u [<N>]      : Display 5-hour and weekly usage quotas with progress bar" -ForegroundColor Gray
    Write-Host "  agys rm <N>        : Delete instance folder and credentials for slot <N>`n" -ForegroundColor Gray
}

function Get-AgyProgressBar {
    param([int]$pct, [int]$barWidth = 10)
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }
    $filled = [int][Math]::Round(($pct / 100.0) * $barWidth)
    $empty = $barWidth - $filled
    $fillChar = [char]0x2588
    $emptyChar = [char]0x2591
    $bar = ([string]$fillChar * $filled) + ([string]$emptyChar * $empty)
    return "[$bar] $pct%"
}

function Format-AgyResetTime {
    param([string]$isoStr)
    if ([string]::IsNullOrWhiteSpace($isoStr)) { return "-" }
    try {
        $dto = [DateTimeOffset]::Parse($isoStr)
        $local = $dto.LocalDateTime
        $now = [DateTime]::Now
        if ($local.Date -eq $now.Date) {
            return "Today " + $local.ToString("HH:mm")
        } elseif ($local.Date -eq $now.AddDays(1).Date) {
            return "Tomorrow " + $local.ToString("HH:mm")
        } else {
            return $local.ToString("MMM dd HH:mm")
        }
    } catch {
        return $isoStr
    }
}

function Get-AgyUsageReport {
    param(
        [string]$TargetSlot,
        [switch]$Force
    )

    $realUserProfile = Get-AgyRealUserProfile
    $instancesRoot = Join-Path $realUserProfile ".gemini\instances"
    $tokensDir = Join-Path $realUserProfile ".gemini\tokens"
    $agyExe = Resolve-AgyExecutable

    $slots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (Test-Path -LiteralPath $instancesRoot) {
        Get-ChildItem -LiteralPath $instancesRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Name -match '^agy(\d+)$') { $slots.Add($_.Name) | Out-Null }
        }
    }
    if (Test-Path -LiteralPath $tokensDir) {
        Get-ChildItem -LiteralPath $tokensDir -Filter "*.token" -ErrorAction SilentlyContinue | ForEach-Object {
            $base = $_.Name -replace '\.unified\.token$', '' -replace '\.token$', ''
            if ($base -match '^agy(\d+)$') { $slots.Add($base) | Out-Null }
        }
    }

    $sortedSlots = @("main") + @($slots | Sort-Object { if ($_ -match '^agy(\d+)$') { [int]$Matches[1] } else { 999999 } })

    if (-not [string]::IsNullOrWhiteSpace($TargetSlot)) {
        $filterSlot = if ($TargetSlot -match '^(main|default|agy)$') { "main" } elseif ($TargetSlot -match '^\d+$') { "agy$TargetSlot" } else { $TargetSlot.ToLowerInvariant() }
        $sortedSlots = @($sortedSlots | Where-Object { $_.ToLowerInvariant() -eq $filterSlot })
        if (-not $sortedSlots -or $sortedSlots.Count -eq 0) {
            Write-Host "[!] Slot not found: $TargetSlot" -ForegroundColor Yellow
            return
        }
    }

    # Load persistent disk cache
    $cacheFile = Join-Path $tokensDir ".usage_cache.json"
    $diskCache = @{}
    if (Test-Path -LiteralPath $cacheFile) {
        try {
            $rawCache = Get-Content -LiteralPath $cacheFile -Raw -ErrorAction SilentlyContinue
            if ($rawCache) {
                $parsedObj = $rawCache | ConvertFrom-Json
                if ($parsedObj) {
                    foreach ($prop in $parsedObj.PSObject.Properties) {
                        $diskCache[$prop.Name] = $prop.Value
                    }
                }
            }
        } catch {}
    }

    $nowEpoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $cacheTTL = 300 # 5 minutes TTL
    $sessionCache = @{}

    Write-Host "`nFetching Antigravity accounts quota usage..." -ForegroundColor Cyan

    $tableRows = @()
    foreach ($slot in $sortedSlots) {
        $displaySlot = if ($slot -ieq 'main') { 'agy' } else { $slot }
        $creds = Get-AgySlotCredentials -SlotName $slot
        if ($slot -ieq 'main' -and -not $creds.HasAny) {
            $liveBootstrap = Read-AgyLiveCredSnapshot
            if ($liveBootstrap.HasAny) {
                Save-AgySlotCredentials -SlotName "main" -UnifiedToken $liveBootstrap.Unified -LegacyToken $liveBootstrap.Legacy
                $creds = Get-AgySlotCredentials -SlotName "main"
            }
        }

        $email = $creds.Email
        if (-not $creds.HasAny -or -not $email) {
            $tableRows += [PSCustomObject]@{
                Slot              = $displaySlot
                Email             = if ($email) { $email } else { "-" }
                '5h (Gemini)'     = "[!] Needs Login"
                'Reset 5h'        = "-"
                'Weekly (Gemini)' = "[!] Needs Login"
                'Reset Wk'        = "-"
                'Claude/GPT'      = "-"
            }
            continue
        }

        $cacheKey = $email.ToLowerInvariant()
        $parsedUsage = $null

        if ($sessionCache.ContainsKey($cacheKey)) {
            $parsedUsage = $sessionCache[$cacheKey]
            Write-Host "  -> $email ($displaySlot): Reusing quota from this session" -ForegroundColor DarkGray
        } elseif (-not $Force -and $diskCache.ContainsKey($cacheKey)) {
            $entry = $diskCache[$cacheKey]
            if ($entry.Timestamp -and (($nowEpoch - $entry.Timestamp) -lt $cacheTTL)) {
                $parsedUsage = $entry
                $sessionCache[$cacheKey] = $entry
                $ageMin = [int][Math]::Max(0, [Math]::Round(($nowEpoch - $entry.Timestamp) / 60))
                Write-Host "  -> $email ($displaySlot): Cached (${ageMin}m ago)" -ForegroundColor DarkGray
            }
        }

        if (-not $parsedUsage) {
            Write-Host "  -> Querying $email ($displaySlot)... " -NoNewline -ForegroundColor Gray

            $scope = Enter-AgyCredentialScope -SlotName $slot -StartupHoldMs 1000
            $stdout = ""
            $stderr = ""
            try {
                $pinfo = New-Object System.Diagnostics.ProcessStartInfo
                $pinfo.FileName = $agyExe
                $pinfo.Arguments = "usage --json"
                $pinfo.RedirectStandardOutput = $true
                $pinfo.RedirectStandardError = $true
                $pinfo.UseShellExecute = $false
                $pinfo.CreateNoWindow = $true
                $pinfo.WorkingDirectory = $env:TEMP
                $pinfo.EnvironmentVariables["USERPROFILE"] = $creds.Paths.ProfileDir
                $pinfo.EnvironmentVariables["HOME"]        = $creds.Paths.ProfileDir
                foreach ($v in $script:AgySanitizeEnvVars) {
                    if ($pinfo.EnvironmentVariables.ContainsKey($v)) {
                        $pinfo.EnvironmentVariables.Remove($v)
                    }
                }
                $proc = [System.Diagnostics.Process]::Start($pinfo)
                $stdout = $proc.StandardOutput.ReadToEnd()
                $stderr = $proc.StandardError.ReadToEnd()
                if (-not $proc.WaitForExit(20000)) {
                    try { $proc.Kill() } catch {}
                    $stderr += "`ntimed out"
                }
            } catch {
                $stderr += "`n" + $_.Exception.Message
            } finally {
                [void](Exit-AgyCredentialScope -Scope $scope)
            }

            $combined = ($stdout + "`n" + $stderr)
            $pInfo = [PSCustomObject]@{
                Timestamp     = $nowEpoch
                Gemini5hPct   = $null
                Gemini5hReset = "-"
                GeminiWkPct   = $null
                GeminiWkReset = "-"
                Claude5hPct   = $null
                ClaudeWkPct   = $null
                ErrorMsg      = $null
            }

            $jsonParsed = $null
            try {
                if (-not [string]::IsNullOrWhiteSpace($stdout)) {
                    $jsonParsed = $stdout.Trim() | ConvertFrom-Json -ErrorAction SilentlyContinue
                }
            } catch {}

            if ($jsonParsed -and $jsonParsed.command -and $jsonParsed.command.data -and $jsonParsed.command.data.groups) {
                foreach ($grp in $jsonParsed.command.data.groups) {
                    foreach ($b in $grp.buckets) {
                        $pct = [int][Math]::Round(([double]$b.remaining_fraction) * 100)
                        $rst = if ($b.reset_time) { Format-AgyResetTime ([string]$b.reset_time) } else { "-" }
                        if ($grp.name -like "*Gemini*") {
                            if ($b.window -eq "5h") {
                                $pInfo.Gemini5hPct = $pct
                                $pInfo.Gemini5hReset = $rst
                            } elseif ($b.window -eq "weekly") {
                                $pInfo.GeminiWkPct = $pct
                                $pInfo.GeminiWkReset = $rst
                            }
                        } elseif ($grp.name -like "*Claude*") {
                            if ($b.window -eq "5h") { $pInfo.Claude5hPct = $pct }
                            elseif ($b.window -eq "weekly") { $pInfo.ClaudeWkPct = $pct }
                        }
                    }
                }
            } elseif ($combined -match "Eligibility check failed|not eligible") {
                $pInfo.ErrorMsg = "[!] Not Eligible"
                Write-Host "Not Eligible" -ForegroundColor Yellow
            } elseif ($combined -match "Authentication required|not logged into|sign in|auth") {
                $pInfo.ErrorMsg = "[!] Needs Login"
                Write-Host "Needs Login" -ForegroundColor Yellow
            } elseif ($combined -match "timeout|timed out") {
                $pInfo.ErrorMsg = "[!] Timeout"
                Write-Host "Timeout" -ForegroundColor Yellow
            } else {
                $textBody = if ($jsonParsed -and $jsonParsed.response) { [string]$jsonParsed.response } else { $combined }
                foreach ($l in ($textBody -split "`r?`n")) {
                    $parts = $l -split "`t"
                    if ($parts.Count -ge 3) {
                        $fam = $parts[0].Trim()
                        $lim = $parts[1].Trim()
                        $pct = [int]($parts[2] -replace '[^\d]', '')
                        $rst = if ($parts.Count -ge 4) { $parts[3].Trim() } else { "" }

                        if ($fam -like "*Gemini*") {
                            if ($lim -like "*Five Hour*") {
                                $pInfo.Gemini5hPct = $pct
                                $pInfo.Gemini5hReset = Format-AgyResetTime $rst
                            } elseif ($lim -like "*Weekly*") {
                                $pInfo.GeminiWkPct = $pct
                                $pInfo.GeminiWkReset = Format-AgyResetTime $rst
                            }
                        } elseif ($fam -like "*Claude*") {
                            if ($lim -like "*Five Hour*") { $pInfo.Claude5hPct = $pct }
                            elseif ($lim -like "*Weekly*") { $pInfo.ClaudeWkPct = $pct }
                        }
                    }
                }
            }

            if (-not $pInfo.ErrorMsg) {
                if ($pInfo.Gemini5hPct -ne $null -or $pInfo.GeminiWkPct -ne $null) {
                    Write-Host "Done (5h: $($pInfo.Gemini5hPct)%, Wk: $($pInfo.GeminiWkPct)%)" -ForegroundColor Green
                } else {
                    $pInfo.ErrorMsg = "[!] No Data"
                    Write-Host "No Data" -ForegroundColor DarkGray
                }
            }

            $diskCache[$cacheKey] = $pInfo
            $sessionCache[$cacheKey] = $pInfo
            $parsedUsage = $pInfo
        }

        if ($parsedUsage.ErrorMsg) {
            $tableRows += [PSCustomObject]@{
                Slot              = $displaySlot
                Email             = $email
                '5h (Gemini)'     = $parsedUsage.ErrorMsg
                'Reset 5h'        = "-"
                'Weekly (Gemini)' = $parsedUsage.ErrorMsg
                'Reset Wk'        = "-"
                'Claude/GPT'      = "-"
            }
        } else {
            $g5hStr = if ($parsedUsage.Gemini5hPct -ne $null) { Get-AgyProgressBar $parsedUsage.Gemini5hPct } else { "-" }
            $gWkStr = if ($parsedUsage.GeminiWkPct -ne $null) { Get-AgyProgressBar $parsedUsage.GeminiWkPct } else { "-" }
            $cStr   = if ($parsedUsage.Claude5hPct -ne $null) { Get-AgyProgressBar $parsedUsage.Claude5hPct } else { "-" }

            $tableRows += [PSCustomObject]@{
                Slot              = $displaySlot
                Email             = $email
                '5h (Gemini)'     = $g5hStr
                'Reset 5h'        = $parsedUsage.Gemini5hReset
                'Weekly (Gemini)' = $gWkStr
                'Reset Wk'        = $parsedUsage.GeminiWkReset
                'Claude/GPT'      = $cStr
            }
        }
    }

    # Save persistent disk cache
    try {
        $diskCache | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $cacheFile -Encoding UTF8 -Force
    } catch {}

    Write-Host "`n==========================================================================================================" -ForegroundColor Cyan
    Write-Host "                            Antigravity Accounts Usage & Quotas (agys -u)                                " -ForegroundColor Cyan
    Write-Host "==========================================================================================================" -ForegroundColor Cyan
    $tableRows | Format-Table -AutoSize
    Write-Host "[Tip] Data cached for 5 mins. Use 'agys usage -f' to force reload, or 'agys usage <N>' to test a single slot.`n" -ForegroundColor DarkGray
}

function Get-AgySessionList {
    param(
        [string]$TargetSlot,
        [int]$Limit = 25,
        [switch]$All,
        [switch]$NoPrompt
    )

    $realUserProfile = [Environment]::GetFolderPath('UserProfile')
    $instancesRoot = Join-Path $realUserProfile ".gemini\instances"

    $normalizedFilter = $null
    if (-not [string]::IsNullOrWhiteSpace($TargetSlot)) {
        if ($TargetSlot -match '^(main|default|agy)$') {
            $normalizedFilter = 'agy'
        } elseif ($TargetSlot -match '^agy(\d+)$') {
            $normalizedFilter = "agy$($Matches[1])"
        } elseif ($TargetSlot -match '^(\d+)$') {
            $normalizedFilter = "agy$($Matches[1])"
        } else {
            Write-Warning "Unknown slot filter '$TargetSlot'. Showing all slots."
        }
    }

    # Resolve account emails (display only — never prints token contents)
    $slotEmails = @{}
    try {
        $mainCreds = Get-AgySlotCredentials -SlotName 'main'
        if ($mainCreds.Email) {
            $slotEmails['agy'] = $mainCreds.Email
        } else {
            $livePreview = Read-AgyLiveCredSnapshot
            if ($livePreview.Email) { $slotEmails['agy'] = $livePreview.Email }
        }
    } catch {}
    if (-not $slotEmails.ContainsKey('agy')) { $slotEmails['agy'] = '(default)' }

    $sources = @()
    $summaryDbs = @()
    $mainCliDir = Join-Path $realUserProfile ".gemini\antigravity-cli"
    $mainConvDir = Join-Path $mainCliDir "conversations"
    $mainSummaryDb = Join-Path $mainCliDir "conversation_summaries.db"
    if (Test-Path -LiteralPath $mainSummaryDb) { $summaryDbs += $mainSummaryDb }
    if ((-not $normalizedFilter -or $normalizedFilter -eq 'agy') -and (Test-Path -LiteralPath $mainConvDir)) {
        $sources += [PSCustomObject]@{ Slot = 'agy'; Index = $null; Email = $slotEmails['agy']; ConvDir = $mainConvDir }
    }

    if (Test-Path -LiteralPath $instancesRoot) {
        Get-ChildItem -LiteralPath $instancesRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^agy(\d+)$' } |
            Sort-Object { [int]($_.Name -replace '^agy', '') } |
            ForEach-Object {
                $slotName = $_.Name
                $idx = [int]($slotName -replace '^agy', '')
                $slotCliDir = Join-Path $_.FullName ".gemini\antigravity-cli"
                $convDir = Join-Path $slotCliDir "conversations"
                $summaryDb = Join-Path $slotCliDir "conversation_summaries.db"
                if (Test-Path -LiteralPath $summaryDb) { $summaryDbs += $summaryDb }

                $slotCreds = Get-AgySlotCredentials -SlotName $slotName
                $email = if ($slotCreds.Email) { $slotCreds.Email } else { '-' }
                $slotEmails[$slotName] = $email

                if ((-not $normalizedFilter -or $normalizedFilter -eq $slotName) -and (Test-Path -LiteralPath $convDir)) {
                    $sources += [PSCustomObject]@{ Slot = $slotName; Index = $idx; Email = $email; ConvDir = $convDir }
                }
            }
    }

    # Read conversation titles & parent IDs (read-only) from conversation_summaries.db via python
    $metaMap = @{}
    if ($summaryDbs.Count -gt 0 -and (Get-Command python -ErrorAction SilentlyContinue)) {
        $pyScript = @'
import sys, sqlite3, json
out = {}
for db in sys.argv[1:]:
    try:
        c = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
        for cid, title, parent in c.execute("SELECT conversation_id, title, parent_conversation_id FROM conversation_summaries"):
            t = (title or "").strip()
            p = (parent or "").strip()
            if cid not in out or (not out[cid][0] and t):
                out[cid] = [t, p]
        c.close()
    except Exception:
        pass
sys.stdout.buffer.write(json.dumps(out, ensure_ascii=False).encode("utf-8"))
'@
        try {
            $jsonBytes = $null
            $prevEnc = [Console]::OutputEncoding
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
            try {
                $rawJson = $pyScript | & python - @summaryDbs 2>$null
                if ($rawJson) {
                    $joined = ($rawJson -join "`n")
                    $parsed = $joined | ConvertFrom-Json -ErrorAction SilentlyContinue
                    if ($parsed) {
                        foreach ($prop in $parsed.PSObject.Properties) {
                            $metaMap[$prop.Name] = $prop.Value
                        }
                    }
                }
            } finally {
                [Console]::OutputEncoding = $prevEnc
            }
        } catch {}
    }

    $items = @()
    foreach ($src in $sources) {
        Get-ChildItem -LiteralPath $src.ConvDir -Filter '*.db' -File -ErrorAction SilentlyContinue | ForEach-Object {
            $sessionId = [System.IO.Path]::GetFileNameWithoutExtension($_.Name)
            $title = ''
            $parentId = ''
            if ($metaMap.ContainsKey($sessionId)) {
                $meta = $metaMap[$sessionId]
                $title = [string]$meta[0]
                $parentId = [string]$meta[1]
            }
            # Hide subagent child sessions unless -all is specified
            if (-not $All -and -not [string]::IsNullOrWhiteSpace($parentId)) {
                return
            }

            $sizeText = if ($_.Length -ge 1MB) {
                "{0:N1} MB" -f ($_.Length / 1MB)
            } else {
                "{0:N0} KB" -f [Math]::Round($_.Length / 1KB, 1)
            }
            $displayTitle = if ([string]::IsNullOrWhiteSpace($title)) { "(untitled)" } else { $title }
            if ($displayTitle.Length -gt 48) { $displayTitle = $displayTitle.Substring(0, 45) + "..." }

            $items += [PSCustomObject]@{
                Slot         = $src.Slot
                SlotsLabel   = $src.Slot
                Index        = $src.Index
                Email        = $src.Email
                SessionId    = $sessionId
                Title        = $displayTitle
                LastModified = $_.LastWriteTime
                Size         = $sizeText
                ResumeCmd    = "$($src.Slot) -r $sessionId"
            }
        }
    }

    # When listing across all slots (default), deduplicate identical SessionIds keeping newest copy
    $sortedAll = @($items | Sort-Object LastModified -Descending)
    if (-not $normalizedFilter -and -not $All) {
        $byId = [ordered]@{}
        foreach ($it in $sortedAll) {
            if (-not $byId.Contains($it.SessionId)) {
                $byId[$it.SessionId] = $it
            } else {
                $existing = $byId[$it.SessionId]
                $slotList = @($existing.SlotsLabel -split ',\s*')
                if ($slotList -notcontains $it.Slot) {
                    $existing.SlotsLabel = "$($existing.SlotsLabel), $($it.Slot)"
                }
            }
        }
        $items = @($byId.Values)
    } else {
        $items = $sortedAll
    }

    $totalCount = $items.Count

    if ($totalCount -eq 0) {
        Write-Host "No saved conversations found." -ForegroundColor Yellow
        return
    }

    $shown = if ($All -or $Limit -le 0 -or $totalCount -le $Limit) {
        $items
    } else {
        @($items | Select-Object -First $Limit)
    }

    $rows = @()
    for ($i = 0; $i -lt $shown.Count; $i++) {
        $entry = $shown[$i]
        $rows += [PSCustomObject]@{
            '#'     = $i + 1
            Slot    = $entry.SlotsLabel
            Email   = $entry.Email
            Updated = $entry.LastModified.ToString('yyyy-MM-dd HH:mm')
            Size    = $entry.Size
            Title   = $entry.Title
        }
    }

    Write-Host "`n==========================================================================================================" -ForegroundColor Cyan
    Write-Host "                       Saved Antigravity Sessions ($($shown.Count) of $totalCount) - agys -s" -ForegroundColor Cyan
    Write-Host "==========================================================================================================" -ForegroundColor Cyan
    $rows | Format-Table -AutoSize
    if ($shown.Count -lt $totalCount) {
        Write-Host "[Tip] Showing latest $($shown.Count) unique sessions. Use 'agys -s agy3' for a specific slot, or 'agys -s -all' for all." -ForegroundColor DarkGray
    } else {
        Write-Host "[Tip] Filter by slot with 'agys -s main' or 'agys -s agy3'." -ForegroundColor DarkGray
    }

    if ($NoPrompt -or [Console]::IsInputRedirected) {
        return
    }

    $choice = Read-Host "Enter # to resume session (or press Enter to exit)"
    if ([string]::IsNullOrWhiteSpace($choice)) {
        return
    }
    $parsedNum = 0
    if (-not [int]::TryParse($choice.Trim(), [ref]$parsedNum) -or $parsedNum -lt 1 -or $parsedNum -gt $shown.Count) {
        Write-Host "Invalid selection: $choice" -ForegroundColor Red
        return
    }

    $selected = $shown[$parsedNum - 1]
    Write-Host "Resuming [$($selected.Slot) | $($selected.Email)] $($selected.Title) ..." -ForegroundColor Green
    if ($null -eq $selected.Index) {
        Invoke-AgyIsolatedSlot -SlotName 'main' -ArgsList @('-r', $selected.SessionId)
    } else {
        Invoke-AgyInstance -Index $selected.Index -ArgsList @('-r', $selected.SessionId)
    }
}

function global:agys {
    param(
        [Alias('u')]
        [switch]$Usage,
        [Alias('s')]
        [switch]$Sessions,
        [Parameter(Position = 0)]
        [string]$Action = "list",
        [Parameter(Position = 1)]
        [string]$Target,
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$RemainingArgs
    )

    if ($Sessions -or $Action -in @('-s', '--sessions', 'sessions', 'session', 'resume')) {
        $showAll = $false
        $noPrompt = $false
        $slotFilter = $null
        $checkList = @()
        if ($Sessions) {
            if ($Action -and $Action -ne 'list') { $checkList += $Action }
            if ($Target) { $checkList += $Target }
        } else {
            if ($Target) { $checkList += $Target }
        }
        if ($RemainingArgs) { $checkList += $RemainingArgs }
        foreach ($arg in $checkList) {
            if ($arg -in @('-all', '--all', 'all', '-a')) {
                $showAll = $true
            } elseif ($arg -in @('-noprompt', '--no-prompt', '-n')) {
                $noPrompt = $true
            } elseif ($arg -match '^(main|default|agy|\d+|agy\d+)$') {
                $slotFilter = $arg
            }
        }
        Get-AgySessionList -TargetSlot $slotFilter -All:$showAll -NoPrompt:$noPrompt
        return
    }

    if ($Usage -or $Action -in @('-u', '--usage', 'usage', '-quota', '--quota', 'quota')) {
        $forceRefresh = $false
        $slotTarget = $null
        $checkList = @()
        if ($Usage) {
            if ($Action -and $Action -ne 'list') { $checkList += $Action }
            if ($Target) { $checkList += $Target }
        } else {
            if ($Target) { $checkList += $Target }
        }
        if ($RemainingArgs) { $checkList += $RemainingArgs }
        foreach ($arg in $checkList) {
            if ($arg -in @('-f', '--force', 'force', '-r', '--refresh', 'refresh')) {
                $forceRefresh = $true
            } elseif ($arg -match '^(main|default|agy|\d+|agy\d+)$') {
                $slotTarget = $arg
            }
        }
        Get-AgyUsageReport -TargetSlot $slotTarget -Force:$forceRefresh
        return
    }

    if ($Action -in @('-l', '--list', 'list', 'ls', 'status') -or [string]::IsNullOrWhiteSpace($Action)) {
        Get-AgyInstanceList
        return
    }

    if ($Action -in @('login', 'auth', 'reauth')) {
        if ($Target -match '^\d+$') {
            Invoke-AgyInstance -Index ([int]$Target) -ArgsList @('login')
            return
        } elseif ($Target -match '^(main|default|agy)$') {
            Invoke-AgyIsolatedSlot -SlotName 'main' -ArgsList @('login')
            return
        }
    }

    if ($Action -in @('logout', 'clear', 'reset')) {
        if ($Target -match '^\d+$') {
            Invoke-AgyInstance -Index ([int]$Target) -ArgsList @('logout')
            return
        } elseif ($Target -match '^(main|default|agy)$') {
            Invoke-AgyIsolatedSlot -SlotName 'main' -ArgsList @('logout')
            return
        }
    }

    if ($Action -in @('rm', 'remove', 'delete') -and $Target -match '^\d+$') {
        $idx = [int]$Target
        $realUserProfile = Get-AgyRealUserProfile
        $instDir = Join-Path $realUserProfile ".gemini\instances\agy$idx"
        $tokenFile = Join-Path $realUserProfile ".gemini\tokens\agy$idx.token"
        $unifiedTokenFile = Join-Path $realUserProfile ".gemini\tokens\agy$idx.unified.token"

        if (Test-Path -LiteralPath $instDir) {
            Remove-Item -LiteralPath $instDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "[agy$idx] Instance directory removed: $instDir" -ForegroundColor Green
        }
        if (Test-Path -LiteralPath $tokenFile) {
            Remove-Item -LiteralPath $tokenFile -Force -ErrorAction SilentlyContinue
            Write-Host "[agy$idx] Legacy token file removed." -ForegroundColor Green
        }
        if (Test-Path -LiteralPath $unifiedTokenFile) {
            Remove-Item -LiteralPath $unifiedTokenFile -Force -ErrorAction SilentlyContinue
            Write-Host "[agy$idx] Unified token file removed." -ForegroundColor Green
        }
        return
    }

    if ($Action -in @('run', 'exec') -and $Target -match '^\d+$') {
        Invoke-AgyInstance -Index ([int]$Target) -ArgsList $RemainingArgs
        return
    }

    if ($Action -match '^agy?(\d+)$') {
        $idx = [int]$Matches[1]
        $passArgs = @()
        if ($Target) { $passArgs += $Target }
        if ($RemainingArgs) { $passArgs += $RemainingArgs }
        Invoke-AgyInstance -Index $idx -ArgsList $passArgs
        return
    }

    Write-Host "Unknown agys command: $Action" -ForegroundColor Red
    Write-Host "Usage: agys [-l] | agys -s [main|N] [-all] | agys -u [N] [-f] | agys login <N> | agys logout <N> | agys rm <N> | agys run <N>" -ForegroundColor Gray
}

# Aliases
Set-Alias -Name agy-list -Value agys -Option AllScope -ErrorAction SilentlyContinue
Set-Alias -Name agy-accounts -Value agys -Option AllScope -ErrorAction SilentlyContinue

function global:agy-sessions {
    param(
        [Parameter(Position = 0)]
        [string]$Slot,
        [switch]$All,
        [switch]$NoPrompt
    )
    Get-AgySessionList -TargetSlot $Slot -All:$All -NoPrompt:$NoPrompt
}

function global:agy-login {
    param([Parameter(Mandatory = $true, Position = 0)][int]$AccountIndex)
    Invoke-AgyInstance -Index $AccountIndex -ArgsList @('login')
}

function global:agy-logout {
    param([Parameter(Mandatory = $true, Position = 0)][int]$AccountIndex)
    Invoke-AgyInstance -Index $AccountIndex -ArgsList @('logout')
}

function global:agy-sync {
    param([Parameter(Mandatory = $true, Position = 0)][int]$AccountIndex)
    Invoke-AgyInstance -Index $AccountIndex -ArgsList @('login')
}

# ==============================================================================
# Dynamic Registration of agy1 through agy200 + any existing custom slot
# ==============================================================================

function Register-AgySlot {
    param([int]$Index)
    $cmd = "function global:agy$Index { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments = `$true)]`$RemainingArgs) Invoke-AgyInstance -Index $Index -ArgsList `$RemainingArgs }"
    Invoke-Expression $cmd
}

# High-Performance Batched Registration of agy1..agy200 + existing slots
$agySb = [System.Text.StringBuilder]::new(16384)
foreach ($i in 1..200) {
    [void]$agySb.Append('function global:agy').Append($i).Append(' { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments = $true)]$RemainingArgs) Invoke-AgyInstance -Index ').Append($i).AppendLine(' -ArgsList $RemainingArgs }')
}

$realUserProfile = [Environment]::GetFolderPath('UserProfile')
$existingDirs = Join-Path $realUserProfile ".gemini\instances"
if (Test-Path -LiteralPath $existingDirs) {
    Get-ChildItem -LiteralPath $existingDirs -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.Name -match '^agy(\d+)$') {
            $num = [int]$Matches[1]
            if ($num -gt 200) {
                [void]$agySb.Append('function global:agy').Append($num).Append(' { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments = $true)]$RemainingArgs) Invoke-AgyInstance -Index ').Append($num).AppendLine(' -ArgsList $RemainingArgs }')
            }
        }
    }
}
Invoke-Expression $agySb.ToString()
