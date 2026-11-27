<#
  panel.ps1 -- LuaMod control panel (a small always-on-top window beside / over the game).

  It draws whatever the in-game feature menu publishes and sends clicks back; all logic
  stays in the Lua side. The two talk through two files under
      <Mods>\data\system\interface\panel\   state.json (game -> panel)  command.json (panel -> game)

  The show/hide key (";" by default) is read by the game, so nothing is grabbed globally:
  the game flips "visible" in state.json and this window follows it.

  usage:
      panel.ps1                  show the panel now
      panel.ps1 -StartHidden     wait hidden until the key is pressed in game (used by inject\run.ps1)
      panel.ps1 -ModsDir <path>  Mods folder next to the game exe (default: ..\..\AzurPromilia_Game\Mods)
      panel.ps1 -SelfTest        build the UI from the current state, send one command, exit (no window)

  NOTE: this file must stay UTF-8 *with BOM* (Windows PowerShell 5.1 reads BOM-less files as ANSI).
#>
param(
    [string]$ModsDir = "",
    [switch]$StartHidden,
    [switch]$SelfTest,
    [string]$Snapshot = "",      # with -SelfTest: also render the window off-screen into this PNG
    [string]$SnapshotPage = ""   # page id to show in that picture (default: the last page)
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not $ModsDir) { $ModsDir = Join-Path $PSScriptRoot "..\..\AzurPromilia_Game\Mods" }
$ModsDir     = [IO.Path]::GetFullPath($ModsDir)
$PanelDir    = Join-Path $ModsDir "data\system\interface\panel"
$StatePath   = Join-Path $PanelDir "state.json"
$CommandPath = Join-Path $PanelDir "command.json"
$Utf8        = New-Object System.Text.UTF8Encoding($false)

$StaleSeconds   = 5      # no heartbeat for this long = not connected
$PendingSeconds = 3      # a click not acknowledged for this long = no response

function Get-UnixNow { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

function Read-PanelState {
    if (-not (Test-Path -LiteralPath $StatePath)) { return $null }
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $text = [IO.File]::ReadAllText($StatePath, $Utf8)
            if ($text.Trim().Length -eq 0) { return $null }
            return ($text | ConvertFrom-Json)
        } catch {
            # the game replaces the file a few times per second; a clash is normal
            Start-Sleep -Milliseconds 15
        }
    }
    return $null
}

function Send-PanelCommand([string]$Page, [string]$Action, $Argument) {
    if (-not (Test-Path -LiteralPath $PanelDir)) {
        $script:ResultText = "找不到面板目录：$PanelDir"
        return $null
    }
    $id = [Guid]::NewGuid().ToString("N")
    $command = [ordered]@{ id = $id; page = $Page; action = $Action; issued_at = (Get-UnixNow) }
    if ($null -ne $Argument) { $command.argument = [string]$Argument }
    $temporary = "$CommandPath.$id.tmp"
    [IO.File]::WriteAllText($temporary, ($command | ConvertTo-Json -Compress), $Utf8)
    Move-Item -LiteralPath $temporary -Destination $CommandPath -Force
    $script:Pending = @{ id = $id; at = (Get-Date) }
    return $id
}

# ---------------------------------------------------------------- window
Add-Type -WarningAction SilentlyContinue -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System.Windows.Forms;
public class LuaModPanelForm : Form {
    // shown by the game key: must not take the keyboard away from the game
    protected override bool ShowWithoutActivation { get { return true; } }
}
"@

[System.Windows.Forms.Application]::EnableVisualStyles()
$font     = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)
$fontBold = New-Object System.Drawing.Font("Microsoft YaHei UI", 11, [System.Drawing.FontStyle]::Bold)

$form = New-Object LuaModPanelForm
$form.Text = "LuaMod 面板"
$form.Font = $font
$form.Size = New-Object System.Drawing.Size(500, 620)
$form.MinimumSize = New-Object System.Drawing.Size(420, 420)
$form.StartPosition = "Manual"
$area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Location = New-Object System.Drawing.Point(($area.Right - 520), ($area.Top + 60))
$form.TopMost = $true
$form.KeyPreview = $true
$form.FormBorderStyle = "SizableToolWindow"

