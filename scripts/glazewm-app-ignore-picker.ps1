<#
.SYNOPSIS
    Popup UI picker to manage applications ignored by GlazeWM, grouped by Workspace, triggered from YASB top bar.
.DESCRIPTION
    Displays all GlazeWM workspaces and the applications inside each workspace with checkboxes.
    Updates the `# --- USER CUSTOM IGNORED APPS (Managed via YASB) ---` block in GlazeWM config.yaml
    and reloads GlazeWM configuration immediately.

    CLI Options:
      -CountOnly : Prints the count of custom ignored apps and exits (for YASB widget label).
#>

[CmdletBinding()]
param(
    [switch]$CountOnly
)

$ErrorActionPreference = 'Stop'

$configPath = Join-Path $env:USERPROFILE 'Documents\myenv\glazewm\config.yaml'
if (-not (Test-Path $configPath)) {
    $configPath = Join-Path $env:USERPROFILE '.glzr\glazewm\config.yaml'
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$startMarker = '# --- USER CUSTOM FLOATING APPS (Managed via YASB) ---'
$endMarker = '# --- END USER CUSTOM FLOATING APPS ---'

function Get-IgnoredAppsFromConfig {
    param([string]$Path)

    $ignored = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-Path $Path)) { return ,$ignored }

    $lines = [System.IO.File]::ReadAllLines($Path, $utf8NoBom)
    $inBlock = $false

    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -eq $startMarker) {
            $inBlock = $true
            continue
        }
        if ($trimmed -eq $endMarker) {
            $inBlock = $false
            break
        }
        if ($inBlock -and $trimmed -match '^\#\s*(?:Float|Ignore) App:\s*(.+)$') {
            $proc = $Matches[1].Trim()
            if ($proc) { [void]$ignored.Add($proc) }
        }
    }
    return ,$ignored
}

if ($CountOnly) {
    $count = (Get-IgnoredAppsFromConfig -Path $configPath).Count
    Write-Output $count
    exit 0
}

