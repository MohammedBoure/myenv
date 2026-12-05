# Automation Scripts & Launchers Directory (`scripts/`)

Central automation scripts, system configuration utilities, and native binary launchers for MyEnv.

## 📂 Files & Structure

| File / Folder | Purpose |
|---|---|
| [`nightpad/`](file:///C:/Users/moham/Documents/myenv/scripts/nightpad) | Published binaries for NightPad text editor (`NightPad.exe`). |
| [`np.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/np.cmd) | Command-line wrapper to launch NightPad instantly (`np [file]`). |
| [`nightpad.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/nightpad.cmd) | Command-line wrapper to launch NightPad (`nightpad [file]`). |
| [`quick-translate/`](file:///C:/Users/moham/Documents/myenv/scripts/quick-translate) | Published binaries for QuickTranslate screen OCR and translation. |
| [`bar-translator/`](file:///C:/Users/moham/Documents/myenv/scripts/bar-translator) | Published binaries and CLI helpers for status bar real-time selection translator. |
| [`agys.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/agys.ps1) | CLI management engine for Antigravity multi-account and isolated instances (`agys -l`, `agys -u`, `agys login <N>`, `agys rm <N>`). |
| [`agys.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/agys.cmd) | Batch wrapper for `agys.ps1` enabling universal CLI execution across CMD and PowerShell. |
| [`rtlterminal.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/rtlterminal.cmd) | Command-line wrapper to launch RtlTerminal (`rtlterminal [path]`). |
| [`rtl.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/rtl.cmd) | Short command-line wrapper to launch RtlTerminal (`rtl [path]`). |
| [`setup-all.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/setup-all.ps1) | Master environment installer and setup script. |
| [`install-packages.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/install-packages.ps1) | Installs developer tools via Winget manifest. |
| [`set-taskbar-autohide.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/set-taskbar-autohide.ps1) | Enables Taskbar Auto-Hide in Windows Registry. |
| [`set-ctrl-backspace.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/set-ctrl-backspace.ps1) | Binds Ctrl+Backspace for backward word deletion in PSReadLine. |
| [`disable-alt-shift-lang.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/disable-alt-shift-lang.ps1) | Disables Alt+Shift language switching in Registry (Win+Space only). |
| [`set-cmd-autocompletion.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/set-cmd-autocompletion.ps1) | Configures CMD auto-completion and registers AutoRun. |
| [`install-clink.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/install-clink.ps1) | Installs Clink and applies custom auto-suggestion settings. |
| [`cmd-init.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/cmd-init.cmd) | CMD AutoRun script setting doskey macros, aliases, and Clink injection. |
| [`app-launcher.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/app-launcher.ps1) | WPF centered application launcher dialog (`Alt + Q`). |
| [`cb.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/cb.cmd) | Runs command, prints output to console, and copies to clipboard. |
| [`cpf-preview.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/cpf-preview.cmd) | Ultra-fast universal file and directory preview helper for `cpf` (fzf). |
| [`open-terminal-here.exe`](file:///C:/Users/moham/Documents/myenv/scripts/open-terminal-here.exe) | Native fast launcher to open RtlTerminal (default), CMD, or PowerShell at active File Explorer path. |
| [`open-terminal-here.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/open-terminal-here.ps1) | PowerShell script to launch RtlTerminal, CMD, or PowerShell at active File Explorer path. |
| [`OpenTerminalHere.cs`](file:///C:/Users/moham/Documents/myenv/scripts/OpenTerminalHere.cs) | C# source code for `open-terminal-here.exe`. |
| [`sudo.cmd`](file:///C:/Users/moham/Documents/myenv/scripts/sudo.cmd) | Elevates commands with Administrator privileges in CMD (supports RtlTerminal and CMD). |
| [`capture-screenshot.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/capture-screenshot.ps1) | Instant full screenshot capture script (`Alt + Shift + S`). |
| [`toggle-mute.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/toggle-mute.ps1) | Master audio mute toggle script (`Alt + Shift + M`). |
| [`toggle-window-transparency.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/toggle-window-transparency.ps1) | Window transparency toggle script (`Alt + Shift + Z`). |
| [`smart-tiling-direction.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/smart-tiling-direction.ps1) | Background helper for dynamic window tiling splits. |
| [`focused-window-border.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/focused-window-border.ps1) | Legacy WPF border helper (superseded by native `tools/focused-border/FocusedBorder.exe`). |
| [`setup-arabic-terminal.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/setup-arabic-terminal.ps1) | Installs and configures RtlTerminal, compiles open-terminal-here.exe, sets up wrappers/PATH, and configures Windows Terminal DirectWrite UTF-8 support. |
| [`setup-gemini-config.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/setup-gemini-config.ps1) | Sets up central directory junction linking `%USERPROFILE%\.gemini\config` to `%USERPROFILE%\Documents\myenv\gemini`. |
| [`install-len.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/install-len.ps1) | Automated installer and smart updater for **len (ProjectLens)** CLI tool from remote GitHub repository. |
| [`install-lensbridge.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/install-lensbridge.ps1) | Automated installer, repository manager (`D:\git\LensBridge`), isolated venv builder, and background service manager for **LensBridge Server**. |
| [`install-micro.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/install-micro.ps1) | Installs Micro text editor via WinGet, Scoop, or direct GitHub release fallback. |
| [`setup-micro.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/setup-micro.ps1) | Configures Micro text editor for VS Code parity, links configurations, installs `filemanager` plugin, and sets Git default editor. |
| [`ignore-focused-window.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/ignore-focused-window.ps1) | Toggles ignore state for focused window, shrinks & centers dialogs, and persists rules to GlazeWM config (`Alt + Shift + I` toggle, `-List` to view). |
| [`glazewm-app-ignore-picker.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/glazewm-app-ignore-picker.ps1) | YASB top-bar popup UI picker to select/unselect applications ignored by GlazeWM (`-CountOnly` for bar badge). |
| [`docs.ps1`](file:///C:/Users/moham/Documents/myenv/scripts/docs.ps1) | Interactive CLI documentation viewer. |