$lblConn = New-Object System.Windows.Forms.Label
$lblConn.Dock = "Top"; $lblConn.Height = 26; $lblConn.Padding = New-Object System.Windows.Forms.Padding(6, 5, 0, 0)

$lblResult = New-Object System.Windows.Forms.Label
$lblResult.Dock = "Bottom"; $lblResult.Height = 26; $lblResult.Padding = New-Object System.Windows.Forms.Padding(6, 5, 0, 0)

$tree = New-Object System.Windows.Forms.TreeView
$tree.Dock = "Left"; $tree.Width = 150
$tree.HideSelection = $false; $tree.ShowLines = $false; $tree.FullRowSelect = $true

$table = New-Object System.Windows.Forms.TableLayoutPanel
$table.Dock = "Fill"; $table.ColumnCount = 1; $table.RowCount = 5
$table.Padding = New-Object System.Windows.Forms.Padding(6, 0, 6, 0)
$absolute = [System.Windows.Forms.SizeType]::Absolute
$percent  = [System.Windows.Forms.SizeType]::Percent
[void]$table.ColumnStyles.Clear()
[void]$table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle($percent, 100)))
[void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($absolute, 30)))
[void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($absolute, 40)))
[void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($absolute, 120)))
[void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($absolute, 40)))
[void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($percent, 100)))

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Dock = "Fill"; $lblTitle.Font = $fontBold; $lblTitle.TextAlign = "MiddleLeft"
$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Dock = "Fill"; $lblSummary.ForeColor = [System.Drawing.SystemColors]::GrayText
$txtStatus = New-Object System.Windows.Forms.TextBox
$txtStatus.Dock = "Fill"; $txtStatus.Multiline = $true; $txtStatus.ReadOnly = $true
$txtStatus.ScrollBars = "Vertical"; $txtStatus.TabStop = $false
$flow = New-Object System.Windows.Forms.FlowLayoutPanel
$flow.Dock = "Fill"; $flow.WrapContents = $false; $flow.AutoScroll = $true
$list = New-Object System.Windows.Forms.ListBox
$list.Dock = "Fill"; $list.IntegralHeight = $false
$table.Controls.Add($lblTitle, 0, 0)
$table.Controls.Add($lblSummary, 0, 1)
$table.Controls.Add($txtStatus, 0, 2)
$table.Controls.Add($flow, 0, 3)
$table.Controls.Add($list, 0, 4)

# docking is resolved from the last control added to the first: edges first, fill last
$form.Controls.Add($table)
$form.Controls.Add($tree)
$form.Controls.Add($lblResult)
$form.Controls.Add($lblConn)

# ---------------------------------------------------------------- state
$script:State = $null
$script:Connected = $false
$script:EverConnected = $false
$script:DisconnectedSince = Get-Date
$script:LastVisible = $null
$script:PageId = $null
$script:TreeSignature = ""
$script:ActionSignature = ""
$script:ItemSignature = ""
$script:Items = @()
$script:Pending = $null
$script:ResultText = ""
$script:Exiting = $false
$script:Rebuilding = $false

function Get-Pages($state) {
    $pages = @()
    if ($null -eq $state) { return $pages }
    foreach ($category in @($state.categories)) {
        foreach ($page in @($category.pages)) { $pages += $page }
    }
    return $pages
}

function Get-CurrentPage {
    foreach ($page in (Get-Pages $script:State)) { if ($page.id -eq $script:PageId) { return $page } }
    return $null
}

function Update-Tree {
    $parts = @()
    foreach ($category in @($script:State.categories)) {
        $parts += "[$($category.id)|$($category.label)]"
        foreach ($page in @($category.pages)) { $parts += "$($page.id)|$($page.label)" }
    }
    $signature = $parts -join ";"
    if ($signature -eq $script:TreeSignature) { return }
    $script:TreeSignature = $signature
    $script:Rebuilding = $true
    $tree.BeginUpdate()
    $tree.Nodes.Clear()
    $selected = $null; $first = $null
    foreach ($category in @($script:State.categories)) {
        $node = $tree.Nodes.Add([string]$category.label)
        foreach ($page in @($category.pages)) {
            $child = $node.Nodes.Add([string]$page.label)
            $child.Tag = [string]$page.id
            if ($null -eq $first) { $first = $child }
            if ($page.id -eq $script:PageId) { $selected = $child }
        }
    }
    $tree.ExpandAll()
    if ($null -eq $selected) { $selected = $first }
    if ($null -ne $selected) { $tree.SelectedNode = $selected; $script:PageId = [string]$selected.Tag }
    else { $script:PageId = $null }
    $tree.EndUpdate()
    $script:Rebuilding = $false
    $script:ActionSignature = ""; $script:ItemSignature = ""
}

