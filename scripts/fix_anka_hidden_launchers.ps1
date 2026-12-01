#requires -Version 5.1
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$QueueRoot = Join-Path $env:LOCALAPPDATA "ANKA\Queue"
$LocalExecRoot = Join-Path $env:LOCALAPPDATA "ANKA\LocalExec"
$StartupRoot = [Environment]::GetFolderPath("Startup")
$Stamp = Get-Date -Format "yyyyMMdd_HHmmss"
$BackupRoot = Join-Path $env:LOCALAPPDATA "ANKA\Backups\HiddenLaunchers_$Stamp"
[IO.Directory]::CreateDirectory($BackupRoot) | Out-Null
$TaskFailures = [Collections.Generic.List[string]]::new()

$LauncherCode = @'
Option Explicit
Dim shell, scriptPath, command
If WScript.Arguments.Count <> 1 Then WScript.Quit 2
scriptPath = WScript.Arguments(0)
Set shell = CreateObject("WScript.Shell")
command = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & scriptPath & """"
WScript.Quit shell.Run(command, 0, True)
'@

function Install-HiddenLauncher {
    param([Parameter(Mandatory)][string]$Root)
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        throw "ANKA calisma dizini bulunamadi: $Root"
    }
    $Path = Join-Path $Root "run_hidden.vbs"
    if (Test-Path -LiteralPath $Path) {
        Copy-Item -LiteralPath $Path -Destination "$Path.backup_$Stamp" -Force
    }
    [IO.File]::WriteAllText($Path, $LauncherCode, [Text.Encoding]::ASCII)
    return $Path
}

function Set-HiddenTaskAction {
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$LauncherPath,
        [Parameter(Mandatory)][string]$ScriptPath
    )
    $Task = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
    $WasEnabled = $Task.State -ne "Disabled"
    $SafeTaskName = $TaskName -replace '[^A-Za-z0-9_.-]', '_'
    [IO.File]::WriteAllText(
        (Join-Path $BackupRoot "$SafeTaskName.xml"),
        (Export-ScheduledTask -TaskName $TaskName),
        [Text.UTF8Encoding]::new($false)
    )
    $Action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument (
        "//B //NoLogo `"$LauncherPath`" `"$ScriptPath`""
    )
    $Task.Settings.Hidden = $true
    try {
        Set-ScheduledTask -TaskName $TaskName -Action $Action `
            -Settings $Task.Settings | Out-Null
    }
    catch {
        Write-Warning ("TASK_UPDATE_FAILED name={0} reason={1}" -f `
            $TaskName, $_.Exception.Message)
        $ReplacementName = "$TaskName V5.1 Hidden"
        try {
            $Identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
            $Principal = New-ScheduledTaskPrincipal -UserId $Identity `
                -LogonType Interactive -RunLevel Limited
            $Settings = New-ScheduledTaskSettingsSet `
                -AllowStartIfOnBatteries `
                -DontStopIfGoingOnBatteries `
                -StartWhenAvailable `
                -MultipleInstances IgnoreNew `
                -Hidden
            Register-ScheduledTask -TaskName $ReplacementName `
                -Action $Action -Trigger $Task.Triggers `
                -Principal $Principal -Settings $Settings -Force | Out-Null
            if (-not $WasEnabled) {
                Disable-ScheduledTask -TaskName $ReplacementName | Out-Null
            }
            Write-Output ("TASK_REPLACEMENT_CREATED name=" + $ReplacementName)
        }
        catch {
            $TaskFailures.Add($TaskName)
            Write-Warning ("TASK_REPLACEMENT_FAILED name={0} reason={1}" -f `
                $TaskName, $_.Exception.Message)
        }
    }
    finally {
        if (-not $WasEnabled) {
            Disable-ScheduledTask -TaskName $TaskName `
                -ErrorAction SilentlyContinue | Out-Null
        }
    }
}

function Set-HiddenStartupEntry {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$LauncherPath,
        [Parameter(Mandatory)][string]$ScriptPath
    )
    $Path = Join-Path $StartupRoot $Name
    if (Test-Path -LiteralPath $Path) {
        Copy-Item -LiteralPath $Path -Destination "$Path.backup_$Stamp" -Force
    }
    $Text = '@echo off' + [Environment]::NewLine +
        'wscript.exe //B //NoLogo "' + $LauncherPath + '" "' + $ScriptPath + '"'
    [IO.File]::WriteAllText($Path, $Text, [Text.Encoding]::ASCII)
}

$QueueLauncher = Install-HiddenLauncher -Root $QueueRoot
$LocalLauncher = Install-HiddenLauncher -Root $LocalExecRoot

Set-HiddenStartupEntry -Name "ANKA_Queue.cmd" `
    -LauncherPath $QueueLauncher `
    -ScriptPath (Join-Path $QueueRoot "watch_queue.ps1")
Set-HiddenStartupEntry -Name "ANKA_Trigger_Publisher.cmd" `
    -LauncherPath $QueueLauncher `
    -ScriptPath (Join-Path $QueueRoot "publish_trigger.ps1")
Set-HiddenStartupEntry -Name "ANKA_LocalExec.cmd" `
    -LauncherPath $LocalLauncher `
    -ScriptPath (Join-Path $LocalExecRoot "watch_local_exec.ps1")

Set-HiddenTaskAction -TaskName "ANKA Persistent Queue" `
    -LauncherPath $QueueLauncher `
    -ScriptPath (Join-Path $QueueRoot "watch_queue.ps1")
Set-HiddenTaskAction -TaskName "ANKA Trigger Publisher" `
    -LauncherPath $QueueLauncher `
    -ScriptPath (Join-Path $QueueRoot "publish_trigger.ps1")
Set-HiddenTaskAction -TaskName "ANKA Local Execution Channel" `
    -LauncherPath $LocalLauncher `
    -ScriptPath (Join-Path $LocalExecRoot "watch_local_exec.ps1")

Write-Output "ANKA_HIDDEN_LAUNCHERS_UPDATED"
Write-Output ("BACKUP_DIR=" + $BackupRoot)
if ($TaskFailures.Count -gt 0) {
    Write-Error ("ANKA_TASK_UPDATES_INCOMPLETE names=" + `
        ($TaskFailures -join ','))
    exit 2
}
