# ==============================================================================
# Antigravity Complete Credential & Session Isolation Engine
# Modular helper loaded by antigravity-switcher.ps1
# Isolates BOTH legacy (gemini:antigravity) and unified (gemini:antigravity-unified)
# Windows Credential Manager entries, .gemini/antigravity-unified-session markers,
# inherited ANTIGRAVITY_* env vars, and concurrent startup handshakes across
# plain 'agy' (main) and all 'agy1'..'agyN' slots.
# ==============================================================================

$script:AgyCredTargetLegacy  = "gemini:antigravity"
$script:AgyCredUserLegacy    = "antigravity"
$script:AgyCredTargetUnified = "gemini:antigravity-unified"
$script:AgyCredUserUnified   = "antigravity-unified"
$script:AgyCredMutexName     = "Global\AgyCredentialMutex"
$script:AgyUtf8NoBom         = [System.Text.UTF8Encoding]::new($false)

$script:AgySanitizeEnvVars = @(
    "ANTIGRAVITY_AGENT",
    "ANTIGRAVITY_APP_DATA_DIR",
    "ANTIGRAVITY_LS_ADDRESS",
    "ANTIGRAVITY_CSRF_TOKEN",
    "ANTIGRAVITY_CONVERSATION_ID",
    "ANTIGRAVITY_ROOT_CONVERSATION_ID",
    "ANTIGRAVITY_TRAJECTORY_ID",
    "ANTIGRAVITY_PROJECT_ID",
    "ANTIGRAVITY_SOURCE_METADATA",
    "ANTIGRAVITY_LS_VERSION"
)

function Get-AgyRealUserProfile {
    $p = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrWhiteSpace($p)) { $p = $env:USERPROFILE }
    return $p
}

function Resolve-AgyExecutable {
    $realProfile = Get-AgyRealUserProfile
    $knownPath = Join-Path $realProfile "AppData\Local\agy\bin\agy.EXE"
    if (Test-Path -LiteralPath $knownPath) { return $knownPath }
    $cmd = Get-Command agy.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return "agy.exe"
}

function Get-AgyTokenEmail {
    param([string]$TokenJson)
    if ([string]::IsNullOrWhiteSpace($TokenJson)) { return $null }
    try {
        $parsed = $TokenJson.TrimStart([char]0xFEFF) | ConvertFrom-Json
        if (-not $parsed) { return $null }

        # 1. Unified & modern consumer OAuth JSON format
        if ($parsed.PSObject.Properties['id_token_email'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.id_token_email)) {
            return ([string]$parsed.id_token_email).Trim()
        }
        if ($parsed.PSObject.Properties['email'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.email)) {
            return ([string]$parsed.email).Trim()
        }

        # 2. Legacy JWT id_token format (top-level or nested under token.id_token)
        $jwt = $null
        if ($parsed.PSObject.Properties['id_token'] -and -not [string]::IsNullOrWhiteSpace([string]$parsed.id_token)) {
            $jwt = [string]$parsed.id_token
        } elseif ($parsed.PSObject.Properties['token'] -and $parsed.token -and $parsed.token.PSObject.Properties['id_token']) {
            $jwt = [string]$parsed.token.id_token
        }

        if ($jwt) {
            $parts = $jwt.Split('.')
            if ($parts.Length -ge 2) {
                $payload = $parts[1]
                while ($payload.Length % 4 -ne 0) { $payload += "=" }
                $payload = $payload.Replace('-', '+').Replace('_', '/')
                $jwtObj = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload)) | ConvertFrom-Json
                if ($jwtObj -and $jwtObj.email) { return ([string]$jwtObj.email).Trim() }
            }
        }
    } catch {}
    return $null
}

