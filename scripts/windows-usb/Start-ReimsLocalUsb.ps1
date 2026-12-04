#Requires -Version 7.0
# SPDX-License-Identifier: Apache-2.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$DataRoot,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')][string]$VMName,
    [Parameter(Mandatory)][string]$Exporter,
    [Parameter(Mandatory)][ValidatePattern('^[1-9][0-9]?-[1-9][0-9]?$')][string]$BusId,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{4}$')][string]$Vendor,
    [ValidateRange(1, 65535)][int]$Port = 3240,
    [string]$DotNetRoot,
    [int]$ExpectedVmPid = 0,
    [switch]$ManagedPlugin
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $DataRoot).Path
$vmDir = Join-Path $root "data/reims-ctl/vms/$VMName"
$qmpPath = Join-Path $vmDir 'qmp.sock'
$pidFile = Join-Path $vmDir 'qemu.pid'
$privateData = Join-Path $root 'plugins/data/reimscommunity.usb-passthrough'
$null = New-Item -ItemType Directory -Path $privateData -Force
$stateFile = Join-Path $privateData "local-$($VMName.ToLowerInvariant()).json"
$releaseFile = Join-Path $privateData "local-$($VMName.ToLowerInvariant()).release"
$pluginState = Join-Path $root 'plugins/state.json'
$qmpScript = Join-Path $PSScriptRoot 'IPhoneQmp.ps1'
$nonce = [guid]::NewGuid().ToString('N')
$script:failure = $null
$script:failureCode = ''
$process = $null
$boundByUs = $false
$stoppedService = $false
$routeAttempted = $false
$vm = $null
$mutex = $null
$mutexHeld = $false
$cleanupErrors = [Collections.Generic.List[string]]::new()
$phase = 'starting'
# Published so the release path can ask the guest assistant to unmount by VID:PID.
$deviceProduct = ''

