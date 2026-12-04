#Requires -Version 7.0
# SPDX-License-Identifier: Apache-2.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$DataRoot,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')][string]$VMName,
    [Parameter(Mandatory)][string]$Exporter,
    [Parameter(Mandatory)][string]$SignedDriverDirectory,
    [string]$DotNetRoot,
    [ValidateRange(1,65535)][int]$Port = 3240,
    [ValidateRange(0,720)][int]$Minutes = 0,
    [int]$ExpectedVmPid = 0,
    [switch]$GuestOnly,
    [switch]$ManagedPlugin
)

$ErrorActionPreference = 'Stop'
$regularApple = 'Apple Mobile Device Service'
$isAdministrator = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$qmpScript = Join-Path $PSScriptRoot 'IPhoneQmp.ps1'
$root = (Resolve-Path -LiteralPath $DataRoot).Path
$vmDir = Join-Path $root "data/reims-ctl/vms/$VMName"
$qmpPath = Join-Path $vmDir 'qmp.sock'
$exchange = Get-Item -LiteralPath (Join-Path $root "shared/$VMName")
if (!$exchange.PSIsContainer -or ($exchange.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Choose the regular ReimsShare directory for this VM.'
}

$stateFile = Join-Path $exchange.FullName 'Reims-iPhone-USB-session.txt'
$requestFile = Join-Path $exchange.FullName 'Reims-iPhone-USB-request.txt'
$nonce = [guid]::NewGuid().ToString('N')
$phoneInstancePattern = '^USB\\VID_05AC&PID_([0-9A-F]{4})\\'
# Apple iBoot Recovery and DFU product IDs, as enumerated by libirecovery.
$bootModeIds = @('05ac:1227', '05ac:1280', '05ac:1281', '05ac:1282', '05ac:1283')
$exporter = (Get-Item -LiteralPath $Exporter).FullName
if ([IO.Path]::GetExtension($exporter) -ne '.exe') { throw 'Provide the compiled USB/IP exporter executable.' }
if ($DotNetRoot) { $env:DOTNET_ROOT_X64 = (Resolve-Path -LiteralPath $DotNetRoot).Path }

function Publish-UsbState([string]$Phase) {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $pendingFile = Join-Path $exchange.FullName ("Reims-iPhone-USB-{0}.tmp" -f [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($pendingFile, "v1 $nonce $Phase $now" + [char]10)
        for ($attempt = 0; ; $attempt++) {
            try {
                [IO.File]::Move($pendingFile, $stateFile, $true)
                break
            } catch [IO.IOException] {
                if ($attempt -ge 4) { throw }
                Start-Sleep -Milliseconds 50
            }
        }
    } finally {
        if (Test-Path -LiteralPath $pendingFile) { Remove-Item -LiteralPath $pendingFile -Force }
    }
}
function Read-UsbRequest {
    $item = Get-Item -LiteralPath $requestFile -Force -ErrorAction SilentlyContinue
    if (!$item -or $item.PSIsContainer -or $item.Length -gt 96 -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    $stream = $null
    try {
        $stream = [IO.File]::Open($item.FullName, 'Open', 'Read', 'ReadWrite, Delete')
        if ($stream.Length -gt 96) { return }
        $reader = [IO.BinaryReader]::new($stream, [Text.Encoding]::ASCII, $true)
        try { $bytes = $reader.ReadBytes(97) }
        finally { $reader.Dispose() }
        if ($bytes.Length -gt 96) { return }
        $request = [Text.Encoding]::ASCII.GetString($bytes).Trim()
    } catch [IO.IOException] { return }
    finally { if ($stream) { $stream.Dispose() } }
    if ($request -cmatch '^v1 ([0-9a-f]{32}) ([0-9a-f]{32}) (connect|release)$' -and $Matches[1] -ceq $nonce) {
        [pscustomobject]@{ID=$Matches[2]; Action=$Matches[3]}
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class ReimsPhoneFilter {
    [StructLayout(LayoutKind.Sequential)]
    private struct Key {
        public Guid Format;
        public uint Id;
    }

    [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint CM_Locate_DevNodeW(out uint node, string deviceId, uint flags);

    [DllImport("cfgmgr32.dll", ExactSpelling=true)]
    private static extern uint CM_Set_DevNode_PropertyW(uint node, ref Key key, uint type,
        byte[] value, uint size, uint flags);

    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint QueryDosDeviceW(string name, StringBuilder path, uint size);

    public static int FindFilterHandles() {
        int found = 0;
        var path = new StringBuilder(1024);
        for (int i = 1; i < 256; i++) {
            if (QueryDosDeviceW("libusb0-" + i.ToString("D4"), path, (uint)path.Capacity) != 0) {
                found++;
            }
        }
        return found;
    }

    public static void SetUpper(string instance, string[] filters, bool phantom) {
        uint result = CM_Locate_DevNodeW(out uint node, instance, phantom ? 1u : 0u);
        if (result != 0) {
            throw new InvalidOperationException("CM_Locate_DevNodeW=0x" + result.ToString("X"));
        }
        Key key = new Key { Format = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), Id = 19 };
        byte[] buffer = filters.Length == 0 ? null : Encoding.Unicode.GetBytes(string.Join("\0", filters) + "\0\0");
        result = CM_Set_DevNode_PropertyW(node, ref key, buffer == null ? 0u : 0x2012u,
            buffer, buffer == null ? 0u : (uint)buffer.Length, 0);
        if (result != 0) {
            throw new InvalidOperationException("CM_Set_DevNode_PropertyW=0x" + result.ToString("X"));
        }
    }
}
'@

function Get-PhoneProperty([string]$InstanceId, [string]$Key) {
    $property = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName "DEVPKEY_Device_$Key" -ErrorAction Stop
    if ($property.Type -ne 'Empty') { $property.Data }
}

function Get-LibUsbPackage {
    # Get-WindowsDriver -Online costs about 40 s per call because DISM opens an
    # image session and enumerates every driver. Reading the published OEM INF
    # headers finds the same package in a fraction of a second.
    $infRoot = Join-Path $env:SystemRoot 'INF'
    @(foreach ($inf in Get-ChildItem -LiteralPath $infRoot -Filter 'oem*.inf' -ErrorAction SilentlyContinue) {
        $head = Get-Content -LiteralPath $inf.FullName -TotalCount 64 -ErrorAction SilentlyContinue
        if (!$head) { continue }
        $text = $head -join "`n"
        if ($text -match '(?im)^\s*Provider\s*=\s*"libusb-win32"' -and
            $text -match '(?im)^\s*CatalogFile\s*=\s*libusb0\.cat') {
            [pscustomobject]@{
                Driver = $inf.Name
                ProviderName = 'libusb-win32'
                DriverVersion = ([regex]::Match($text, '(?im)^\s*DriverVer\s*=\s*([^\r\n]+)')).Groups[1].Value.Trim()
                OriginalFileName = $inf.FullName
            }
        }
    })
}

function Get-StagedLibUsbSys([string]$ExpectedHash) {
    $repository = Join-Path $env:SystemRoot 'System32/DriverStore/FileRepository'
    foreach ($dir in Get-ChildItem -LiteralPath $repository -Directory -Filter 'libusb0.inf_*' -ErrorAction SilentlyContinue) {
        $candidate = Join-Path $dir.FullName 'amd64/libusb0.sys'
        if (!(Test-Path -LiteralPath $candidate)) { continue }
        if ((Get-FileHash -LiteralPath $candidate).Hash -eq $ExpectedHash) { return $candidate }
    }
}

function Invoke-PhonePnP([ValidateSet('restart','disable','enable')][string]$Action, [string]$InstanceId) {
    $eventOutput = (& pnputil.exe "/$Action-device" $InstanceId | Out-String)
    $eventCode = $LASTEXITCODE
    Write-Verbose ($eventOutput -replace [regex]::Escape($InstanceId),'[selected iPhone]')
    if ($eventCode) { throw "The selected device $Action failed (pnputil $eventCode)." }
}

function Wait-PhoneFilter {
    $deadline = [datetime]::UtcNow.AddSeconds(7)
    do {
        $handles = [ReimsPhoneFilter]::FindFilterHandles()
        if ($handles -gt 0) { return $handles }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $deadline)
    return 0
}

function Get-PhoneAtPort([string]$LocationPath, [string[]]$DeviceIds) {
    $matchesAtPort = @(foreach ($device in (Get-PnpDevice -PresentOnly)) {
        $identity = [regex]::Match([string]$device.InstanceId, $phoneInstancePattern, 'IgnoreCase')
        if (!$identity.Success -or "05ac:$($identity.Groups[1].Value)" -notin $DeviceIds) {
            continue
        }
        try {
            if ($LocationPath -in @(Get-PhoneProperty $device.InstanceId LocationPaths)) { $device }
        } catch {
            # A PnP instance can disappear between enumeration and reading its location.
            continue
        }
    })
    if ($matchesAtPort.Count -eq 1) { $matchesAtPort[0] }
}

function Enable-PhoneFilter([string]$InstanceId, [string]$LocationPath, [hashtable]$Filters, [switch]$Initial) {
    if ($LocationPath -notin @(Get-PhoneProperty $InstanceId LocationPaths)) { return $false }
    $upper = [string[]]@(Get-PhoneProperty $InstanceId UpperFilters)
    $state = $Filters[$InstanceId]
    if (!$state) {
        if ('libusb0' -in $upper) { throw 'An existing filter already owns the selected USB device.' }
        $state = [pscustomobject]@{
            Upper = $upper
            Lower = [string[]]@(Get-PhoneProperty $InstanceId LowerFilters)
            Changed = $false
            Disabled = $false
            Ready = $false
        }
        $Filters[$InstanceId] = $state
    }
    if ($state.Ready -and 'libusb0' -in $upper) { return $false }
    if ('libusb0' -notin $upper) {
        [ReimsPhoneFilter]::SetUpper($InstanceId, [string[]](@('libusb0') + $upper), $false)
        $state.Changed = $true
    }
    Invoke-PhonePnP restart $InstanceId
    if ($Initial -and (Wait-PhoneFilter) -eq 0) {
        $state.Disabled = $true
        Invoke-PhonePnP disable $InstanceId
        Invoke-PhonePnP enable $InstanceId
        $state.Disabled = $false
        if ((Wait-PhoneFilter) -eq 0) { throw 'The selected iPhone filter did not expose a USB interface.' }
    }
    $phone = Get-PnpDevice -InstanceId $InstanceId -PresentOnly
    if ($phone.Status -ne 'OK' -or 'libusb0' -notin @(Get-PhoneProperty $InstanceId UpperFilters) -or
        (@(Get-PhoneProperty $InstanceId LowerFilters) -join '|') -ne ($state.Lower -join '|')) {
        throw 'The filter or original USB stack did not start correctly.'
    }
    $state.Ready = $true
    return $true
}

$pidFile = Join-Path $vmDir 'qemu.pid'
if (!(Test-Path -LiteralPath $qmpPath) -or !(Test-Path -LiteralPath $pidFile)) {
    throw 'Start the selected macOS VM in Reims-Go first.'
}
$vmPID = [int](Get-Content -LiteralPath $pidFile -Raw).Trim()
if ($ExpectedVmPid -and $vmPID -ne $ExpectedVmPid) { throw 'The VM process changed before the controller was started.' }
$vm = Get-Process -Id $vmPID
if ($vm.ProcessName -ne 'qemu-system-x86_64') { throw 'The selected VM does not own the reported QEMU process.' }
$supportsUsb = (& $qmpScript -Command supported -SocketPath $qmpPath) -eq 'true'

$end = if ($Minutes) { [datetime]::UtcNow.AddMinutes($Minutes) } else { [datetime]::MaxValue }
$statePath = Join-Path $root 'plugins/state.json'

function Test-UsbControllerActive {
    if ($vm.HasExited -or [datetime]::UtcNow -ge $end) { return $false }
    if (!$ManagedPlugin) { return $true }
    try {
        $pluginState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
        return $pluginState['plugins']['reimscommunity.usb-passthrough']['enabled'] -eq $true
    } catch {
        # During plugin update/disabling, a watcher must release its current device.
        return $false
    }
}

function Invoke-IPhoneCapture {
    if (Get-Process AppleDevices,iTunes,3uTools,iMazing -ErrorAction SilentlyContinue) {
        Write-Error -ErrorId 'ReimsUsbBusy' 'Close the Windows phone management application before connecting the iPhone.'
    }
    if (& $qmpScript -Command status -SocketPath $qmpPath | ConvertFrom-Json) {
        Write-Error -ErrorId 'ReimsUsbBusy' 'This VM already has a USB/IP route.'
    }
    if ((Get-Service usbipd -ErrorAction SilentlyContinue).Status -eq 'Running' -or
        (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
        Write-Error -ErrorId 'ReimsUsbBusy' 'USB/IP is already in use.'
    }
    $phone = @(Get-PnpDevice -PresentOnly | Where-Object InstanceId -Match '^USB\\VID_05AC&PID_12[9AB][0-9A-F]\\')
    if ($phone.Count -ne 1 -or $phone[0].Status -ne 'OK') {
        Write-Error -ErrorId 'ReimsUsbNoPhone' 'Connect one normally booted iPhone by USB.'
    }
    $phoneId = $phone[0].InstanceId
    $deviceId = '05ac:' + ($phoneId.Split('\')[1].Split('_')[-1]).ToLowerInvariant()
    $allowedDeviceIds = @($deviceId) + $bootModeIds
    $location = @(Get-PhoneProperty $phoneId LocationPaths | Where-Object {
        $_ -match '^PCIROOT\([A-Fa-f0-9]+\)(?:#PCI\([A-Fa-f0-9]+\))+#USBROOT\([0-9]+\)(?:#USB\([0-9]+\))+$'
    })
    $stock = Join-Path $env:ProgramFiles 'usbipd-win/usbipd.exe'
    $start = [Diagnostics.ProcessStartInfo]::new($stock, 'state')
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    # The stock tool prints UTF-8 JSON. Without an explicit encoding PowerShell
    # decodes native output with the OEM code page and breaks non-ASCII names.
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stockJson = $process.StandardOutput.ReadToEnd()
        $null = $process.StandardError.ReadToEnd()
        if (!$process.WaitForExit(20000)) { throw 'The USB/IP device list did not respond.' }
        $stockCode = $process.ExitCode
    } finally { $process.Dispose() }
    if ($stockCode) { throw 'The USB/IP device list failed.' }
    $state = $stockJson | ConvertFrom-Json
    $record = @($state.Devices | Where-Object InstanceId -eq $phoneId)
    if ($record.Count -ne 1 -or $location.Count -ne 1 -or
        $record[0].BusId -notmatch '^[1-9][0-9]?-[1-9][0-9]?$' -or $record[0].PersistedGuid -or $record[0].ClientIPAddress) {
        throw 'The connected phone must be unshared and have a unique local USB port.'
    }
    $bus = $record[0].BusId
    $package = (Resolve-Path -LiteralPath $SignedDriverDirectory).Path
    $driverInf = Join-Path $package 'libusb0.inf'
    $catalog = Join-Path $package 'libusb0.cat'
    $originalSys = Join-Path $package 'amd64/libusb0.sys'
    $driverHashes = @{
        $driverInf = '62ABAB852A7FE61CFC9490A57908ED2793F3681575FABFB52987FEB44FD51AA3'
        $catalog = '8556E3387CEDE278353D0F6BBD74197F0ED43186E4891B1114491855BB9C66AB'
        $originalSys = 'CDA0070FE4F7C5DE5D3BB06FA6D7E29E6F6740C0F2FA319FB5C1AF235D78D616'
    }
    foreach ($file in $driverHashes.Keys) {
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $driverHashes[$file]) {
            throw 'Use the unmodified signed libusb-win32 1.4.0.2 binary package.'
        }
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $catalog
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '^CN=Microsoft Windows Hardware Compatibility Publisher,') {
        throw 'The driver catalog does not have the expected Windows hardware compatibility signature.'
    }
    $appleWasRunning = (Get-Service $regularApple -ErrorAction SilentlyContinue).Status -eq 'Running'
    $scope = [Threading.Mutex]::new($false, 'Global\ReimsGoIPhoneUsb')
    try { $scopeHeld = $scope.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $scopeHeld = $true }
    if (!$scopeHeld) {
        $scope.Dispose()
        Write-Error -ErrorId 'ReimsUsbBusy' 'Another Reims iPhone session is using the filter.'
    }
    $stagingAttempted = $false
    $serviceCreated = $false
    $filters = @{}
    $portEventSource = $null
    $routeRequested = $false
    $routeAttempted = $false
    $applePaused = $false
    $process = $null
    $oemInf = $null
    $failure = $null
    $cleanupErrors = [Collections.Generic.List[string]]::new()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $publishedState = $false
    try {
        # Refresh the guest-facing state before the slow driver staging so the
        # assistant keeps showing progress instead of a stale "not ready".
        if ($GuestOnly) { Publish-UsbState 'connecting' }
        if ((Get-Service libusb0 -ErrorAction SilentlyContinue) -or @(Get-LibUsbPackage).Count) {
            Write-Error -ErrorId 'ReimsUsbBusy' 'The libusb-win32 driver is already in use.'
        }
        $stagingAttempted = $true
        # pnputil stages the package through DISM and can take well over a
        # minute. Run it asynchronously and republish the guest-facing state so
        # the assistant does not drop back to "controller not ready" mid-stage.
        $pnputil = (Get-Command pnputil.exe -CommandType Application | Select-Object -First 1).Source
        $stage = Start-Process -FilePath $pnputil -ArgumentList ('/add-driver "{0}"' -f $driverInf) -WindowStyle Hidden -PassThru
        while (!$stage.HasExited) {
            if ($GuestOnly) { Publish-UsbState 'connecting' }
            Start-Sleep -Seconds 2
        }
        $stage.Refresh()
        $stageCode = $stage.ExitCode
        $stage.Dispose()
        if ($stageCode) { throw "Adding the signed package failed (pnputil $stageCode)." }
        $driver = @(Get-LibUsbPackage)
        if ($driver.Count -ne 1 -or $driver[0].Driver -notmatch '^oem\d+\.inf$') {
            throw 'The staged signed package could not be uniquely identified.'
        }
        $oemInf = $driver[0].Driver
        $sys = Get-StagedLibUsbSys (Get-FileHash -LiteralPath $originalSys).Hash
        if (!$sys) { throw 'The staged driver binary differs from the catalog-verified binary.' }
        Write-Host ("USB step: driver package ready in {0:n1}s." -f $clock.Elapsed.TotalSeconds)
        $null = & sc.exe create libusb0 type= kernel start= demand error= ignore binPath= $sys DisplayName= 'libusb-win32 1.4.0.2'
        if ($LASTEXITCODE) { throw "Creating the demand-start filter service failed (sc $LASTEXITCODE)." }
        $serviceCreated = $true
        $loadOutput = (& sc.exe start libusb0 | Out-String)
        $loadCode = $LASTEXITCODE
        Write-Verbose $loadOutput
        if ($loadCode -and $loadCode -ne 1056) { throw "Loading the verified kernel driver failed (sc $loadCode)." }
        if ($appleWasRunning) {
            $applePaused = $true
            Stop-Service -Name $regularApple
        }
        if (!(Enable-PhoneFilter $phoneId $location[0] $filters -Initial)) { throw 'The selected device moved to another USB port.' }
        $driverState = Get-CimInstance Win32_SystemDriver -Filter "Name = 'libusb0'"
        Write-Host "Selected USB signed filter=$($driverState.State), USB/IP bus=$bus."
        Write-Host ("USB step: device filter ready in {0:n1}s." -f $clock.Elapsed.TotalSeconds)
        $exporterArgs = @('server', "usbipd:Port=$port", 'usbipd:LoopbackOnly=true', 'usbipd:ReimsBackend=libusb-win32',
            "usbipd:ReimsPort=$bus", "usbipd:ReimsLocationPath=$($location[0])", "usbipd:ReimsDeviceIds=$($allowedDeviceIds -join ',')",
            "usbipd:ReimsOwnerPid=$PID", 'Logging:LogLevel:Default=Warning')
        $process = Start-Process -FilePath $exporter -ArgumentList $exporterArgs -WindowStyle Hidden -PassThru
        $deadline = [datetime]::UtcNow.AddSeconds(12)
        do {
            if ($process.HasExited) { throw 'The scoped USB/IP exporter stopped.' }
            $listeners = @(Get-NetTCPConnection -OwningProcess $process.Id -State Listen -ErrorAction SilentlyContinue)
            if ($listeners.Count) { break }
            Start-Sleep -Milliseconds 250
        } while ([datetime]::UtcNow -lt $deadline)
        if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1' -or $listeners[0].LocalPort -ne $port) {
            throw 'The exporter is not confined to the intended loopback port.'
        }
        Write-Host ("USB step: exporter ready in {0:n1}s." -f $clock.Elapsed.TotalSeconds)
        $phase = if ($GuestOnly) { 'connecting' } else { 'ready' }
        $publishedState = $true
        Publish-UsbState $phase
        Write-Host "Prepared $deviceId on the selected Windows USB/IP port $Port."
        try {
            $portEventSource = "ReimsUsbPnP-$nonce"
            $null = Register-CimIndicationEvent -Query 'SELECT * FROM Win32_DeviceChangeEvent WHERE EventType=2 OR EventType=3' -SourceIdentifier $portEventSource
        } catch {
            $portEventSource = $null
            Write-Verbose 'Device notifications are unavailable. The selected port will be polled.'
        }
        $nextReport = [datetime]::MinValue
        $nextPortCheck = [datetime]::MinValue
        $lastRequest = ''
        while (!$process.HasExited -and (Test-UsbControllerActive)) {
            $request = Read-UsbRequest
            if ($request -and $request.ID -ne $lastRequest) {
                $lastRequest = $request.ID
                if ($request.Action -eq 'release') { break }
                if (!$routeRequested) {
                    try {
                        Publish-UsbState 'connecting'
                        $routeAttempted = $true
                        $route = & $qmpScript -Command attach -SocketPath $qmpPath -Port $Port -Bus $bus | ConvertFrom-Json
                        $routeRequested = $true
                        Write-Host ("USB step: guest attach requested in {0:n1}s." -f $clock.Elapsed.TotalSeconds)
                    } catch {
                        Write-Warning "QEMU could not attach the selected USB device. $($_.Exception.Message)"
                        $phase = 'error'
                        # A monitor timeout can leave a route that was already accepted.
                        $route = & $qmpScript -Command status -SocketPath $qmpPath | ConvertFrom-Json
                        $routeRequested = $route -and $route.'tcp-port' -eq $Port -and $route.busid -eq $bus
                    }
                }
                $nextReport = [datetime]::MinValue
            }
            $portChanged = $false
            if ($portEventSource) {
                $events = @(Get-Event -SourceIdentifier $portEventSource -ErrorAction SilentlyContinue)
                $portChanged = $events.Count -gt 0
                foreach ($event in $events) { Remove-Event -EventIdentifier $event.EventIdentifier -ErrorAction SilentlyContinue }
            }
            if ($portChanged -or [datetime]::UtcNow -ge $nextPortCheck) {
                $nextPortCheck = [datetime]::UtcNow.AddSeconds(2)
                $candidate = Get-PhoneAtPort $location[0] $allowedDeviceIds
                if ($candidate) {
                    try {
                        if (Enable-PhoneFilter $candidate.InstanceId $location[0] $filters) {
                            $candidateId = '05ac:' + ($candidate.InstanceId.Split('\')[1].Split('_')[-1]).ToLowerInvariant()
                            Write-Host "USB mode $candidateId ready at $([DateTimeOffset]::UtcNow.ToString('o')) on port $bus."
                        }
                    } catch {
                        Write-Verbose 'The selected USB port is still changing device mode.'
                    }
                }
            }
            if ([datetime]::UtcNow -ge $nextReport) {
                if ($routeRequested) {
                    try {
                        $route = & $qmpScript -Command status -SocketPath $qmpPath | ConvertFrom-Json
                        if (!$route -or $route.'tcp-port' -ne $Port -or $route.busid -ne $bus) { break }
                        $phase = if ($route.attached) { 'connected' } else { 'waiting' }
                    } catch {
                        Write-Verbose 'The monitor did not respond to this status poll.'
                    }
                }
                Publish-UsbState $phase
                $nextReport = [datetime]::UtcNow.AddSeconds(4)
            }
            Start-Sleep -Milliseconds 400
        }
        if ($process.HasExited -and !$vm.HasExited) {
            throw "The session's USB/IP exporter exited ($($process.ExitCode))."
        }
    } catch {
        $failure = $_
    } finally {
        if ($portEventSource) {
            Unregister-Event -SourceIdentifier $portEventSource -ErrorAction SilentlyContinue
            Remove-Event -SourceIdentifier $portEventSource -ErrorAction SilentlyContinue
        }
        if ($routeAttempted -and !$vm.HasExited) {
            for ($attempt = 0; $attempt -lt 2; $attempt++) {
                try {
                    $null = & $qmpScript -Command detach -SocketPath $QmpPath -Port $port -Bus $bus
                    break
                } catch {
                    if ($attempt -eq 1 -and !$vm.HasExited) { $cleanupErrors.Add('QMP device removal: ' + $_.Exception.Message) }
                }
            }
        }
        if ($process -and !$process.HasExited) {
            try {
                $process.Kill()
                if (!$process.WaitForExit(4500)) { throw 'Timed out.' }
            } catch { $cleanupErrors.Add('Exporter shutdown: ' + $_.Exception.Message) }
        }
        foreach ($instanceId in $filters.Keys) {
            $saved = $filters[$instanceId]
            if (!$saved.Changed -and !$saved.Disabled) { continue }
            try {
                $connected = Get-PnpDevice -InstanceId $instanceId -PresentOnly -ErrorAction SilentlyContinue
                [ReimsPhoneFilter]::SetUpper($instanceId, $saved.Upper, !$connected)
                if ($saved.Disabled) {
                    Invoke-PhonePnP enable $instanceId
                    $saved.Disabled = $false
                } elseif ($connected) {
                    Invoke-PhonePnP restart $instanceId
                }
                if (([string[]]@(Get-PhoneProperty $instanceId UpperFilters) -join '|') -ne ($saved.Upper -join '|')) {
                    throw 'The original upper filter list could not be verified.'
                }
                $saved.Changed = $false
            } catch { $cleanupErrors.Add('Original phone upper filters: ' + $_.Exception.Message) }
        }
        $filterChanged = @($filters.Values | Where-Object { $_.Changed -or $_.Disabled }).Count -gt 0
        if ($serviceCreated -and !$filterChanged) {
            try {
                # The filter restore above usually unloads the demand-start driver
                # within a second. Waiting longer only delays the guest-facing
                # "ready" state, so stop it explicitly after a short grace.
                $deadline = [datetime]::UtcNow.AddSeconds(2)
                do {
                    $kernel = Get-CimInstance Win32_SystemDriver -Filter "Name = 'libusb0'"
                    if ($kernel.State -ne 'Running') { break }
                    Start-Sleep -Milliseconds 200
                } while ([datetime]::UtcNow -lt $deadline)
                if ($kernel.State -eq 'Running') {
                    $null = & sc.exe stop libusb0
                    if ($LASTEXITCODE -and $LASTEXITCODE -ne 1062) { throw "sc stop $LASTEXITCODE" }
                }
                $null = & sc.exe delete libusb0
                if ($LASTEXITCODE) { throw "sc delete $LASTEXITCODE" }
                $serviceCreated = $false
            } catch { $cleanupErrors.Add('Temporary filter service: ' + $_.Exception.Message) }
        }
        if ($applePaused) {
            try {
                Start-Service -Name $regularApple
                Write-Host "Windows Apple Mobile Device Service: $((Get-Service $regularApple).Status)."
            } catch { $cleanupErrors.Add('Apple device service restore: ' + $_.Exception.Message) }
        }
        if ($stagingAttempted -and !$serviceCreated -and !$filterChanged) {
            try {
                if (!$oemInf) {
                    $drivers = @(Get-LibUsbPackage)
                    if ($drivers.Count -gt 1) { throw 'More than one matching package exists.' }
                    if ($drivers.Count -eq 1) { $oemInf = $drivers[0].Driver }
                }
                if ($oemInf) {
                    if ($oemInf -notmatch '^oem\d+\.inf$') { throw 'Unexpected packaged driver name.' }
                    $null = & pnputil.exe /delete-driver $oemInf
                    if ($LASTEXITCODE) { throw "pnputil delete-driver $LASTEXITCODE" }
                }
            } catch { $cleanupErrors.Add('Temporary signed package: ' + $_.Exception.Message) }
        }
        if ($filterChanged -or $serviceCreated -or $cleanupErrors.Count) {
            Write-Host ('Rollback requires attention. ' + ($cleanupErrors -join '; '))
        } elseif ($stagingAttempted) {
            $restored = Get-PnpDevice -InstanceId $phoneId -PresentOnly -ErrorAction SilentlyContinue
            # This wait only reports whether Windows sees the iPhone again. The
            # session is already restored, so do not hold "ready" for long.
            $deadline = [datetime]::UtcNow.AddSeconds(2)
            do {
                $portable = @(Get-PnpDevice -PresentOnly -Class WPD -ErrorAction SilentlyContinue | Where-Object {
                    $_.FriendlyName -eq 'Apple iPhone' -and $_.Status -eq 'OK'
                })
                if ($portable.Count) { break }
                Start-Sleep -Milliseconds 300
            } while ([datetime]::UtcNow -lt $deadline)
            Write-Host "Temporary filter rolled back. Windows USB parent=$($restored.Status); iPhone WPD visible=$($portable.Count -gt 0)."
        }
        if ($publishedState -and !$GuestOnly) {
            try { Publish-UsbState 'closed' }
            catch { Write-Verbose 'The status file could not be finalized and will expire automatically.' }
        }
        $scope.ReleaseMutex()
        $scope.Dispose()

    }

    if ($cleanupErrors.Count) {
        Write-Error -ErrorId 'ReimsUsbRollback' 'The iPhone USB session rollback needs attention.'
    }
    if ($failure) { throw $failure }
}

if (!$GuestOnly) {
    if (!$isAdministrator) { throw 'Open the host controller with administrator rights.' }
    if (!$supportsUsb) { throw 'The selected VM requires a Reims QEMU runtime with usb-ip support.' }
    Invoke-IPhoneCapture
    return
}

# Standby is scoped to the existing VM and does not open an exporter or change Windows USB state.
$vmIdentity = [Text.Encoding]::UTF8.GetBytes($vmDir.ToUpperInvariant())
$mutexId = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($vmIdentity)).Substring(0, 24)
$watcher = [Threading.Mutex]::new($false, "Local\ReimsGoIPhoneGuest-$mutexId")
$watcherHeld = $false
try {
    # A restarted VM can reach afterStart while the previous controller is
    # still restoring the iPhone driver. Wait for the shared state owner, but
    # keep publishing our phase so the guest shows progress rather than the
    # assistant's "controller not ready" during the handoff.
    $phase = if (!$supportsUsb) { 'unsupported' } elseif (!$isAdministrator) { 'permission' } else { 'ready' }
    $nextPrepareReport = [datetime]::MinValue
    $handoffDeadline = [datetime]::UtcNow.AddSeconds(90)
    while ((Test-UsbControllerActive) -and [datetime]::UtcNow -lt $handoffDeadline) {
        if ([datetime]::UtcNow -ge $nextPrepareReport) {
            Publish-UsbState $phase
            $nextPrepareReport = [datetime]::UtcNow.AddSeconds(2)
        }
        try { $watcherHeld = $watcher.WaitOne(500) }
        catch [Threading.AbandonedMutexException] { $watcherHeld = $true }
        if ($watcherHeld) { break }
    }
    if (!$watcherHeld -or !(Test-UsbControllerActive)) { return }

    $nextReport = [datetime]::MinValue
    while (Test-UsbControllerActive) {
        if ([datetime]::UtcNow -ge $nextReport) {
            Publish-UsbState $phase
            $nextReport = [datetime]::UtcNow.AddSeconds(4)
        }
        if ($supportsUsb -and $isAdministrator) {
            $request = Read-UsbRequest
            if ($request) {
                $phase = 'ready'
                if ($request.Action -eq 'connect') {
                    try {
                        Publish-UsbState 'connecting'
                        Invoke-IPhoneCapture
                    } catch {
                        Write-Warning ($_.Exception.Message -replace '(?i)(USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}\\)[^,\s]+', '$1[hidden]')
                        switch -Regex ($_.FullyQualifiedErrorId) {
                            '^ReimsUsbNoPhone' { $phase = 'no-phone' }
                            '^ReimsUsbBusy' { $phase = 'busy' }
                            '^ReimsUsbRollback' { $phase = 'rollback' }
                            default { $phase = 'error' }
                        }
                    }
                }
                $nonce = [guid]::NewGuid().ToString('N')
                Publish-UsbState $phase
                if ($phase -eq 'rollback') { return }
                $nextReport = [datetime]::UtcNow.AddSeconds(4)
            }
        }
        Start-Sleep -Milliseconds 400
    }
    Publish-UsbState 'closed'
} finally {
    if ($watcherHeld) { $watcher.ReleaseMutex() }
    $watcher.Dispose()
}