function Get-AgySlotPaths {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SlotName
    )

    $realProfile = Get-AgyRealUserProfile
    $tokensDir   = Join-Path $realProfile ".gemini\tokens"

    if ($SlotName -ieq 'main' -or $SlotName -ieq 'agy') {
        $geminiDir = Join-Path $realProfile ".gemini"
        return [PSCustomObject]@{
            SlotName        = "main"
            IsMain          = $true
            ProfileDir      = $realProfile
            GeminiDir       = $geminiDir
            CliDir          = Join-Path $geminiDir "antigravity-cli"
            LogDir          = Join-Path $geminiDir "antigravity-cli\log"
            UnifiedMarker   = Join-Path $geminiDir "antigravity-unified-session"
            UnifiedFile     = Join-Path $tokensDir "main.unified.token"
            UnifiedMirror   = $null
            LegacyFile      = Join-Path $tokensDir "main.token"
            LegacyMirror    = $null
            TokensDir       = $tokensDir
        }
    }

    $instDir   = Join-Path $realProfile ".gemini\instances\$SlotName"
    $geminiDir = Join-Path $instDir ".gemini"
    return [PSCustomObject]@{
        SlotName        = $SlotName
        IsMain          = $false
        ProfileDir      = $instDir
        GeminiDir       = $geminiDir
        CliDir          = Join-Path $geminiDir "antigravity-cli"
        LogDir          = Join-Path $geminiDir "antigravity-cli\log"
        UnifiedMarker   = Join-Path $geminiDir "antigravity-unified-session"
        UnifiedFile     = Join-Path $instDir "token-unified.json"
        UnifiedMirror   = Join-Path $tokensDir "$SlotName.unified.token"
        LegacyFile      = Join-Path $instDir "token.json"
        LegacyMirror    = Join-Path $tokensDir "$SlotName.token"
        TokensDir       = $tokensDir
    }
}

function Read-AgyTokenFileSafe {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            return $raw.TrimStart([char]0xFEFF).Trim()
        }
    } catch {}
    return $null
}

function Write-AgyTokenFileSafe {
    param([string]$Path, [string]$Content)
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content.Trim(), $script:AgyUtf8NoBom)
}

function Get-AgySlotCredentials {
    param([Parameter(Mandatory = $true)][string]$SlotName)
    $paths = Get-AgySlotPaths -SlotName $SlotName

    $unified = Read-AgyTokenFileSafe $paths.UnifiedFile
    if (-not $unified -and $paths.UnifiedMirror) {
        $unified = Read-AgyTokenFileSafe $paths.UnifiedMirror
        if ($unified) { Write-AgyTokenFileSafe -Path $paths.UnifiedFile -Content $unified }
    }

    $legacy = Read-AgyTokenFileSafe $paths.LegacyFile
    if (-not $legacy -and $paths.LegacyMirror) {
        $legacy = Read-AgyTokenFileSafe $paths.LegacyMirror
        if ($legacy) { Write-AgyTokenFileSafe -Path $paths.LegacyFile -Content $legacy }
    }

    $email = $null
    $authType = "None"
    if ($unified) {
        $email = Get-AgyTokenEmail $unified
        $authType = "Unified"
    } elseif ($legacy) {
        $email = Get-AgyTokenEmail $legacy
        $authType = "Legacy"
    }

    return [PSCustomObject]@{
        SlotName = $paths.SlotName
        Paths    = $paths
        Unified  = $unified
        Legacy   = $legacy
        HasAny   = [bool]($unified -or $legacy)
        Email    = $email
        AuthType = $authType
    }
}

