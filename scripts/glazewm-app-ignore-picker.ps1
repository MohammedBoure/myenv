<#
.SYNOPSIS
    Popup UI picker to manage applications ignored by GlazeWM, triggered from YASB top bar.
.DESCRIPTION
    Displays currently running windowed applications and already-ignored applications with checkboxes.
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
$startMarker = '# --- USER CUSTOM IGNORED APPS (Managed via YASB) ---'
$endMarker = '# --- END USER CUSTOM IGNORED APPS ---'

function Get-IgnoredAppsFromConfig {
    param([string]$Path)

    $ignored = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-Path $Path)) { return $ignored }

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
        if ($inBlock -and $trimmed -match '^\#\s*Ignore App:\s*(.+)$') {
            $proc = $Matches[1].Trim()
            if ($proc) { [void]$ignored.Add($proc) }
        }
    }
    return $ignored
}

if ($CountOnly) {
    $count = (Get-IgnoredAppsFromConfig -Path $configPath).Count
    Write-Output $count
    exit 0
}

# Single-instance guard so clicking the bar button toggles/focuses cleanly
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\MyEnvGlazeWMIgnorePicker', [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

    $excludedSystemProcs = @(
        'yasb', 'glazewm', 'glazewm-watcher', 'FocusedBorder', 'tacky-borders',
        'QuickTranslate', 'QuickSymbols', 'TextInputHost', 'ShellExperienceHost',
        'SearchHost', 'StartMenuExperienceHost', 'SystemSettings', 'ApplicationFrameHost',
        'LockApp', 'dwm', 'csrss', 'winlogon', 'taskhostw', 'sihost'
    )

    $ignoredSet = Get-IgnoredAppsFromConfig -Path $configPath
    $appMap = @{}

    # 1. Query windows directly from GlazeWM (most accurate source for managed processName + title)
    $glazewmExe = Join-Path $env:ProgramFiles 'glzr.io\GlazeWM\cli\glazewm.exe'
    if (-not (Test-Path $glazewmExe)) { $glazewmExe = 'glazewm.exe' }

    try {
        $rawJson = & $glazewmExe query windows 2>$null
        if ($rawJson) {
            $parsed = $rawJson | ConvertFrom-Json
            if ($parsed.success -and $parsed.data -and $parsed.data.windows) {
                foreach ($w in $parsed.data.windows) {
                    $name = [string]$w.processName
                    if ([string]::IsNullOrWhiteSpace($name)) { continue }
                    if ($excludedSystemProcs -contains $name) { continue }
                    $title = [string]$w.title
                    if ($title.Length -gt 52) { $title = $title.Substring(0, 49) + '...' }

                    if (-not $appMap.ContainsKey($name)) {
                        $appMap[$name] = [PSCustomObject]@{
                            ProcessName = $name
                            Description = if ($title) { $title } else { 'نافذة نشطة' }
                            IsRunning   = $true
                            IsIgnored   = $ignoredSet.Contains($name)
                        }
                    }
                }
            }
        }
    } catch {
        # Fallback handled below
    }

    # 2. Fallback / supplement via Win32 EnumWindows for visible windows not in GlazeWM (e.g. already ignored)
    if (-not ([System.Management.Automation.PSTypeName]'Win32WindowEnum').Type) {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public class Win32WindowEnum {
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

    foreach ($entry in [Win32WindowEnum]::GetVisibleWindows()) {
        $name = $entry[0]
        $title = $entry[1]
        if ([string]::IsNullOrWhiteSpace($name) -or ($excludedSystemProcs -contains $name)) { continue }
        if ($title -match 'myenv-glazewm-ignore-picker|myenv-app-launcher|myenv-ignore-toast') { continue }
        if ($title.Length -gt 52) { $title = $title.Substring(0, 49) + '...' }

        if (-not $appMap.ContainsKey($name)) {
            $appMap[$name] = [PSCustomObject]@{
                ProcessName = $name
                Description = $title
                IsRunning   = $true
                IsIgnored   = $ignoredSet.Contains($name)
            }
        }
    }

    # 2. Ensure already-ignored apps appear even if not currently running
    foreach ($ignoredName in $ignoredSet) {
        if (-not $appMap.ContainsKey($ignoredName)) {
            $appMap[$ignoredName] = [PSCustomObject]@{
                ProcessName = $ignoredName
                Description = 'مستثنى حالياً (غير مفتوح الآن)'
                IsRunning   = $false
                IsIgnored   = $true
            }
        }
    }

    # Build observable list sorted: Ignored first, then Running alphabetically
    $allItems = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $sorted = $appMap.Values | Sort-Object @{Expression = 'IsIgnored'; Descending = $true }, @{Expression = 'ProcessName'; Descending = $false }
    foreach ($item in $sorted) {
        [void]$allItems.Add($item)
    }

    function Save-IgnoredAppsToConfig {
        param(
            [string]$Path,
            [string[]]$SelectedProcesses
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

        $newBlock = [System.Collections.Generic.List[string]]::new()
        $newBlock.Add("      $startMarker")
        foreach ($proc in ($SelectedProcesses | Sort-Object -Unique)) {
            $escaped = [Regex]::Escape($proc)
            $newBlock.Add("      # Ignore App: $proc")
            $newBlock.Add("      - window_process: { regex: '(?i)^$escaped$' }")
        }
        $newBlock.Add("      $endMarker")

        if ($startIdx -ge 0 -and $endIdx -ge $startIdx) {
            $lines.RemoveRange($startIdx, ($endIdx - $startIdx + 1))
            $lines.InsertRange($startIdx, $newBlock)
        } else {
            # Fallback: insert right after the first `match:` under `window_rules:`
            $inserted = $false
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i].Trim() -eq 'match:') {
                    $lines.InsertRange($i + 1, $newBlock)
                    $inserted = $true
                    break
                }
            }
            if (-not $inserted) {
                throw "Could not find 'match:' section under window_rules in $Path"
            }
        }

        [System.IO.File]::WriteAllLines($Path, $lines, $utf8NoBom)

        $glazewmExe = Join-Path $env:ProgramFiles 'glzr.io\GlazeWM\cli\glazewm.exe'
        if (-not (Test-Path $glazewmExe)) { $glazewmExe = 'glazewm.exe' }
        & $glazewmExe command wm-reload-config 2>$null | Out-Null
    }

    [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="myenv-glazewm-ignore-picker"
        Width="400" Height="470"
        WindowStyle="None"
        ResizeMode="NoResize"
        AllowsTransparency="False"
        Background="#121212"
        BorderBrush="#2E2E2E"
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
                    <TextBlock Text="استثناء البرامج من مدير النوافذ" Foreground="#F5F5F5" FontSize="13.5" FontWeight="SemiBold"/>
                    <TextBlock x:Name="SubtitleText" Text="حدد البرامج التي لا تريد تقسيم نوافذها" Foreground="#9E9E9E" FontSize="11" Margin="0,2,0,0"/>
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
                           Text="ابحث عن اسم البرنامج..."
                           Foreground="#757575"
                           FontSize="12"
                           Margin="10,7,10,0"
                           IsHitTestVisible="False"
                           FlowDirection="RightToLeft"/>
            </Grid>
        </Border>

        <!-- App List -->
        <ListBox x:Name="AppListBox"
                 Grid.Row="2"
                 Background="#121212"
                 BorderThickness="0"
                 ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 Padding="6,6">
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
        return ($item.ProcessName -like "*$q*") -or ($item.Description -like "*$q*")
    }
    $appListBox.ItemsSource = $view

    $updateCount = {
        $n = ($allItems | Where-Object { $_.IsIgnored }).Count
        $countBadge.Text = "$n مستثنى"
    }
    & $updateCount

    # Update count when any checkbox is clicked
    $appListBox.AddHandler(
        [System.Windows.Controls.Primitives.ToggleButton]::CheckedEvent,
        [System.Windows.RoutedEventHandler]{ & $updateCount }
    )
    $appListBox.AddHandler(
        [System.Windows.Controls.Primitives.ToggleButton]::UncheckedEvent,
        [System.Windows.RoutedEventHandler]{ & $updateCount }
    )

    $searchBox.Add_TextChanged({
        $searchPlaceholder.Visibility = if ([string]::IsNullOrEmpty($searchBox.Text)) {
            [System.Windows.Visibility]::Visible
        } else {
            [System.Windows.Visibility]::Collapsed
        }
        $view.Refresh()
    })

    $script:isBrowsingFile = $false

    $browseBtn.Add_Click({
        $script:isBrowsingFile = $true
        try {
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Title = 'اختر ملف البرنامج (.exe)'
            $dlg.Filter = 'Executable Files (*.exe)|*.exe'
            $dlg.InitialDirectory = $env:ProgramFiles
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                $procName = [System.IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
                $existing = $allItems | Where-Object { $_.ProcessName -ieq $procName } | Select-Object -First 1
                if ($existing) {
                    $existing.IsIgnored = $true
                } else {
                    $newItem = [PSCustomObject]@{
                        ProcessName = $procName
                        Description = $dlg.FileName
                        IsRunning   = $false
                        IsIgnored   = $true
                    }
                    $allItems.Insert(0, $newItem)
                }
                $view.Refresh()
                & $updateCount
            }
        } finally {
            $script:isBrowsingFile = $false
            $window.Activate() | Out-Null
        }
    })

    $cancelBtn.Add_Click({ $window.Close() })
    $closeHeaderBtn.Add_Click({ $window.Close() })

    $saveBtn.Add_Click({
        $selected = @($allItems | Where-Object { $_.IsIgnored } | ForEach-Object { $_.ProcessName })
        Save-IgnoredAppsToConfig -Path $configPath -SelectedProcesses $selected
        $window.Close()
    })

    $window.Add_KeyDown({
        if ($_.Key -eq [System.Windows.Input.Key]::Escape) {
            $window.Close()
        }
    })

    # Position popup near mouse cursor, clamped to the current monitor work area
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
    $top = ($cursor.Y / $dpiY) + 12

    if ($left -lt ($workLeft + 8)) { $left = $workLeft + 8 }
    if (($left + $window.Width) -gt ($workRight - 8)) { $left = $workRight - $window.Width - 8 }
    if ($top -lt ($workTop + 8)) { $top = $workTop + 8 }
    if (($top + $window.Height) -gt ($workBottom - 8)) { $top = $workBottom - $window.Height - 8 }

    $window.Left = $left
    $window.Top = $top

    $window.Add_Loaded({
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