# Single-instance guard so clicking the bar button doesn't stack duplicate popups
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\MyEnvGlazeWMIgnorePicker', [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

    if (-not ([System.Management.Automation.PSTypeName]'Win32PickerHelper').Type) {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public class Win32PickerHelper {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    public static List<string[]> GetVisibleWindows() {
        var result = new List<string[]>();
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            int len = GetWindowTextLength(hWnd);
            if (len <= 0) return true;
            var sb = new StringBuilder(len + 1);
            GetWindowText(hWnd, sb, sb.Capacity);
            string title = sb.ToString();
            if (string.IsNullOrWhiteSpace(title)) return true;
            uint pid = 0;
            GetWindowThreadProcessId(hWnd, out pid);
            try {
                var p = Process.GetProcessById((int)pid);
                result.Add(new string[] { p.ProcessName, title });
            } catch {}
            return true;
        }, IntPtr.Zero);
        return result;
    }
}
"@
    }

    $excludedSystemProcs = @(
        'yasb', 'glazewm', 'glazewm-watcher', 'FocusedBorder', 'tacky-borders',
        'QuickTranslate', 'QuickSymbols', 'TextInputHost', 'ShellExperienceHost',
        'SearchHost', 'StartMenuExperienceHost', 'SystemSettings', 'ApplicationFrameHost',
        'LockApp', 'dwm', 'csrss', 'winlogon', 'taskhostw', 'sihost'
    )

    $ignoredSet = Get-IgnoredAppsFromConfig -Path $configPath
    $glazewmExe = Join-Path $env:ProgramFiles 'glzr.io\GlazeWM\cli\glazewm.exe'
    if (-not (Test-Path $glazewmExe)) { $glazewmExe = 'glazewm.exe' }

    function Get-WindowsFromNode {
        param($Node)
        $list = New-Object System.Collections.Generic.List[object]
        if ($null -eq $Node) { return $list }
        if ($Node.type -eq 'window') {
            $list.Add($Node)
        } elseif ($Node.children) {
            foreach ($child in $Node.children) {
                foreach ($w in (Get-WindowsFromNode -Node $child)) {
                    $list.Add($w)
                }
            }
        }
        return $list
    }

    # Build grouped items: Workspace header + window/app items
    # Each item has: IsHeader (bool), WorkspaceLabel (string), ProcessName (string), Description (string), IsIgnored (bool)
    $allItems = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $seenInWorkspaces = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)

    try {
        $wsJson = & $glazewmExe query workspaces 2>$null
        if ($wsJson) {
            $wsParsed = $wsJson | ConvertFrom-Json
            if ($wsParsed.success -and $wsParsed.data -and $wsParsed.data.workspaces) {
                foreach ($ws in $wsParsed.data.workspaces) {
                    $windows = Get-WindowsFromNode -Node $ws
                    $wsProcs = @{}
                    foreach ($w in $windows) {
                        $proc = [string]$w.processName
                        if ([string]::IsNullOrWhiteSpace($proc) -or ($excludedSystemProcs -contains $proc)) { continue }
                        $title = [string]$w.title
                        if ($title.Length -gt 48) { $title = $title.Substring(0, 45) + '...' }
                        if (-not $wsProcs.ContainsKey($proc)) {
                            $wsProcs[$proc] = $title
                        }
                    }

                    if ($wsProcs.Count -gt 0) {
                        $wsName = if ($ws.displayName) { $ws.displayName } else { $ws.name }
                        $activeTag = if ($ws.isDisplayed) { '  (نشطة)' } else { '' }
                        [void]$allItems.Add([PSCustomObject]@{
                            IsHeader       = $true
                            WorkspaceLabel = "مساحة العمل $wsName$activeTag"
                            ProcessName    = ''
                            Description    = "$($wsProcs.Count) برنامج"
                            IsIgnored      = $false
                        })

                        foreach ($proc in ($wsProcs.Keys | Sort-Object)) {
                            [void]$seenInWorkspaces.Add($proc)
                            [void]$allItems.Add([PSCustomObject]@{
                                IsHeader       = $false
                                WorkspaceLabel = "مساحة العمل $wsName"
                                ProcessName    = $proc
                                Description    = $wsProcs[$proc]
                                IsIgnored      = $ignoredSet.Contains($proc)
                            })
                        }
                    }
                }
            }
        }
    } catch {
        # Fallback to Win32 below
    }

    # Add already-ignored apps (e.g. currently unmanaged by GlazeWM because they are ignored)
    $visibleWinMap = @{}
    foreach ($entry in [Win32PickerHelper]::GetVisibleWindows()) {
        $pName = $entry[0]
        $pTitle = $entry[1]
        if ([string]::IsNullOrWhiteSpace($pName) -or ($excludedSystemProcs -contains $pName)) { continue }
        if ($pTitle -match 'myenv-glazewm-ignore-picker|myenv-app-launcher|myenv-ignore-toast') { continue }
        if (-not $visibleWinMap.ContainsKey($pName)) {
            if ($pTitle.Length -gt 48) { $pTitle = $pTitle.Substring(0, 45) + '...' }
            $visibleWinMap[$pName] = $pTitle
        }
    }

    $extraIgnored = @($ignoredSet | Where-Object { -not $seenInWorkspaces.Contains($_) } | Sort-Object)
    if ($extraIgnored.Count -gt 0) {
        [void]$allItems.Add([PSCustomObject]@{
            IsHeader       = $true
            WorkspaceLabel = 'برامج مستثناة حالياً'
            ProcessName    = ''
            Description    = "$($extraIgnored.Count) برنامج"
            IsIgnored      = $false
        })
        foreach ($proc in $extraIgnored) {
            $desc = if ($visibleWinMap.ContainsKey($proc)) { $visibleWinMap[$proc] } else { 'مستثنى من مدير النوافذ' }
            [void]$allItems.Add([PSCustomObject]@{
                IsHeader       = $false
                WorkspaceLabel = 'برامج مستثناة حالياً'
                ProcessName    = $proc
                Description    = $desc
                IsIgnored      = $true
            })
        }
    }

    function Save-IgnoredAppsToConfig {
        param(
            [string]$Path,
            [string[]]$SelectedProcesses,
            [System.Collections.Generic.HashSet[string]]$PreviouslySelected
        )

        if (-not (Test-Path $Path)) {
            throw "GlazeWM config not found at $Path"
        }

        $lines = [System.Collections.Generic.List[string]]::new(
            [System.IO.File]::ReadAllLines($Path, $utf8NoBom)
        )

        $startIdx = -1
        $endIdx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $t = $lines[$i].Trim()
            if ($t -eq $startMarker) { $startIdx = $i }
            elseif ($t -eq $endMarker -and $startIdx -ge 0) { $endIdx = $i; break }
        }

        $uniqueSelected = @($SelectedProcesses | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)

        $newBlock = [System.Collections.Generic.List[string]]::new()
        $newBlock.Add("  $startMarker")
        if ($uniqueSelected.Count -gt 0) {
            $newBlock.Add("  - commands: ['set-floating']")
            $newBlock.Add("    match:")
            foreach ($proc in $uniqueSelected) {
                $escaped = [Regex]::Escape($proc)
                $newBlock.Add("      # Float App: $proc")
                $newBlock.Add("      - window_process: { regex: '(?i)^$escaped$' }")
            }
        }
        $newBlock.Add("  $endMarker")

        if ($startIdx -ge 0 -and $endIdx -ge $startIdx) {
            $lines.RemoveRange($startIdx, ($endIdx - $startIdx + 1))
            $lines.InsertRange($startIdx, $newBlock)
        } else {
            # Insert right after NetLimiter floating rule or before `# Ignores any Zebar`
            $insertAt = $lines.Count
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match 'NetLimiter|nlclient') {
                    $insertAt = $i + 1
                    break
                }
            }
            $lines.InsertRange($insertAt, $newBlock)
        }

        [System.IO.File]::WriteAllLines($Path, $lines, $utf8NoBom)
        & $glazewmExe command wm-reload-config 2>$null | Out-Null

        # Apply immediately to currently open windows so user doesn't need to reopen them
        try {
            $selectedSet = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($s in $uniqueSelected) { [void]$selectedSet.Add($s) }

            $winJson = & $glazewmExe query windows 2>$null
            if ($winJson) {
                $winParsed = $winJson | ConvertFrom-Json
                if ($winParsed.success -and $winParsed.data -and $winParsed.data.windows) {
                    foreach ($w in $winParsed.data.windows) {
                        $pName = [string]$w.processName
                        if ([string]::IsNullOrWhiteSpace($pName)) { continue }
                        if ($selectedSet.Contains($pName)) {
                            & $glazewmExe command --id $w.id set-floating 2>$null | Out-Null
                        } elseif ($PreviouslySelected -and $PreviouslySelected.Contains($pName)) {
                            & $glazewmExe command --id $w.id set-tiling 2>$null | Out-Null
                        }
                    }
                }
            }
        } catch {
            # Non-fatal if live window update fails
        }
    }

    [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="myenv-glazewm-ignore-picker"
        Width="430" Height="500"
        WindowStyle="None"
        ResizeMode="NoResize"
        AllowsTransparency="False"
        Background="#121212"
        BorderBrush="#333333"
        BorderThickness="1"
        Topmost="True"
        ShowInTaskbar="False"
        FontFamily="Segoe UI Variable, Segoe UI, Tahoma">
    <Grid Margin="0">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header -->
        <Border Grid.Row="0" Background="#181818" BorderBrush="#2A2A2A" BorderThickness="0,0,0,1" Padding="12,10">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Orientation="Vertical" FlowDirection="RightToLeft">
                    <TextBlock Text="استثناء البرامج حسب مساحات العمل" Foreground="#F5F5F5" FontSize="13.5" FontWeight="SemiBold"/>
                    <TextBlock Text="حدد البرامج التي لا تريد تقسيم نوافذها في GlazeWM" Foreground="#9E9E9E" FontSize="11" Margin="0,2,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border Background="#222222" BorderBrush="#333333" BorderThickness="1" Padding="7,3" VerticalAlignment="Center" Margin="0,0,6,0">
                        <TextBlock x:Name="CountBadge" Text="0 مستثنى" Foreground="#E0E0E0" FontSize="11" FlowDirection="RightToLeft"/>
                    </Border>
                    <Button x:Name="CloseHeaderBtn" Content="✕" Width="24" Height="24"
                            Background="#1E1E1E" Foreground="#BDBDBD" BorderBrush="#333333" BorderThickness="1"
                            FontSize="11" Cursor="Hand" VerticalAlignment="Center"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Search Box -->
        <Border Grid.Row="1" Background="#151515" BorderBrush="#262626" BorderThickness="0,0,0,1" Padding="10,8">
            <Grid>
                <TextBox x:Name="SearchBox"
                         Background="#1C1C1C"
                         Foreground="#F5F5F5"
                         CaretBrush="#FFFFFF"
                         BorderBrush="#333333"
                         BorderThickness="1"
                         Padding="8,6"
                         FontSize="12"
                         FlowDirection="RightToLeft"/>
                <TextBlock x:Name="SearchPlaceholder"
                           Text="ابحث عن برنامج أو مساحة عمل..."
                           Foreground="#757575"
                           FontSize="12"
                           Margin="10,7,10,0"
                           IsHitTestVisible="False"
                           FlowDirection="RightToLeft"/>
            </Grid>
        </Border>

        <!-- Workspaces & Apps List -->
        <ListBox x:Name="AppListBox"
                 Grid.Row="2"
                 Background="#121212"
                 BorderThickness="0"
                 ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 Padding="8,6">
            <ListBox.ItemContainerStyle>
                <Style TargetType="ListBoxItem">
                    <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
                    <Setter Property="Padding" Value="0"/>
                    <Setter Property="Margin" Value="0,0,0,4"/>
                    <Setter Property="Background" Value="Transparent"/>
                    <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ListBoxItem">
                                <Border x:Name="ItemBorder" Background="#181818" BorderBrush="#252525" BorderThickness="1" Padding="8,7">
                                    <ContentPresenter/>
                                </Border>
                                <ControlTemplate.Triggers>
                                    <DataTrigger Binding="{Binding IsHeader}" Value="True">
                                        <Setter TargetName="ItemBorder" Property="Background" Value="#141414"/>
                                        <Setter TargetName="ItemBorder" Property="BorderBrush" Value="#2C2C2C"/>
                                        <Setter TargetName="ItemBorder" Property="BorderThickness" Value="0,0,0,1"/>
                                        <Setter TargetName="ItemBorder" Property="Padding" Value="4,6,4,4"/>
                                        <Setter Property="IsHitTestVisible" Value="False"/>
                                    </DataTrigger>
                                    <Trigger Property="IsMouseOver" Value="True">
                                        <Setter TargetName="ItemBorder" Property="Background" Value="#222222"/>
                                        <Setter TargetName="ItemBorder" Property="BorderBrush" Value="#3A3A3A"/>
                                    </Trigger>
                                </ControlTemplate.Triggers>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Style>
            </ListBox.ItemContainerStyle>
            <ListBox.ItemTemplate>
                <DataTemplate>
                    <Grid>
                        <!-- Workspace Group Header -->
                        <Grid x:Name="HeaderPanel" Visibility="Collapsed" FlowDirection="RightToLeft">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Grid.Column="0" Text="{Binding WorkspaceLabel}" Foreground="#FFFFFF" FontSize="12" FontWeight="SemiBold"/>
                            <TextBlock Grid.Column="1" Text="{Binding Description}" Foreground="#8A8A8A" FontSize="11"/>
                        </Grid>

                        <!-- App Item -->
                        <Grid x:Name="AppPanel" Visibility="Visible">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <CheckBox Grid.Column="0"
                                      IsChecked="{Binding IsIgnored, Mode=TwoWay}"
                                      VerticalAlignment="Center"
                                      Margin="2,0,10,0"
                                      Cursor="Hand"/>
                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                <TextBlock Text="{Binding ProcessName}" Foreground="#F5F5F5" FontSize="12.5" FontWeight="SemiBold"/>
                                <TextBlock Text="{Binding Description}" Foreground="#9E9E9E" FontSize="11" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                            </StackPanel>
                        </Grid>
                    </Grid>
                    <DataTemplate.Triggers>
                        <DataTrigger Binding="{Binding IsHeader}" Value="True">
                            <Setter TargetName="HeaderPanel" Property="Visibility" Value="Visible"/>
                            <Setter TargetName="AppPanel" Property="Visibility" Value="Collapsed"/>
                        </DataTrigger>
                    </DataTemplate.Triggers>
                </DataTemplate>
            </ListBox.ItemTemplate>
        </ListBox>

        <!-- Footer Buttons -->
        <Border Grid.Row="3" Background="#181818" BorderBrush="#2A2A2A" BorderThickness="0,1,0,0" Padding="10,9">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <Button x:Name="BrowseBtn" Grid.Column="0" Content="+ إضافة .exe"
                        Background="#1E1E1E" Foreground="#E0E0E0" BorderBrush="#333333" BorderThickness="1"
                        Padding="10,6" FontSize="11.5" Cursor="Hand" FlowDirection="RightToLeft"/>

                <Button x:Name="CancelBtn" Grid.Column="2" Content="إلغاء"
                        Background="#1E1E1E" Foreground="#D0D0D0" BorderBrush="#333333" BorderThickness="1"
                        Padding="14,6" Margin="0,0,8,0" FontSize="12" Cursor="Hand"/>

                <Button x:Name="SaveBtn" Grid.Column="3" Content="حفظ وتطبيق"
                        Background="#FFFFFF" Foreground="#000000" BorderBrush="#FFFFFF" BorderThickness="1"
                        Padding="16,6" FontSize="12" FontWeight="SemiBold" Cursor="Hand"/>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)

    $searchBox = $window.FindName('SearchBox')
    $searchPlaceholder = $window.FindName('SearchPlaceholder')
    $appListBox = $window.FindName('AppListBox')
    $countBadge = $window.FindName('CountBadge')
    $closeHeaderBtn = $window.FindName('CloseHeaderBtn')
    $browseBtn = $window.FindName('BrowseBtn')
    $cancelBtn = $window.FindName('CancelBtn')
    $saveBtn = $window.FindName('SaveBtn')

    $view = [System.Windows.Data.CollectionViewSource]::GetDefaultView($allItems)
    $view.Filter = {
        param($item)
        $q = $searchBox.Text.Trim()
        if ([string]::IsNullOrEmpty($q)) { return $true }
        if ($item.IsHeader) { return $item.WorkspaceLabel -like "*$q*" }
        return ($item.ProcessName -like "*$q*") -or ($item.Description -like "*$q*") -or ($item.WorkspaceLabel -like "*$q*")
    }
    $appListBox.ItemsSource = $view

    $updateCount = {
        $uniqueSelected = @($allItems | Where-Object { -not $_.IsHeader -and $_.IsIgnored } | ForEach-Object { $_.ProcessName } | Select-Object -Unique)
        $countBadge.Text = "$($uniqueSelected.Count) مستثنى"
    }
    & $updateCount

    # Sync checkbox state across workspaces for the same ProcessName (deferred to avoid re-entrancy)
    $syncProcessCheck = {
        param($sourceItem, [bool]$isChecked)
        if (-not $sourceItem -or [string]::IsNullOrEmpty($sourceItem.ProcessName)) { return }
        $changedOthers = $false
        foreach ($other in $allItems) {
            if (-not $other.IsHeader -and ($other -ne $sourceItem) -and ($other.ProcessName -ieq $sourceItem.ProcessName)) {
                $other.IsIgnored = $isChecked
                $changedOthers = $true
            }
        }
        if ($changedOthers) {
            $window.Dispatcher.BeginInvoke(
                [Action]{ $view.Refresh() },
                [System.Windows.Threading.DispatcherPriority]::Background
            ) | Out-Null
        }
        & $updateCount
    }

    $appListBox.AddHandler(
        [System.Windows.Controls.Primitives.ToggleButton]::CheckedEvent,
        [System.Windows.RoutedEventHandler]{
            param($sender, $e)
            & $syncProcessCheck $e.OriginalSource.DataContext $true
        }
    )
    $appListBox.AddHandler(
        [System.Windows.Controls.Primitives.ToggleButton]::UncheckedEvent,
        [System.Windows.RoutedEventHandler]{
            param($sender, $e)
            & $syncProcessCheck $e.OriginalSource.DataContext $false
        }
    )

    $searchBox.Add_TextChanged({
        $searchPlaceholder.Visibility = if ([string]::IsNullOrEmpty($searchBox.Text)) {
            [System.Windows.Visibility]::Visible
        } else {
            [System.Windows.Visibility]::Collapsed
        }
        $view.Refresh()
    })

    $browseBtn.Add_Click({
        $window.Topmost = $false
        try {
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Title = 'Open'
            $dlg.Filter = 'Executable Files (*.exe)|*.exe'
            $dlg.InitialDirectory = $env:ProgramFiles
            if ($dlg.ShowDialog($window) -eq $true) {
                $procName = [System.IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
                $existing = @($allItems | Where-Object { -not $_.IsHeader -and $_.ProcessName -ieq $procName })
                if ($existing.Count -gt 0) {
                    foreach ($ex in $existing) { $ex.IsIgnored = $true }
                } else {
                    $allItems.Add([PSCustomObject]@{
                        IsHeader       = $false
                        WorkspaceLabel = 'مضاف يدوياً'
                        ProcessName    = $procName
                        Description    = $dlg.FileName
                        IsIgnored      = $true
                    })
                }
                $view.Refresh()
                & $updateCount
            }
        } finally {
            $window.Topmost = $true
            $window.Activate() | Out-Null
        }
    })

    $cancelBtn.Add_Click({ $window.Close() })
    $closeHeaderBtn.Add_Click({ $window.Close() })

    $saveBtn.Add_Click({
        $selected = @($allItems | Where-Object { -not $_.IsHeader -and $_.IsIgnored } | ForEach-Object { $_.ProcessName } | Select-Object -Unique)
        Save-IgnoredAppsToConfig -Path $configPath -SelectedProcesses $selected -PreviouslySelected $ignoredSet
        $window.Close()
    })

    $window.Add_KeyDown({
        if ($_.Key -eq [System.Windows.Input.Key]::Escape) {
            $window.Close()
        }
    })

    # Position popup near top-left under the YASB bar (or cursor), clamped to screen work area
    $cursor = [System.Windows.Forms.Cursor]::Position
    $screen = [System.Windows.Forms.Screen]::FromPoint($cursor)
    $dpiX = 1.0
    $dpiY = 1.0
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    try {
        $dpiX = $g.DpiX / 96.0
        $dpiY = $g.DpiY / 96.0
    } finally {
        $g.Dispose()
    }

    $workLeft = $screen.WorkingArea.Left / $dpiX
    $workTop = $screen.WorkingArea.Top / $dpiY
    $workRight = $screen.WorkingArea.Right / $dpiX
    $workBottom = $screen.WorkingArea.Bottom / $dpiY

    $left = ($cursor.X / $dpiX) - ($window.Width / 2)
    $top = $workTop + 6

    if ($left -lt ($workLeft + 8)) { $left = $workLeft + 8 }
    if (($left + $window.Width) -gt ($workRight - 8)) { $left = $workRight - $window.Width - 8 }
    if (($top + $window.Height) -gt ($workBottom - 8)) { $top = $workBottom - $window.Height - 8 }

    $window.Left = $left
    $window.Top = $top

    $window.Add_Loaded({
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
        [Win32PickerHelper]::SetForegroundWindow($hwnd) | Out-Null
        $window.Activate() | Out-Null
        $searchBox.Focus() | Out-Null
    })

    [void]$window.ShowDialog()
} finally {
    if ($mutex) {
        $mutex.ReleaseMutex() | Out-Null
        $mutex.Dispose()
    }
}