function Publish-LocalState {
    $record = [ordered]@{
        v = 1
        nonce = $nonce
        phase = $phase
        code = $script:failureCode
        message = if ($script:failure) { [string]$script:failure.Exception.Message } else { '' }
        busid = $BusId
        vendor = $Vendor.ToLowerInvariant()
        product = $deviceProduct
        port = $Port
        pid = $PID
        exporter_pid = if ($process -and !$process.HasExited) { $process.Id } else { 0 }
        bound_by_us = $boundByUs
        stopped_service = $stoppedService
        cleanup_errors = @($cleanupErrors)
        ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    }
    $json = $record | ConvertTo-Json -Compress
    $temp = Join-Path $privateData ('local-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, $json)
        for ($attempt = 0; ; $attempt++) {
            try {
                [IO.File]::Move($temp, $stateFile, $true)
                break
            } catch [IO.IOException] {
                if ($attempt -ge 4) { throw }
                Start-Sleep -Milliseconds 50
            }
        }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

function Read-ReleaseRequest {
    $item = Get-Item -LiteralPath $releaseFile -Force -ErrorAction SilentlyContinue
    if (!$item -or $item.PSIsContainer -or $item.Length -gt 96 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    $stream = $null
    try {
        $stream = [IO.File]::Open($item.FullName, 'Open', 'Read', 'ReadWrite, Delete')
        if ($stream.Length -gt 96) { return $false }
        $reader = [IO.BinaryReader]::new($stream, [Text.Encoding]::ASCII, $true)
        try { $bytes = $reader.ReadBytes(97) }
        finally { $reader.Dispose() }
        if ($bytes.Length -gt 96) { return $false }
        $request = [Text.Encoding]::ASCII.GetString($bytes).Trim()
    } catch [IO.IOException] { return $false }
    finally { if ($stream) { $stream.Dispose() } }
    return $request -cmatch '^v1 ([0-9a-f]{32}) ([0-9a-f]{32}) release$' -and $Matches[1] -ceq $nonce
}

function Test-PluginEnabled {
    if (!$ManagedPlugin) { return $true }
    try {
        $state = Get-Content -LiteralPath $pluginState -Raw | ConvertFrom-Json -AsHashtable
        return $state['plugins']['reimscommunity.usb-passthrough']['enabled'] -eq $true
    } catch {
        # During plugin update or disabling the controller must release its device.
        return $false
    }
}

function Invoke-Exporter {
    param([string[]]$Arguments = @(), [switch]$AllowFailure)
    $start = [Diagnostics.ProcessStartInfo]::new($Exporter)
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    # The exporter prints UTF-8 JSON. Without an explicit encoding PowerShell
    # decodes native output with the OEM code page and breaks non-ASCII names.
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        if (!$process.WaitForExit(20000)) { throw 'The USB/IP exporter did not respond.' }
        $code = $process.ExitCode
    } finally { $process.Dispose() }
    if ($code -ne 0 -and !$AllowFailure) {
        $detail = if ($stderr.Trim()) { $stderr.Trim() } else { "exit $code" }
        throw "The USB/IP exporter failed: $detail"
    }
    [pscustomobject]@{ ExitCode = $code; Output = $stdout; Error = $stderr }
}

function Invoke-QmpTool {
    # Hashtable splatting binds IPhoneQmp.ps1 parameters by name; an array would
    # pass "-Command" as a positional value and trip its ValidateSet.
    param([hashtable]$Arguments, [int]$Attempts = 1)
    for ($attempt = 1; ; $attempt++) {
        try { return (& $qmpScript @Arguments | ConvertFrom-Json) }
        catch {
            if ($attempt -ge $Attempts) { throw }
            Start-Sleep -Milliseconds 800
        }
    }
}

function Get-StockState {
    try { $result = Invoke-Exporter -Arguments @('state') }
    catch {
        $script:failureCode = 'export'
        throw "The USB/IP exporter could not list local devices. $($_.Exception.Message)"
    }
    return ($result.Output | ConvertFrom-Json)
}

function Get-DeviceRecord([object]$State) {
    return @($State.Devices | Where-Object { $_.BusId -eq $BusId })
}

try {
    Publish-LocalState
    $isAdministrator = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (!$isAdministrator) {
        $script:failureCode = 'permission'
        throw 'Reims-Go must run as administrator to share a local USB device.'
    }
    $exporter = (Get-Item -LiteralPath $Exporter).FullName
    if ([IO.Path]::GetExtension($exporter) -ne '.exe') { throw 'Provide the compiled USB/IP exporter executable.' }
    if ($DotNetRoot) { $env:DOTNET_ROOT_X64 = (Resolve-Path -LiteralPath $DotNetRoot).Path }
    if (!(Test-Path -LiteralPath $qmpPath) -or !(Test-Path -LiteralPath $pidFile)) {
        $script:failureCode = 'vm'
        throw 'Start the selected macOS VM in Reims-Go first.'
    }
    $vmPID = [int](Get-Content -LiteralPath $pidFile -Raw).Trim()
    if ($ExpectedVmPid -and $vmPID -ne $ExpectedVmPid) {
        $script:failureCode = 'vm'
        throw 'The VM process changed before the controller was started.'
    }
    $vm = Get-Process -Id $vmPID
    if ($vm.ProcessName -ne 'qemu-system-x86_64') {
        $script:failureCode = 'vm'
        throw 'The selected VM does not own the reported QEMU process.'
    }
    if (!(Invoke-QmpTool -Arguments @{ Command = 'supported'; SocketPath = $qmpPath })) {
        $script:failureCode = 'runtime'
        throw 'The running QEMU has no usb-ip device. Select a QBridge runtime.'
    }
    if (Invoke-QmpTool -Arguments @{ Command = 'status'; SocketPath = $qmpPath }) {
        $script:failureCode = 'route'
        throw 'This VM already has a USB/IP route.'
    }
    if (!(Get-Service VBoxUSBMon -ErrorAction SilentlyContinue)) {
        $script:failureCode = 'driver'
        throw 'Install usbipd-win so Windows provides the VBoxUSB device driver.'
    }

    $mutex = [Threading.Mutex]::new($false, 'Global\ReimsGoLocalUsb')
    try { $mutexHeld = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $mutexHeld = $true }
    if (!$mutexHeld) {
        $script:failureCode = 'busy'
        throw 'Another local USB session is starting.'
    }

    $state = Get-StockState
    if (@($state.Devices | Where-Object { $_.PersistedGuid -or $_.ClientIPAddress }).Count) {
        $script:failureCode = 'service'
        throw 'The Windows usbipd service is sharing a USB device. Release it first.'
    }
    $idleService = (Get-Service usbipd -ErrorAction SilentlyContinue).Status -eq 'Running'
    if (!$idleService -and (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) {
        $script:failureCode = 'port'
        throw "USB/IP port $Port is already in use. Release the iPhone session or choose another port."
    }
    $records = Get-DeviceRecord $state
    if ($records.Count -ne 1) {
        $script:failureCode = 'missing'
        throw "USB bus $BusId is no longer connected."
    }
    $record = $records[0]
    if ($record.ClientIPAddress) {
        $script:failureCode = 'device'
        throw "USB bus $BusId is attached to another client."
    }
    $identity = [regex]::Match([string]$record.InstanceId, 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})', 'IgnoreCase')
    if (!$identity.Success -or $identity.Groups[1].Value.ToLowerInvariant() -ne $Vendor.ToLowerInvariant()) {
        $script:failureCode = 'device'
        throw "USB bus $BusId does not match vendor $Vendor."
    }
    $deviceProduct = $identity.Groups[2].Value.ToLowerInvariant()

    if ($idleService) {
        $latest = Get-StockState
        if (@($latest.Devices | Where-Object { $_.PersistedGuid -or $_.ClientIPAddress }).Count) {
            $script:failureCode = 'service'
            throw 'The usbipd service started sharing a USB device.'
        }
        if ((Get-Service usbipd -ErrorAction SilentlyContinue).Status -eq 'Running') {
            Stop-Service -Name usbipd -Force
            $deadline = [datetime]::UtcNow.AddSeconds(8)
            while ((Get-Service usbipd).Status -ne 'Stopped' -and [datetime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 200
            }
            if ((Get-Service usbipd).Status -ne 'Stopped') { throw 'The idle usbipd service did not stop.' }
            $stoppedService = $true
        }
    }

    if (!$record.PersistedGuid) {
        try {
            $bind = Invoke-Exporter -Arguments @('bind', '--busid', $BusId)
            Write-Verbose $bind.Output
            $boundByUs = $true
        } catch {
            $script:failureCode = 'bind'
            throw "Windows could not share bus ${BusId}. $($_.Exception.Message)"
        }
    }

    # Keep the exporter's own log so a failed import reports why (claim timing,
    # ST_* status) instead of only QEMU's generic "network error".
    $exporterLog = Join-Path $privateData "local-exporter-$($VMName.ToLowerInvariant()).log"
    $exporterArgs = @('server', "usbipd:Port=$Port", 'usbipd:LoopbackOnly=true', 'Logging:LogLevel:Default=Debug')
    $process = Start-Process -FilePath $exporter -ArgumentList $exporterArgs -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $exporterLog -RedirectStandardError "$exporterLog.err"
    $deadline = [datetime]::UtcNow.AddSeconds(12)
    do {
        if ($process.HasExited) {
            $script:failureCode = 'export'
            throw 'The local USB/IP exporter stopped during startup.'
        }
        if (@(Get-NetTCPConnection -OwningProcess $process.Id -State Listen -ErrorAction SilentlyContinue).Count) { break }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $deadline)
    $listeners = @(Get-NetTCPConnection -OwningProcess $process.Id -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1' -or $listeners[0].LocalPort -ne $Port) {
        $script:failureCode = 'export'
        throw 'The exporter is not confined to the intended loopback port.'
    }
    Write-Host "Prepared bus $BusId for USB/IP port $Port."
    $phase = 'connecting'
    Publish-LocalState
    # A freshly bound device re-enumerates under the VBoxUSB driver; importing it
    # before it settles can stall the usbip handshake. Give it a short grace.
    Start-Sleep -Milliseconds 3000
    $routeAttempted = $true
    $attachError = $null
    $route = $null
    try {
        # The exporter's usbip import runs while QEMU answers the request, so the
        # reply can take far longer than an idle monitor round trip. Allow a
        # generous window so a slow first import still returns instead of
        # timing out mid-claim.
        # The first capture swaps the device to the VBoxUSB driver and claims it;
        # QEMU holds the reply until that finishes, so wait for the connect and
        # give the claim a wide connect-timeout. A generic exporter "network
        # error" here means the claim outran QEMU's short default timeout.
        $route = Invoke-QmpTool -Arguments @{
            Command = 'attach'; SocketPath = $qmpPath; Port = $Port; Bus = $BusId
            Vendor = ('0x' + $Vendor.ToLowerInvariant()); TimeoutMs = 28000
            ConnectTimeoutMs = 20000; Wait = $true
        }
    } catch {
        $attachError = $_.Exception.Message
    }
    if (!$route -or $route.'tcp-port' -ne $Port -or $route.busid -ne $BusId) {
        # A monitor timeout does not mean QEMU rejected the device; the route
        # may have appeared after the reply was lost. Poll before failing.
        $route = $null
        $deadline = [datetime]::UtcNow.AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 800
            try {
                $probe = Invoke-QmpTool -Arguments @{ Command = 'status'; SocketPath = $qmpPath; TimeoutMs = 4000 }
                if ($probe -and $probe.'tcp-port' -eq $Port -and $probe.busid -eq $BusId) { $route = $probe; break }
            } catch { Write-Verbose 'The monitor did not answer a route check.' }
        } while ([datetime]::UtcNow -lt $deadline)
    }
    if (!$route -or $route.'tcp-port' -ne $Port -or $route.busid -ne $BusId) {
        $script:failureCode = 'attach'
        $detail = if ($attachError) { " $attachError" } else { '' }
        throw "QEMU could not attach bus ${BusId}.$detail"
    }

    $lastPublished = ''
    $attachedSeen = $false
    $nextStatus = [datetime]::MinValue
    while (!$process.HasExited -and !$vm.HasExited -and !(Read-ReleaseRequest) -and (Test-PluginEnabled)) {
        if ([datetime]::UtcNow -ge $nextStatus) {
            $nextStatus = [datetime]::UtcNow.AddSeconds(1)
            try {
                $live = & $qmpScript -Command status -SocketPath $qmpPath | ConvertFrom-Json
                if (!$live -or $live.'tcp-port' -ne $Port -or $live.busid -ne $BusId) {
                    Write-Verbose 'The USB route is gone.'
                    break
                }
                if ($live.attached) {
                    $attachedSeen = $true
                    if ($phase -ne 'connected') {
                        $phase = 'connected'
                        Write-Host "Bus $BusId is attached to the VM."
                    }
                } elseif ($attachedSeen) {
                    $phase = 'waiting'
                } elseif ($phase -ne 'waiting') {
                    $phase = 'waiting'
                }
            } catch {
                Write-Verbose 'The monitor did not respond to this status poll.'
            }
            if ($phase -ne $lastPublished) {
                Publish-LocalState
                $lastPublished = $phase
            }
        }
        Start-Sleep -Milliseconds 400
    }
    if ($process.HasExited -and !$vm.HasExited) {
        $script:failureCode = 'export'
        throw "The local USB/IP exporter exited ($($process.ExitCode))."
    }
} catch {
    $script:failure = $_
    if (!$script:failureCode) { $script:failureCode = 'error' }
} finally {
    if ($routeAttempted -and $vm -and !$vm.HasExited) {
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            try {
                $null = & $qmpScript -Command detach -SocketPath $qmpPath -Port $Port -Bus $BusId
                break
            } catch {
                if ($attempt -eq 1) { $cleanupErrors.Add('QMP device removal: ' + $_.Exception.Message) }
                Start-Sleep -Milliseconds 300
            }
        }
    }
    if ($routeAttempted -and $record -and $vm -and !$vm.HasExited) {
        # The exporter restores the host driver in its import cleanup once QMP
        # detaches. Wait for the device to leave the VBoxUSB driver before
        # stopping the exporter; a killed process would strand it on VBoxUSB.
        $restoreDeadline = [datetime]::UtcNow.AddSeconds(12)
        while ([datetime]::UtcNow -lt $restoreDeadline) {
            $current = Get-PnpDevice -InstanceId $record.InstanceId -PresentOnly -ErrorAction SilentlyContinue
            if (!$current -or [string]$current.Service -notmatch '(?i)vboxusb') { break }
            Start-Sleep -Milliseconds 300
        }
    }
    if ($process -and !$process.HasExited) {
        try {
            $process.Kill()
            if (!$process.WaitForExit(4500)) { throw 'Timed out.' }
        } catch { $cleanupErrors.Add('Exporter shutdown: ' + $_.Exception.Message) }
    }
    if ($boundByUs) {
        # Removing the share also restores the default driver on the USB device.
        Start-Sleep -Milliseconds 800
        try {
            $unbind = Invoke-Exporter -Arguments @('unbind', '--busid', $BusId)
            Write-Verbose $unbind.Output
        } catch { $cleanupErrors.Add('USB share removal: ' + $_.Exception.Message) }
    }
    if ($stoppedService) {
        try {
            Start-Service -Name usbipd
            Write-Host "Windows usbipd service: $((Get-Service usbipd).Status)."
        } catch { $cleanupErrors.Add('usbipd service restore: ' + $_.Exception.Message) }
    }
    if (Test-Path -LiteralPath $releaseFile) { Remove-Item -LiteralPath $releaseFile -Force -ErrorAction SilentlyContinue }
    if ($mutexHeld -and $mutex) { try { $mutex.ReleaseMutex() } catch { Write-Verbose $_ } }
    if ($mutex) { $mutex.Dispose() }
    $phase = if ($script:failure) { 'error' } else { 'closed' }
    try { Publish-LocalState } catch { Write-Warning "Could not publish the final USB state: $($_.Exception.Message)" }
    if ($script:failure) {
        Write-Error -Message $script:failure.Exception.Message -ErrorId ('ReimsLocalUsb' + $script:failureCode)
    }
}