function Update-Page {
    $page = Get-CurrentPage
    $usable = $script:Connected -and ($null -eq $script:Pending)
    if ($null -eq $page) {
        $lblTitle.Text = ""; $lblSummary.Text = ""; $txtStatus.Text = ""
        $flow.Controls.Clear(); $list.Items.Clear()
        $script:ActionSignature = ""; $script:ItemSignature = ""; $script:Items = @()
        return
    }
    $lblTitle.Text = [string]$page.caption
    $lblSummary.Text = [string]$page.summary
    $status = (@($page.status) -join "`r`n")
    if ($txtStatus.Text -ne $status) { $txtStatus.Text = $status }

    $actions = @($page.actions)
    $signature = $page.id + "#" + (($actions | ForEach-Object { "$($_.id)|$($_.label)|$($_.group)|$($_.active)" }) -join ";")
    if ($signature -ne $script:ActionSignature) {
        $script:ActionSignature = $signature
        $flow.SuspendLayout()
        $flow.Controls.Clear()
        # buttons that name a group start a new row behind a small label with the group's name;
        # a switch that is on (active) is drawn highlighted
        $group = $null
        $last = $null
        foreach ($action in $actions) {
            if ($action.group -and ([string]$action.group -ne $group)) {
                if ($null -ne $last) { $flow.SetFlowBreak($last, $true) }
                $group = [string]$action.group
                $label = New-Object System.Windows.Forms.Label
                $label.Text = $group
                $label.AutoSize = $false
                $label.Size = New-Object System.Drawing.Size(48, 30)
                $label.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
                $label.ForeColor = [System.Drawing.Color]::DimGray
                $label.Tag = $null
                $flow.Controls.Add($label)
            }
            $button = New-Object System.Windows.Forms.Button
            $button.Text = [string]$action.label
            $button.AutoSize = $true
            $button.MinimumSize = New-Object System.Drawing.Size(84, 30)
            if ($action.active -eq $true) {
                $button.BackColor = [System.Drawing.Color]::FromArgb(63, 108, 190)
                $button.ForeColor = [System.Drawing.Color]::White
            }
            $button.Tag = @{ page = [string]$page.id; action = [string]$action.id; index = [array]::IndexOf($actions, $action) }
            $button.Add_Click({ param($sender, $e) [void](Send-PanelCommand $sender.Tag.page $sender.Tag.action $null); Update-Page })
            $flow.Controls.Add($button)
            $last = $button
        }
        $flow.ResumeLayout()
    }
    foreach ($control in $flow.Controls) {
        if (-not ($control -is [System.Windows.Forms.Button])) { continue }
        $index = $control.Tag.index
        $enabled = $true
        if ($index -ge 0 -and $index -lt $actions.Count -and $actions[$index].enabled -eq $false) { $enabled = $false }
        $control.Enabled = ($usable -and $enabled)
    }

    $items = @($page.items)
    $lines = @()
    foreach ($item in $items) {
        $prefix = "     "
        if ($null -ne $item.checked) { if ($item.checked) { $prefix = "[√] " } else { $prefix = "[   ] " } }
        elseif ($item.selected) { $prefix = "▶ " }
        $text = $prefix + [string]$item.label
        if ($item.detail -and ($item.detail -ne $item.label)) { $text += "    (" + [string]$item.detail + ")" }
        $lines += $text
    }
    $signature = $page.id + "#" + ($lines -join "`n")
    if ($signature -ne $script:ItemSignature) {
        $script:ItemSignature = $signature
        $top = $list.TopIndex; $chosen = $list.SelectedIndex
        $list.BeginUpdate()
        $list.Items.Clear()
        foreach ($line in $lines) { [void]$list.Items.Add($line) }
        if ($chosen -ge 0 -and $chosen -lt $list.Items.Count) { $list.SelectedIndex = $chosen }
        if ($top -ge 0 -and $top -lt $list.Items.Count) { $list.TopIndex = $top }
        $list.EndUpdate()
        $script:Items = $items
    }
    $list.Enabled = $usable
}

