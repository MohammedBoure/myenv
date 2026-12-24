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

function Get-AgyTokenEmail {
    param([string]$TokenJson)
    if ([string]::IsNullOrWhiteSpace($TokenJson)) { return $null }
    try {
        $parsed = $TokenJson | ConvertFrom-Json
        if ($parsed.id_token) {
            $parts = $parsed.id_token.Split('.')
            if ($parts.Length -ge 2) {
                $payload = $parts[1]
                while ($payload.Length % 4 -ne 0) { $payload += "=" }
                $payload = $payload.Replace('-', '+').Replace('_', '/')
                $jwtObj = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload)) | ConvertFrom-Json
                if ($jwtObj.email) { return $jwtObj.email }
            }
        }
    } catch {}
    return $null
}

function Initialize-AgyInstance {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Index
    )

    $realUserProfile = [Environment]::GetFolderPath('UserProfile')
    $instancesRoot = Join-Path $realUserProfile ".gemini\instances"
    $instanceDir = Join-Path $instancesRoot "agy$Index"
    $geminiDir = Join-Path $instanceDir ".gemini"
    $cliDir = Join-Path $geminiDir "antigravity-cli"
    $convDir = Join-Path $cliDir "conversations"
    $tokensDir = Join-Path $realUserProfile ".gemini\tokens"
    $legacyToken = Join-Path $tokensDir "agy$Index.token"
    $instanceToken = Join-Path $instanceDir "token.json"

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

    # Automatically migrate legacy token if present
    if ((-not (Test-Path -LiteralPath $instanceToken)) -and (Test-Path -LiteralPath $legacyToken)) {
        Copy-Item -LiteralPath $legacyToken -Destination $instanceToken -Force -ErrorAction SilentlyContinue
    }

    return [PSCustomObject]@{
        InstanceDir   = $instanceDir
        InstanceToken = $instanceToken
        LegacyToken   = $legacyToken
        IsNew         = $isNew
    }
}