function Save-AgySlotCredentials {
    param(
        [Parameter(Mandatory = $true)][string]$SlotName,
        [string]$UnifiedToken,
        [string]$LegacyToken
    )
    $paths = Get-AgySlotPaths -SlotName $SlotName

    if (-not [string]::IsNullOrWhiteSpace($UnifiedToken)) {
        Write-AgyTokenFileSafe -Path $paths.UnifiedFile -Content $UnifiedToken
        if ($paths.UnifiedMirror) { Write-AgyTokenFileSafe -Path $paths.UnifiedMirror -Content $UnifiedToken }
        # Ensure unified session marker exists for this isolated profile
        if (-not (Test-Path -LiteralPath $paths.GeminiDir)) {
            New-Item -ItemType Directory -Path $paths.GeminiDir -Force | Out-Null
        }
        if (-not (Test-Path -LiteralPath $paths.UnifiedMarker)) {
            [System.IO.File]::WriteAllText($paths.UnifiedMarker, "", $script:AgyUtf8NoBom)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($LegacyToken)) {
        # Only keep a legacy token alongside a unified token if their emails match (or no unified token exists)
        $uEmail = Get-AgyTokenEmail $UnifiedToken
        $lEmail = Get-AgyTokenEmail $LegacyToken
        if ([string]::IsNullOrWhiteSpace($UnifiedToken) -or -not $uEmail -or -not $lEmail -or ($uEmail -ieq $lEmail)) {
            Write-AgyTokenFileSafe -Path $paths.LegacyFile -Content $LegacyToken
            if ($paths.LegacyMirror) { Write-AgyTokenFileSafe -Path $paths.LegacyMirror -Content $LegacyToken }
        }
    } elseif (-not [string]::IsNullOrWhiteSpace($UnifiedToken)) {
        # Remove stale legacy token files if they belonged to a different account
        $uEmail = Get-AgyTokenEmail $UnifiedToken
        foreach ($lf in @($paths.LegacyFile, $paths.LegacyMirror)) {
            if ($lf -and (Test-Path -LiteralPath $lf)) {
                $oldRaw = Read-AgyTokenFileSafe $lf
                $oldEmail = Get-AgyTokenEmail $oldRaw
                if (-not $oldEmail -or ($uEmail -and ($oldEmail -ine $uEmail))) {
                    Remove-Item -LiteralPath $lf -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}

function Clear-AgySlotCredentials {
    param([Parameter(Mandatory = $true)][string]$SlotName)
    $paths = Get-AgySlotPaths -SlotName $SlotName
    foreach ($f in @($paths.UnifiedFile, $paths.UnifiedMirror, $paths.LegacyFile, $paths.LegacyMirror, $paths.UnifiedMarker)) {
        if ($f -and (Test-Path -LiteralPath $f)) {
            Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        }
    }
}

function Read-AgyLiveCredSnapshot {
    $u = [AgyCredVault]::Read($script:AgyCredTargetUnified)
    $l = [AgyCredVault]::Read($script:AgyCredTargetLegacy)
    if ([string]::IsNullOrWhiteSpace($u)) { $u = $null } else { $u = $u.Trim() }
    if ([string]::IsNullOrWhiteSpace($l)) { $l = $null } else { $l = $l.Trim() }

    $email = $null
    if ($u) { $email = Get-AgyTokenEmail $u }
    if (-not $email -and $l) { $email = Get-AgyTokenEmail $l }

    return [PSCustomObject]@{
        Unified = $u
        Legacy  = $l
        HasAny  = [bool]($u -or $l)
        Email   = $email
    }
}

function Apply-AgyCredSnapshot {
    param(
        [string]$UnifiedToken,
        [string]$LegacyToken,
        [string]$UnifiedMarkerPath
    )
    if (-not [string]::IsNullOrWhiteSpace($UnifiedToken)) {
        [void][AgyCredVault]::Write($script:AgyCredTargetUnified, $script:AgyCredUserUnified, $UnifiedToken.Trim())
        if ($UnifiedMarkerPath) {
            $parent = Split-Path -Path $UnifiedMarkerPath -Parent
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            if (-not (Test-Path -LiteralPath $UnifiedMarkerPath)) {
                [System.IO.File]::WriteAllText($UnifiedMarkerPath, "", $script:AgyUtf8NoBom)
            }
        }
        # Only keep legacy key if it belongs to the same account; otherwise delete so legacy cannot interfere
        $uEmail = Get-AgyTokenEmail $UnifiedToken
        $lEmail = Get-AgyTokenEmail $LegacyToken
        if (-not [string]::IsNullOrWhiteSpace($LegacyToken) -and (-not $uEmail -or -not $lEmail -or ($uEmail -ieq $lEmail))) {
            [void][AgyCredVault]::Write($script:AgyCredTargetLegacy, $script:AgyCredUserLegacy, $LegacyToken.Trim())
        } else {
            [void][AgyCredVault]::Delete($script:AgyCredTargetLegacy)
        }
    } elseif (-not [string]::IsNullOrWhiteSpace($LegacyToken)) {
        # CRITICAL: Always remove unified key when loading a legacy-only slot so another slot's unified token cannot hijack it
        [void][AgyCredVault]::Delete($script:AgyCredTargetUnified)
        [void][AgyCredVault]::Write($script:AgyCredTargetLegacy, $script:AgyCredUserLegacy, $LegacyToken.Trim())
        if ($UnifiedMarkerPath -and (Test-Path -LiteralPath $UnifiedMarkerPath)) {
            Remove-Item -LiteralPath $UnifiedMarkerPath -Force -ErrorAction SilentlyContinue
        }
    } else {
        [void][AgyCredVault]::Delete($script:AgyCredTargetUnified)
        [void][AgyCredVault]::Delete($script:AgyCredTargetLegacy)
        if ($UnifiedMarkerPath -and (Test-Path -LiteralPath $UnifiedMarkerPath)) {
            Remove-Item -LiteralPath $UnifiedMarkerPath -Force -ErrorAction SilentlyContinue
        }
    }
    Start-Sleep -Milliseconds 80
}

function Get-AgyCredStatePath {
    $realProfile = Get-AgyRealUserProfile
    return (Join-Path $realProfile ".gemini\tokens\.cred_state.json")
}

function Read-AgyCredState {
    $path = Get-AgyCredStatePath
    $state = [ordered]@{
        Generation        = [long]0
        OwnerSlot         = ""
        OwnerPid          = 0
        OwnerEmail        = ""
        OwnerLogDir       = ""
        StartupHoldUntil  = [long]0
        ActiveSlots       = @{}
    }
    if (Test-Path -LiteralPath $path) {
        try {
            $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $obj = $raw.TrimStart([char]0xFEFF) | ConvertFrom-Json
                if ($obj) {
                    if ($null -ne $obj.Generation)       { $state.Generation       = [long]$obj.Generation }
                    if ($null -ne $obj.OwnerSlot)        { $state.OwnerSlot        = [string]$obj.OwnerSlot }
                    if ($null -ne $obj.OwnerPid)         { $state.OwnerPid         = [int]$obj.OwnerPid }
                    if ($null -ne $obj.OwnerEmail)       { $state.OwnerEmail       = [string]$obj.OwnerEmail }
                    if ($null -ne $obj.OwnerLogDir)      { $state.OwnerLogDir      = [string]$obj.OwnerLogDir }
                    if ($null -ne $obj.StartupHoldUntil) { $state.StartupHoldUntil = [long]$obj.StartupHoldUntil }
                    if ($obj.ActiveSlots) {
                        foreach ($prop in $obj.ActiveSlots.PSObject.Properties) {
                            $pidInt = 0
                            if ([int]::TryParse($prop.Name, [ref]$pidInt)) {
                                # Prune dead processes automatically
                                if (Get-Process -Id $pidInt -ErrorAction SilentlyContinue) {
                                    $state.ActiveSlots[$prop.Name] = [ordered]@{
                                        Slot      = [string]$prop.Value.Slot
                                        Email     = [string]$prop.Value.Email
                                        StartedAt = [long]$prop.Value.StartedAt
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } catch {}
    }
    return $state
}

function Write-AgyCredState {
    param([hashtable]$State)
    $path = Get-AgyCredStatePath
    $parent = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $json = $State | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($path, $json, $script:AgyUtf8NoBom)
}

function Invoke-WithAgyCredMutex {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Action,
        [int]$TimeoutMs = 15000
    )
    $mutex = $null
    $hasLock = $false
    try {
        $mutex = New-Object System.Threading.Mutex($false, $script:AgyCredMutexName)
        try {
            $hasLock = $mutex.WaitOne($TimeoutMs, $false)
        } catch [System.Threading.AbandonedMutexException] {
            $hasLock = $true
        }
        if (-not $hasLock) {
            throw "Timeout acquiring credential lock ($($script:AgyCredMutexName)) within ${TimeoutMs}ms."
        }
        return (& $Action)
    } finally {
        if ($hasLock -and $null -ne $mutex) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

function Wait-AgyPeerStartupHandshake {
    param([hashtable]$State)
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($State.StartupHoldUntil -le $nowMs) { return }
    if ($State.OwnerPid -le 0 -or $State.OwnerPid -eq $PID) { return }
    if (-not (Get-Process -Id $State.OwnerPid -ErrorAction SilentlyContinue)) { return }

    # Wait briefly (up to StartupHoldUntil, max 3s) for the sibling agy.exe to finish initial keyring read
    $deadline = [Math]::Min($State.StartupHoldUntil, $nowMs + 3000)
    while ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() -lt $deadline) {
        if (-not (Get-Process -Id $State.OwnerPid -ErrorAction SilentlyContinue)) { break }
        if (-not [string]::IsNullOrWhiteSpace($State.OwnerLogDir) -and (Test-Path -LiteralPath $State.OwnerLogDir)) {
            $latestLog = Get-ChildItem -LiteralPath $State.OwnerLogDir -Filter "cli-*.log" -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latestLog -and ((Get-Date) - $latestLog.LastWriteTime).TotalSeconds -lt 10) {
                try {
                    $tail = Get-Content -LiteralPath $latestLog.FullName -Tail 40 -ErrorAction SilentlyContinue
                    if ($tail -match "OAuth: authenticated successfully|keyringAuth: loaded") { break }
                } catch {}
            }
        }
        Start-Sleep -Milliseconds 150
    }
}

function Sync-AgyLiveCredToOwner {
    param([hashtable]$State)
    $live = Read-AgyLiveCredSnapshot
    if (-not $live.HasAny) { return }

    # Determine which slot owns the live credential currently in Windows Credential Manager
    $owner = $State.OwnerSlot
    if ([string]::IsNullOrWhiteSpace($owner)) {
        # Bootstrap: if main has no saved tokens yet, adopt current Credential Manager entry for main
        $mainCreds = Get-AgySlotCredentials -SlotName "main"
        if (-not $mainCreds.HasAny) {
            Save-AgySlotCredentials -SlotName "main" -UnifiedToken $live.Unified -LegacyToken $live.Legacy
        }
        return
    }

    $ownerCreds = Get-AgySlotCredentials -SlotName $owner
    $shouldSave = $false
    if (-not $ownerCreds.HasAny) {
        $shouldSave = $true
    } elseif ($live.Email -and $ownerCreds.Email -and ($live.Email -ieq $ownerCreds.Email)) {
        if (($live.Unified -and ($live.Unified -ne $ownerCreds.Unified)) -or ($live.Legacy -and ($live.Legacy -ne $ownerCreds.Legacy))) {
            $shouldSave = $true
        }
    }

    if ($shouldSave) {
        Save-AgySlotCredentials -SlotName $owner -UnifiedToken $live.Unified -LegacyToken $live.Legacy
    }
}

function Enter-AgyCredentialScope {
    param(
        [Parameter(Mandatory = $true)][string]$SlotName,
        [switch]$ClearForLogin,
        [int]$StartupHoldMs = 2500
    )

    return Invoke-WithAgyCredMutex -Action {
        $state = Read-AgyCredState

        # Wait briefly if another slot literally just started <2.5s ago and is still reading the keyring
        Wait-AgyPeerStartupHandshake -State $state

        # First, preserve any refreshed token belonging to the previous Credential Manager owner
        Sync-AgyLiveCredToOwner -State $state

        # Ensure 'main' adopts any pre-existing global credential before first numbered-slot swap
        if ($SlotName -ine 'main') {
            $mainCreds = Get-AgySlotCredentials -SlotName "main"
            if (-not $mainCreds.HasAny -and [string]::IsNullOrWhiteSpace($state.OwnerSlot)) {
                $liveNow = Read-AgyLiveCredSnapshot
                if ($liveNow.HasAny) {
                    Save-AgySlotCredentials -SlotName "main" -UnifiedToken $liveNow.Unified -LegacyToken $liveNow.Legacy
                }
            }
        }

        $slotCreds = Get-AgySlotCredentials -SlotName $SlotName
        if ($ClearForLogin) {
            Apply-AgyCredSnapshot -UnifiedToken $null -LegacyToken $null -UnifiedMarkerPath $slotCreds.Paths.UnifiedMarker
        } else {
            Apply-AgyCredSnapshot -UnifiedToken $slotCreds.Unified -LegacyToken $slotCreds.Legacy -UnifiedMarkerPath $slotCreds.Paths.UnifiedMarker
        }

        $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $state.Generation       = [long]$state.Generation + 1
        $state.OwnerSlot        = $slotCreds.SlotName
        $state.OwnerPid         = $PID
        $state.OwnerEmail       = if ($ClearForLogin) { "" } elseif ($slotCreds.Email) { $slotCreds.Email } else { "" }
        $state.OwnerLogDir      = $slotCreds.Paths.LogDir
        $state.StartupHoldUntil = if ($ClearForLogin) { $nowMs } else { $nowMs + $StartupHoldMs }
        $state.ActiveSlots["$PID"] = [ordered]@{
            Slot      = $slotCreds.SlotName
            Email     = $state.OwnerEmail
            StartedAt = $nowMs
        }
        Write-AgyCredState -State $state

        return [PSCustomObject]@{
            SlotName      = $slotCreds.SlotName
            Generation    = $state.Generation
            InitialEmail  = $slotCreds.Email
            ClearForLogin = [bool]$ClearForLogin
            Paths         = $slotCreds.Paths
        }
    }
}

function Exit-AgyCredentialScope {
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Scope
    )

    return Invoke-WithAgyCredMutex -Action {
        $state = Read-AgyCredState
        $live = Read-AgyLiveCredSnapshot
        $capturedEmail = $null
        $capturedAuthType = $null
        $sameGeneration = ($state.Generation -eq $Scope.Generation)

        if ($Scope.ClearForLogin) {
            # Login mode: capture whatever new account the user just signed into
            if ($live.HasAny) {
                Save-AgySlotCredentials -SlotName $Scope.SlotName -UnifiedToken $live.Unified -LegacyToken $live.Legacy
                $capturedEmail = $live.Email
                $capturedAuthType = if ($live.Unified) { "unified" } else { "legacy" }
            }
        } elseif ($sameGeneration) {
            # No other slot touched Credential Manager during our run:
            # sync refreshes, in-session /login switches, OR in-session /logout!
            if ($live.HasAny) {
                Save-AgySlotCredentials -SlotName $Scope.SlotName -UnifiedToken $live.Unified -LegacyToken $live.Legacy
                $capturedEmail = $live.Email
                $capturedAuthType = if ($live.Unified) { "unified" } else { "legacy" }
            } else {
                # User explicitly ran /logout inside this session
                Clear-AgySlotCredentials -SlotName $Scope.SlotName
            }
        } else {
            # Another slot ran concurrently; only sync if Credential Manager still holds OUR email
            if ($live.HasAny -and $Scope.InitialEmail -and $live.Email -and ($live.Email -ieq $Scope.InitialEmail)) {
                Save-AgySlotCredentials -SlotName $Scope.SlotName -UnifiedToken $live.Unified -LegacyToken $live.Legacy
                $capturedEmail = $live.Email
                $capturedAuthType = if ($live.Unified) { "unified" } else { "legacy" }
            }
        }

        # Remove current PID from active slots
        if ($state.ActiveSlots.ContainsKey("$PID")) {
            $state.ActiveSlots.Remove("$PID")
        }

        # Restore Credential Manager cleanly:
        # 1) If another slot is still running, keep Credential Manager on a live sibling slot (never clobber an active peer).
        # 2) If NO other slot is running, restore 'main' so plain 'agy' or external tools always see 'main'.
        $targetRestoreSlot = $null
        if ($state.ActiveSlots.Count -gt 0) {
            # If the current Credential Manager owner is still alive in ActiveSlots, leave Credential Manager alone
            $ownerStillActive = $false
            foreach ($entry in $state.ActiveSlots.Values) {
                if ($entry.Slot -ieq $state.OwnerSlot) { $ownerStillActive = $true; break }
            }
            if (-not $ownerStillActive) {
                # Pick the most recently started still-active slot
                $newest = $state.ActiveSlots.Values | Sort-Object StartedAt -Descending | Select-Object -First 1
                if ($newest) { $targetRestoreSlot = $newest.Slot }
            }
        } elseif ($Scope.SlotName -ine 'main') {
            $targetRestoreSlot = 'main'
        }

        if ($targetRestoreSlot) {
            $restoreCreds = Get-AgySlotCredentials -SlotName $targetRestoreSlot
            Apply-AgyCredSnapshot -UnifiedToken $restoreCreds.Unified -LegacyToken $restoreCreds.Legacy -UnifiedMarkerPath $null
            $state.Generation       = [long]$state.Generation + 1
            $state.OwnerSlot        = $targetRestoreSlot
            $state.OwnerPid         = 0
            $state.OwnerEmail       = if ($restoreCreds.Email) { $restoreCreds.Email } else { "" }
            $state.OwnerLogDir      = $restoreCreds.Paths.LogDir
            $state.StartupHoldUntil = 0
        } else {
            if ($sameGeneration) {
                $state.OwnerEmail       = if ($capturedEmail) { $capturedEmail } else { "" }
                $state.StartupHoldUntil = 0
            }
        }

        Write-AgyCredState -State $state

        return [PSCustomObject]@{
            Captured      = [bool]($live.HasAny -and ($Scope.ClearForLogin -or $sameGeneration))
            Email         = $capturedEmail
            AuthType      = $capturedAuthType
        }
    }
}

function Save-AndClearAgySessionEnv {
    $saved = @{}
    foreach ($varName in $script:AgySanitizeEnvVars) {
        $val = [Environment]::GetEnvironmentVariable($varName, 'Process')
        $saved[$varName] = $val
        if ($null -ne $val) {
            [Environment]::SetEnvironmentVariable($varName, $null, 'Process')
        }
    }
    $saved['USERPROFILE'] = $env:USERPROFILE
    $saved['HOME']        = $env:HOME
    return $saved
}

function Restore-AgySessionEnv {
    param([hashtable]$SavedEnv)
    if (-not $SavedEnv) { return }
    foreach ($k in $SavedEnv.Keys) {
        [Environment]::SetEnvironmentVariable($k, $SavedEnv[$k], 'Process')
    }
}