function Update-Panel {
    $state = Read-PanelState
    $now = Get-UnixNow
    $connected = ($null -ne $state) -and ($null -ne $state.heartbeat) -and (($now - [double]$state.heartbeat) -le $StaleSeconds)
    if ($SelfTest -and ($null -ne $state)) { $connected = $true }
    if ($connected) {
        $script:State = $state
        $script:EverConnected = $true
        $script:DisconnectedSince = $null
    } elseif ($null -eq $script:DisconnectedSince) {
        $script:DisconnectedSince = Get-Date
    }
    $script:Connected = $connected

    if ($null -ne $script:Pending) {
        $acknowledged = $connected -and ($null -ne $state.last_command) -and ($state.last_command.id -eq $script:Pending.id)
        if ($acknowledged) {
            if ($state.last_command.ok) { $script:ResultText = "✔ 已执行" } else { $script:ResultText = "✘ 未执行" }
            if ($state.last_command.message) { $script:ResultText += "：" + [string]$state.last_command.message }
            $script:Pending = $null
        } elseif (((Get-Date) - $script:Pending.at).TotalSeconds -gt $PendingSeconds) {
            $script:ResultText = "✘ 游戏没有响应（未运行，或框架没有加载）"
            $script:Pending = $null
        }
    }

    if ($connected) {
        $key = "分号键 ;"
        if (-not $state.toggle_key) { $key = "" }
        elseif ($state.toggle_key -ne "Semicolon") { $key = [string]$state.toggle_key }
        $lblConn.Text = "● 已连接 · 框架 $($state.bootstrap.version)"
        if ($key) { $lblConn.Text += " · 在游戏里按 $key 显示/隐藏" }
        $lblConn.ForeColor = [System.Drawing.Color]::FromArgb(0, 128, 0)
        # follow the in-game key: act on changes only, so a manual open is not undone
        $visible = [bool]$state.visible
        if ($null -eq $script:LastVisible) {
            $script:LastVisible = $visible
            if ($StartHidden -and $visible -and -not $form.Visible) { $form.Show() }
        } elseif ($visible -ne $script:LastVisible) {
            $script:LastVisible = $visible
            if ($visible -and -not $form.Visible) { $form.Show() }
            elseif (-not $visible -and $form.Visible) { $form.Hide() }
        }
        Update-Tree
    } else {
        $lblConn.Text = "○ 未连接：游戏没有运行，或框架还没加载"
        $lblConn.ForeColor = [System.Drawing.Color]::FromArgb(170, 80, 0)
    }
    Update-Page
    if ($lblResult.Text -ne $script:ResultText) { $lblResult.Text = $script:ResultText }
}

function Hide-Panel {
    $form.Hide()
    if ($script:Connected) { $script:LastVisible = $false; [void](Send-PanelCommand "__panel" "hide" $null) }
}

$tree.Add_AfterSelect({ param($sender, $e)
    if ($script:Rebuilding) { return }
    if ($e.Node.Tag) {
        $script:PageId = [string]$e.Node.Tag
        $script:ActionSignature = ""; $script:ItemSignature = ""
        Update-Page
    } elseif ($e.Node.Nodes.Count -gt 0) {
        $tree.SelectedNode = $e.Node.Nodes[0]
    }
})
$list.Add_DoubleClick({
    $page = Get-CurrentPage
    $index = $list.SelectedIndex
    if ($null -eq $page -or -not $page.item_action -or $index -lt 0 -or $index -ge $script:Items.Count) { return }
    [void](Send-PanelCommand ([string]$page.id) ([string]$page.item_action) ([string]$script:Items[$index].id))
    Update-Page
})
$form.Add_KeyDown({ param($sender, $e)
    # ";" while the panel itself has the keyboard: the game cannot see it, so handle it here
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Oem1 -and -not $e.Control -and -not $e.Alt) {
        $e.SuppressKeyPress = $true
        Hide-Panel
    }
})
$form.Add_FormClosing({ param($sender, $e)
    if ($script:Exiting) { return }
    if ($e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing -and $script:Connected) {
        # closing the window only hides it while the game is running; exit from the tray icon
        $e.Cancel = $true
        Hide-Panel
    }
})