function Invoke-AgyInstance {
    param(
        [Parameter(Mandatory = $true)]
        [int]$Index,
        [string[]]$ArgsList
    )

    $slotName = "agy$Index"
    $init = Initialize-AgyInstance -Index $Index
    $instanceDir = $init.InstanceDir
    $tokenFile = $init.InstanceToken
    $legacyTokenFile = $init.LegacyToken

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

    $mutexName = "Global\AgyCredentialMutex"

    # =========================================================================
    # CASE 1: Logout / Reset
    # =========================================================================
    if ($isLogoutRequest) {
        $slotEmail = $null
        if (Test-Path -LiteralPath $tokenFile) {
            $rawLogoutToken = Get-Content -LiteralPath $tokenFile -Raw -ErrorAction SilentlyContinue
            $slotEmail = Get-AgyTokenEmail $rawLogoutToken
            Remove-Item -LiteralPath $tokenFile -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $legacyTokenFile) {
            Remove-Item -LiteralPath $legacyTokenFile -Force -ErrorAction SilentlyContinue
        }
        # Only clear the active Credential Manager entry if it belongs to this slot
        # so logging out agy<N> never wipes plain 'agy' or another slot's session.
        if ($slotEmail) {
            $mutex = $null
            $hasLock = $false
            try {
                $mutex = New-Object System.Threading.Mutex($false, $mutexName)
                try { $hasLock = $mutex.WaitOne(5000, $false) } catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
                $activeCred = [AgyCredVault]::Read("gemini:antigravity")
                if (-not [string]::IsNullOrWhiteSpace($activeCred)) {
                    $activeEmail = Get-AgyTokenEmail $activeCred
                    if ($activeEmail -and ($activeEmail -ieq $slotEmail)) {
                        [AgyCredVault]::Delete("gemini:antigravity") | Out-Null
                        Start-Sleep -Milliseconds 100
                    }
                }
            } finally {
                if ($hasLock -and $null -ne $mutex) { $mutex.ReleaseMutex() }
                if ($null -ne $mutex) { $mutex.Dispose() }
            }
        }
        Write-Host "[$slotName] Logged out successfully. Slot $Index credentials cleared." -ForegroundColor Green
        Write-Host "[$slotName] Run '$slotName' or '$slotName login' to connect a new Google Account." -ForegroundColor Cyan
        return
    }

    # Inspect token file
    $token = $null
    if (Test-Path -LiteralPath $tokenFile) {
        $raw = Get-Content -LiteralPath $tokenFile -Raw -ErrorAction SilentlyContinue
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $token = $raw.Trim()
        }
    }

    # =========================================================================
    # CASE 2: Login or Unconfigured Slot
    # =========================================================================
    if ($isLoginRequest -or [string]::IsNullOrWhiteSpace($token)) {
        if ($isLoginRequest) {
            Write-Host "[$slotName] Re-authentication requested for slot $Index." -ForegroundColor Yellow
        } else {
            Write-Host "[$slotName] Slot $Index is not configured with a Google Account yet." -ForegroundColor Yellow
        }
        Write-Host "[$slotName] Opening Antigravity CLI for Google Authentication..." -ForegroundColor Cyan
        Write-Host "[$slotName] >>> IMPORTANT: In your browser, choose 'Use another account' to connect the distinct Gmail for $slotName! <<<" -ForegroundColor Magenta

        # Save the previous Credential Manager session (e.g. plain 'agy') so it is restored on exit
        $origCred = $null
        $mutex = $null
        $hasLock = $false
        try {
            $mutex = New-Object System.Threading.Mutex($false, $mutexName)
            try { $hasLock = $mutex.WaitOne(5000, $false) } catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
            $origCred = [AgyCredVault]::Read("gemini:antigravity")
            [AgyCredVault]::Delete("gemini:antigravity") | Out-Null
            Start-Sleep -Milliseconds 150
        } finally {
            if ($hasLock -and $null -ne $mutex) { $mutex.ReleaseMutex() }
            if ($null -ne $mutex) { $mutex.Dispose() }
        }

        # Run agy.exe with isolated USERPROFILE and always restore previous credential on exit
        $origUserProfile = $env:USERPROFILE
        $origHome = $env:HOME
        $capturedToken = $null
        try {
            $env:USERPROFILE = $instanceDir
            $env:HOME = $instanceDir
            if ($filteredArgs.Count -gt 0) {
                & agy.exe @filteredArgs
            } else {
                & agy.exe
            }
        } finally {
            $env:USERPROFILE = $origUserProfile
            $env:HOME = $origHome

            # Capture newly created credential and restore the previous global credential
            $restoreMutex = $null
            $restoreLock = $false
            try {
                $restoreMutex = New-Object System.Threading.Mutex($false, $mutexName)
                try { $restoreLock = $restoreMutex.WaitOne(5000, $false) } catch [System.Threading.AbandonedMutexException] { $restoreLock = $true }
                $capturedToken = [AgyCredVault]::Read("gemini:antigravity")
                if (-not [string]::IsNullOrWhiteSpace($origCred)) {
                    [AgyCredVault]::Write("gemini:antigravity", "antigravity", $origCred) | Out-Null
                } else {
                    [AgyCredVault]::Delete("gemini:antigravity") | Out-Null
                }
            } finally {
                if ($restoreLock -and $null -ne $restoreMutex) { $restoreMutex.ReleaseMutex() }
                if ($null -ne $restoreMutex) { $restoreMutex.Dispose() }
            }
        }

        # Persist captured credential for this slot
        if (-not [string]::IsNullOrWhiteSpace($capturedToken)) {
            $parentTokenDir = Split-Path $legacyTokenFile
            if (-not (Test-Path -LiteralPath $parentTokenDir)) {
                New-Item -ItemType Directory -Path $parentTokenDir -Force | Out-Null
            }
            [System.IO.File]::WriteAllText($tokenFile, $capturedToken.Trim(), [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText($legacyTokenFile, $capturedToken.Trim(), [System.Text.Encoding]::UTF8)
            $newEmail = Get-AgyTokenEmail $capturedToken

            # Check for duplicate accounts across other slots
            $otherDupes = @()
            $parentInstances = Split-Path $instanceDir
            if (Test-Path -LiteralPath $parentInstances) {
                Get-ChildItem -LiteralPath $parentInstances -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                    if ($_.Name -ne $slotName) {
                        $otherTokenPath = Join-Path $_.FullName "token.json"
                        if (Test-Path -LiteralPath $otherTokenPath) {
                            $ot = Get-Content -LiteralPath $otherTokenPath -Raw -ErrorAction SilentlyContinue
                            $oe = Get-AgyTokenEmail $ot
                            if ($oe -and ($oe -ieq $newEmail)) { $otherDupes += $_.Name }
                        }
                    }
                }
            }

            if ($newEmail) {
                if ($otherDupes.Count -gt 0) {
                    Write-Host "`n[!] WARNING: Account $newEmail is ALREADY linked to: $($otherDupes -join ', ')!" -ForegroundColor Yellow
                    Write-Host "    To make $slotName completely separate, run '$slotName login' and select a different Google Account.`n" -ForegroundColor Yellow
                } else {
                    Write-Host "[$slotName] Linked successfully to unique account: $newEmail" -ForegroundColor Green
                }
            } else {
                Write-Host "[$slotName] Session token captured and stored successfully." -ForegroundColor Green
            }
        } else {
            Write-Warning "[$slotName] No session token was detected in Credential Manager after exit."
        }
        $global:LASTEXITCODE = 0
        return
    }

    # =========================================================================
    # CASE 3: Normal Execution with Saved Token
    # =========================================================================
    $origCred = $null
    $mutex = $null
    $hasLock = $false

    try {
        $mutex = New-Object System.Threading.Mutex($false, $mutexName)
        try {
            $hasLock = $mutex.WaitOne(5000, $false)
        } catch [System.Threading.AbandonedMutexException] {
            $hasLock = $true
        }

        if (-not $hasLock) {
            Write-Error "[$slotName] Timeout: Unable to acquire credential lock ($mutexName) within 5000 ms."
            return 1
        }

        # Save previous Credential Manager session (e.g. plain 'agy') before switching
        $origCred = [AgyCredVault]::Read("gemini:antigravity")

        # Restore UTF-8 token into Credential Manager
        $writeSuccess = [AgyCredVault]::Write("gemini:antigravity", "antigravity", $token)
        if (-not $writeSuccess) {
            Write-Error "[$slotName] Failed to write credential to Windows Credential Manager."
            return 1
        }
        Start-Sleep -Milliseconds 100
    } finally {
        if ($hasLock -and $null -ne $mutex) {
            $mutex.ReleaseMutex()
        }
        if ($null -ne $mutex) {
            $mutex.Dispose()
        }
    }

    $email = Get-AgyTokenEmail $token
    if ($email) {
        Write-Host "[$slotName] Account: $email" -ForegroundColor Cyan
    }

    # Execute agy.exe with isolated USERPROFILE and always restore previous credential on exit
    $origUserProfile = $env:USERPROFILE
    $origHome = $env:HOME

    try {
        $env:USERPROFILE = $instanceDir
        $env:HOME = $instanceDir

        if ($MyInvocation.ExpectingInput) {
            $input | & agy.exe @filteredArgs
        } else {
            if ($filteredArgs.Count -gt 0) {
                & agy.exe @filteredArgs
            } else {
                & agy.exe
            }
        }
        $global:LASTEXITCODE = $LASTEXITCODE
    } finally {
        $env:USERPROFILE = $origUserProfile
        $env:HOME = $origHome

        # Synchronize refreshed slot token (if any) and restore the previous global credential
        $restoreMutex = $null
        $restoreLock = $false
        try {
            $restoreMutex = New-Object System.Threading.Mutex($false, $mutexName)
            try {
                $restoreLock = $restoreMutex.WaitOne(5000, $false)
            } catch [System.Threading.AbandonedMutexException] {
                $restoreLock = $true
            }

            $currentCred = [AgyCredVault]::Read("gemini:antigravity")
            if (-not [string]::IsNullOrWhiteSpace($currentCred)) {
                $currentEmail = Get-AgyTokenEmail $currentCred
                if ($currentEmail -and $email -and ($currentEmail -ieq $email) -and ($currentCred.Trim() -ne $token.Trim())) {
                    [System.IO.File]::WriteAllText($tokenFile, $currentCred.Trim(), [System.Text.Encoding]::UTF8)
                    [System.IO.File]::WriteAllText($legacyTokenFile, $currentCred.Trim(), [System.Text.Encoding]::UTF8)
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($origCred)) {
                [AgyCredVault]::Write("gemini:antigravity", "antigravity", $origCred) | Out-Null
            } else {
                [AgyCredVault]::Delete("gemini:antigravity") | Out-Null
            }
        } finally {
            if ($restoreLock -and $null -ne $restoreMutex) {
                $restoreMutex.ReleaseMutex()
            }
            if ($null -ne $restoreMutex) {
                $restoreMutex.Dispose()
            }
        }
    }
}

# ==============================================================================
# Overview & Management Function: agys
# ==============================================================================

function Get-AgyInstanceList {
    $realUserProfile = [Environment]::GetFolderPath('UserProfile')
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
            $base = [System.IO.Path]::GetFileNameWithoutExtension($_.Name)
            if ($base -match '^agy(\d+)$') { $slots.Add($base) | Out-Null }
        }
    }

    $sortedSlots = $slots | Sort-Object { if ($_ -match '^agy(\d+)$') { [int]$Matches[1] } else { 999999 } }

    $items = @()
    $emailCounts = @{}

    foreach ($slot in $sortedSlots) {
        $instanceDir = Join-Path $instancesRoot $slot
        $instanceToken = Join-Path $instanceDir "token.json"
        $legacyToken = Join-Path $tokensDir "$slot.token"
        $tokenRaw = $null

        if (Test-Path -LiteralPath $instanceToken) {
            $tokenRaw = Get-Content -LiteralPath $instanceToken -Raw -ErrorAction SilentlyContinue
        } elseif (Test-Path -LiteralPath $legacyToken) {
            $tokenRaw = Get-Content -LiteralPath $legacyToken -Raw -ErrorAction SilentlyContinue
        }

        $email = if ($tokenRaw) { Get-AgyTokenEmail $tokenRaw } else { $null }
        if ($email) {
            if (-not $emailCounts.ContainsKey($email)) { $emailCounts[$email] = 0 }
            $emailCounts[$email]++
        }

        $sessionsCount = 0
        $convDir = Join-Path $instanceDir ".gemini\antigravity-cli\conversations"
        if (Test-Path -LiteralPath $convDir) {
            $sessionsCount = (Get-ChildItem -LiteralPath $convDir -Filter "*.db" -ErrorAction SilentlyContinue).Count
        }

        $created = "-"
        if (Test-Path -LiteralPath $instanceDir) {
            $created = (Get-Item -LiteralPath $instanceDir).CreationTime.ToString("yyyy-MM-dd HH:mm")
        }

        $status = "Needs Login"
        if ($email) {
            $status = "Active"
        } elseif ($tokenRaw) {
            $status = "Invalid"
        }

        $items += [PSCustomObject]@{
            Slot     = $slot
            Email    = if ($email) { $email } else { "-" }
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
        if ($it.RawEmail -and $emailCounts[$it.RawEmail] -gt 1) {
            $dupeFlag = "[!] Shared ($($emailCounts[$it.RawEmail]) slots)"
            $hasDuplicates = $true
        }
        $results += [PSCustomObject]@{
            Slot      = $it.Slot
            Email     = $it.Email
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

    $realUserProfile = [Environment]::GetEnvironmentVariable("USERPROFILE")
    if (-not $realUserProfile) { $realUserProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile) }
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
            $base = [System.IO.Path]::GetFileNameWithoutExtension($_.Name)
            if ($base -match '^agy(\d+)$') { $slots.Add($base) | Out-Null }
        }
    }

    $sortedSlots = $slots | Sort-Object { if ($_ -match '^agy(\d+)$') { [int]$Matches[1] } else { 999999 } }

    if (-not [string]::IsNullOrWhiteSpace($TargetSlot)) {
        $filterSlot = if ($TargetSlot -match '^\d+$') { "agy$TargetSlot" } else { $TargetSlot.ToLowerInvariant() }
        $sortedSlots = $sortedSlots | Where-Object { $_.ToLowerInvariant() -eq $filterSlot }
        if (-not $sortedSlots) {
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

    $origCred = [AgyCredVault]::Read('gemini:antigravity')
    $sessionCache = @{}

    Write-Host "`nFetching Antigravity accounts quota usage..." -ForegroundColor Cyan

    try {
        $tableRows = @()
        foreach ($slot in $sortedSlots) {
            $instanceDir = Join-Path $instancesRoot $slot
            $instanceToken = Join-Path $instanceDir "token.json"
            $legacyToken = Join-Path $tokensDir "$slot.token"
            $tokenRaw = $null

            if (Test-Path -LiteralPath $instanceToken) {
                $tokenRaw = Get-Content -LiteralPath $instanceToken -Raw -ErrorAction SilentlyContinue
            } elseif (Test-Path -LiteralPath $legacyToken) {
                $tokenRaw = Get-Content -LiteralPath $legacyToken -Raw -ErrorAction SilentlyContinue
            }

            $email = if ($tokenRaw) { Get-AgyTokenEmail $tokenRaw } else { $null }

            if (-not $tokenRaw -or -not $email) {
                $tableRows += [PSCustomObject]@{
                    Slot            = $slot
                    Email           = if ($email) { $email } else { "-" }
                    '5h (Gemini)'   = "[!] Needs Login"
                    'Reset 5h'       = "-"
                    'Weekly (Gemini)' = "[!] Needs Login"
                    'Reset Wk'       = "-"
                    'Claude/GPT'    = "-"
                }
                continue
            }

            $cacheKey = $email.ToLowerInvariant()
            $parsedUsage = $null

            # 1. Check in-memory session cache (for slots sharing the same account in the same run)
            if ($sessionCache.ContainsKey($cacheKey)) {
                $parsedUsage = $sessionCache[$cacheKey]
                Write-Host "  -> $email ($slot): Reusing quota from this session" -ForegroundColor DarkGray
            }
            # 2. Check persistent disk cache (unless -Force specified)
            elseif (-not $Force -and $diskCache.ContainsKey($cacheKey)) {
                $entry = $diskCache[$cacheKey]
                if ($entry.Timestamp -and (($nowEpoch - $entry.Timestamp) -lt $cacheTTL)) {
                    $parsedUsage = $entry
                    $sessionCache[$cacheKey] = $entry
                    $ageMin = [int][Math]::Max(0, [Math]::Round(($nowEpoch - $entry.Timestamp) / 60))
                    Write-Host "  -> $email ($slot): Cached (${ageMin}m ago)" -ForegroundColor DarkGray
                }
            }

            if (-not $parsedUsage) {
                Write-Host "  -> Querying $email ($slot)... " -NoNewline -ForegroundColor Gray

                [AgyCredVault]::Write('gemini:antigravity', 'antigravity', $tokenRaw) | Out-Null

                $stdout = ""
                $stderr = ""
                try {
                    $pinfo = New-Object System.Diagnostics.ProcessStartInfo
                    $pinfo.FileName = "agy.exe"
                    $pinfo.Arguments = "-p `"/usage`" --print-timeout 18s"
                    $pinfo.RedirectStandardOutput = $true
                    $pinfo.RedirectStandardError = $true
                    $pinfo.UseShellExecute = $false
                    $pinfo.CreateNoWindow = $true
                    $pinfo.WorkingDirectory = $env:TEMP
                    $proc = [System.Diagnostics.Process]::Start($pinfo)
                    $stdout = $proc.StandardOutput.ReadToEnd()
                    $stderr = $proc.StandardError.ReadToEnd()
                    $proc.WaitForExit(20000) | Out-Null
                } catch {
                    $stderr += "`n" + $_.Exception.Message
                }

                # Check if token was refreshed by agy and synchronize back to token files
                $refreshedCred = [AgyCredVault]::Read('gemini:antigravity')
                if ($refreshedCred -and ($refreshedCred.Trim() -ne $tokenRaw.Trim())) {
                    $refEmail = Get-AgyTokenEmail $refreshedCred
                    if ($refEmail -and ($refEmail -ieq $email)) {
                        try {
                            [System.IO.File]::WriteAllText($instanceToken, $refreshedCred.Trim(), [System.Text.Encoding]::UTF8)
                            [System.IO.File]::WriteAllText($legacyToken, $refreshedCred.Trim(), [System.Text.Encoding]::UTF8)
                        } catch {}
                    }
                }

                $combined = ($stdout + "`n" + $stderr)
                $lines = $combined -split "`r?`n"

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

                if ($combined -match "Eligibility check failed|not eligible") {
                    $pInfo.ErrorMsg = "[!] Not Eligible"
                    Write-Host "Not Eligible" -ForegroundColor Yellow
                } elseif ($combined -match "Authentication required|sign in|auth") {
                    $pInfo.ErrorMsg = "[!] Needs Login"
                    Write-Host "Needs Login" -ForegroundColor Yellow
                } elseif ($combined -match "timeout|timed out") {
                    $pInfo.ErrorMsg = "[!] Timeout"
                    Write-Host "Timeout" -ForegroundColor Yellow
                } else {
                    foreach ($l in $lines) {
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
                                if ($lim -like "*Five Hour*") {
                                    $pInfo.Claude5hPct = $pct
                                } elseif ($lim -like "*Weekly*") {
                                    $pInfo.ClaudeWkPct = $pct
                                }
                            }
                        }
                    }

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
                    Slot            = $slot
                    Email           = $email
                    '5h (Gemini)'   = $parsedUsage.ErrorMsg
                    'Reset 5h'       = "-"
                    'Weekly (Gemini)' = $parsedUsage.ErrorMsg
                    'Reset Wk'       = "-"
                    'Claude/GPT'    = "-"
                }
            } else {
                $g5hStr = if ($parsedUsage.Gemini5hPct -ne $null) { Get-AgyProgressBar $parsedUsage.Gemini5hPct } else { "-" }
                $gWkStr = if ($parsedUsage.GeminiWkPct -ne $null) { Get-AgyProgressBar $parsedUsage.GeminiWkPct } else { "-" }
                $cStr   = if ($parsedUsage.Claude5hPct -ne $null) { Get-AgyProgressBar $parsedUsage.Claude5hPct } else { "-" }

                $tableRows += [PSCustomObject]@{
                    Slot            = $slot
                    Email           = $email
                    '5h (Gemini)'   = $g5hStr
                    'Reset 5h'       = $parsedUsage.Gemini5hReset
                    'Weekly (Gemini)' = $gWkStr
                    'Reset Wk'       = $parsedUsage.GeminiWkReset
                    'Claude/GPT'    = $cStr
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
    } finally {
        if ($origCred) {
            [AgyCredVault]::Write('gemini:antigravity', 'antigravity', $origCred) | Out-Null
        }
    }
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
        $activeCred = [AgyCredVault]::Read('gemini:antigravity')
        if (-not [string]::IsNullOrWhiteSpace($activeCred)) {
            $mainEmail = Get-AgyTokenEmail $activeCred
            if ($mainEmail) { $slotEmails['agy'] = $mainEmail }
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

                $email = '-'
                $tokPath = Join-Path $_.FullName "token.json"
                if (-not (Test-Path -LiteralPath $tokPath)) {
                    $tokPath = Join-Path $realUserProfile ".gemini\tokens\$slotName.token"
                }
                if (Test-Path -LiteralPath $tokPath) {
                    $rawTok = Get-Content -LiteralPath $tokPath -Raw -ErrorAction SilentlyContinue
                    $parsedEmail = Get-AgyTokenEmail $rawTok
                    if ($parsedEmail) { $email = $parsedEmail }
                }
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
        & agy.exe -r $selected.SessionId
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
            } elseif ($arg -match '^\d+$' -or $arg -match '^agy\d+$') {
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

    if ($Action -in @('login', 'auth', 'reauth') -and $Target -match '^\d+$') {
        Invoke-AgyInstance -Index ([int]$Target) -ArgsList @('login')
        return
    }

    if ($Action -in @('logout', 'clear', 'reset') -and $Target -match '^\d+$') {
        Invoke-AgyInstance -Index ([int]$Target) -ArgsList @('logout')
        return
    }

    if ($Action -in @('rm', 'remove', 'delete') -and $Target -match '^\d+$') {
        $idx = [int]$Target
        $realUserProfile = [Environment]::GetFolderPath('UserProfile')
        $instDir = Join-Path $realUserProfile ".gemini\instances\agy$idx"
        $tokenFile = Join-Path $realUserProfile ".gemini\tokens\agy$idx.token"

        if (Test-Path -LiteralPath $instDir) {
            Remove-Item -LiteralPath $instDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "[agy$idx] Instance directory removed: $instDir" -ForegroundColor Green
        }
        if (Test-Path -LiteralPath $tokenFile) {
            Remove-Item -LiteralPath $tokenFile -Force -ErrorAction SilentlyContinue
            Write-Host "[agy$idx] Token file removed." -ForegroundColor Green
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