# ---------------------------------------------------------------- self test
if ($SelfTest) {
    Update-Panel
    $pages = Get-Pages $script:State
    if ($pages.Count -eq 0) { Write-Output "SELFTEST FAIL no pages in $StatePath"; exit 1 }
    $sent = $null
    foreach ($node in $tree.Nodes) {
        foreach ($child in $node.Nodes) {
            $script:PageId = [string]$child.Tag
            $script:ActionSignature = ""; $script:ItemSignature = ""
            Update-Page
            if ($null -eq $sent) {
                foreach ($button in $flow.Controls) {
                    if (($button -is [System.Windows.Forms.Button]) -and $button.Enabled) { $sent = Send-PanelCommand $button.Tag.page $button.Tag.action $null; $sentFrom = "$($button.Tag.page)/$($button.Tag.action)"; break }
                }
            }
        }
    }
    if ($null -eq $sent) { Write-Output "SELFTEST FAIL no enabled action on any page"; exit 1 }
    if ($Snapshot) {
        $script:Pending = $null
        if ($SnapshotPage) {
            foreach ($node in $tree.Nodes) { foreach ($child in $node.Nodes) { if ($child.Tag -eq $SnapshotPage) { $tree.SelectedNode = $child } } }
            $script:PageId = $SnapshotPage
        }
        $script:ActionSignature = ""; $script:ItemSignature = ""
        $script:ResultText = "✔ 已执行"
        $form.Opacity = 0; $form.ShowInTaskbar = $false
        $form.Location = New-Object System.Drawing.Point(-4000, -4000)
        $form.Show()
        Update-Panel
        [System.Windows.Forms.Application]::DoEvents()
        $bitmap = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bitmap.Save($Snapshot, [System.Drawing.Imaging.ImageFormat]::Png)
        $form.Hide()
    }
    Write-Output ("SELFTEST OK pages={0} tree={1} command={2} id={3}" -f $pages.Count, $tree.GetNodeCount($true), $sentFrom, $sent)
    exit 0
}

# ---------------------------------------------------------------- run
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\AzurPromiliaLuaModPanel", [ref]$createdNew)
if (-not $createdNew) {
    # already running: just ask the game to raise it
    if (-not $StartHidden) { [void](Send-PanelCommand "__panel" "show" $null) }
    exit 0
}

$context = New-Object System.Windows.Forms.ApplicationContext
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = [System.Drawing.SystemIcons]::Application
$tray.Text = "LuaMod 面板"
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$showItem = $menu.Items.Add("显示面板")
$exitItem = $menu.Items.Add("退出")
$showItem.Add_Click({ $form.Show(); $form.Activate(); if ($script:Connected) { $script:LastVisible = $true; [void](Send-PanelCommand "__panel" "show" $null) } })
$exitItem.Add_Click({ $script:Exiting = $true; $tray.Visible = $false; $context.ExitThread() })
$tray.ContextMenuStrip = $menu
$tray.Add_DoubleClick({ $form.Show(); $form.Activate() })
$tray.Visible = $true

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 100
$timer.Add_Tick({
    try {
        Update-Panel
        if ($StartHidden -and -not $form.Visible -and -not $script:Connected) {
            # started by the injector and the game is gone (or never came): do not linger
            $idle = ((Get-Date) - $script:DisconnectedSince).TotalSeconds
            if (($script:EverConnected -and $idle -gt 120) -or (-not $script:EverConnected -and $idle -gt 1200)) {
                $script:Exiting = $true; $tray.Visible = $false; $context.ExitThread()
            }
        }
    } catch {
        $script:ResultText = "面板错误：" + $_.Exception.Message
    }
})
$timer.Start()

if (-not $StartHidden) {
    $form.Show(); $form.Activate()
    Update-Panel
    if ($script:Connected) { $script:LastVisible = $true; [void](Send-PanelCommand "__panel" "show" $null) }
}
[System.Windows.Forms.Application]::Run($context)
$tray.Dispose()
$mutex.ReleaseMutex()
