param(
    [Parameter(Mandatory)][ValidateSet('supported','status','attach','detach')][string]$Command,
    [Parameter(Mandatory)][string]$SocketPath,
    [int]$Port,
    [string]$Bus,
    [ValidatePattern('^0x[0-9A-Fa-f]{4}$')][string]$Vendor = '0x05ac',
    [int]$TimeoutMs = 8000,
    [int]$ConnectTimeoutMs = 1800,
    [bool]$Wait = $false
)

$ErrorActionPreference = 'Stop'
$id = 'reims-usbip'
$path = "/machine/peripheral/$id"
$socket = [Net.Sockets.Socket]::new([Net.Sockets.AddressFamily]::Unix,[Net.Sockets.SocketType]::Stream,[Net.Sockets.ProtocolType]::Unspecified)
$stream = $null

function Invoke-Qmp($Reader, $Writer, [string]$Operation, [hashtable]$Arguments = @{}) {
    $request = @{ execute = $Operation; arguments = $Arguments } | ConvertTo-Json -Depth 6 -Compress
    $Writer.WriteLine($request)
    do {
        $line = $Reader.ReadLine()
        if (!$line) { throw 'The QEMU monitor closed.' }
        $reply = $line | ConvertFrom-Json -AsHashtable
        if ($reply.Contains('error')) { throw $reply.error.desc }
    } until ($reply.Contains('return'))
    return ,$reply.return
}

function Get-USBRoute($Reader, $Writer) {
    $children = Invoke-Qmp $Reader $Writer 'qom-list' @{path='/machine/peripheral'}
    foreach ($child in $children) {
        if ($child.name -ne $id) { continue }
        if ($child.type -ne 'child<usb-ip>') { throw 'The USB device ID belongs to another device.' }
        return [ordered]@{
            attached = Invoke-Qmp $Reader $Writer 'qom-get' @{path=$path; property='attached'}
            busid = Invoke-Qmp $Reader $Writer 'qom-get' @{path=$path; property='busid'}
            'tcp-port' = Invoke-Qmp $Reader $Writer 'qom-get' @{path=$path; property='tcp-port'}
        }
    }
}

try {
    $socket.ReceiveTimeout = $TimeoutMs
    $socket.SendTimeout = $TimeoutMs
    $socket.Connect([Net.Sockets.UnixDomainSocketEndPoint]::new($SocketPath))
    $stream = [Net.Sockets.NetworkStream]::new($socket)
    $reader = [IO.StreamReader]::new($stream)
    $writer = [IO.StreamWriter]::new($stream, [Text.UTF8Encoding]::new($false))
    $writer.AutoFlush = $true
    $greeting = $reader.ReadLine() | ConvertFrom-Json -AsHashtable
    if (!$greeting.Contains('QMP')) { throw 'Expected a QEMU monitor.' }
    Invoke-Qmp $reader $writer 'qmp_capabilities' | Out-Null
    if ($Command -eq 'supported') {
        $types = Invoke-Qmp $reader $writer 'qom-list-types' @{implements='usb-device'; abstract=$false}
        ConvertTo-Json -InputObject ([bool]($types.name -contains 'usb-ip')) -Compress
        return
    }
    $route = Get-USBRoute $reader $writer

    if ($Command -eq 'attach') {
        if ($route -or $Port -lt 1 -or $Port -gt 65535 -or $Bus -notmatch '^[1-9][0-9]?-[1-9][0-9]?$') {
            throw 'The route already exists or its USB/IP address is invalid.'
        }
        if (!(Invoke-Qmp $reader $writer 'query-status').running) { throw 'The existing VM is not running.' }
        Invoke-Qmp $reader $writer 'device_add' @{
            driver='usb-ip'; id=$id; bus='xhci.0'; host='127.0.0.1'; 'tcp-port'=$Port; busid=$Bus;
            vendorid=[Convert]::ToInt32($Vendor, 16); reconnect=$true; 'reconnect-delay'=800; wait=$Wait;
            'guest-reset'=$false; 'connect-timeout'=$ConnectTimeoutMs
        } | Out-Null
        $route = Get-USBRoute $reader $writer
    }
    if ($Command -eq 'detach' -and $route) {
        if ($route.'tcp-port' -ne $Port -or $route.busid -ne $Bus) { throw 'A different session owns this USB route.' }
        Invoke-Qmp $reader $writer 'device_del' @{id=$id} | Out-Null
        $deadline = [DateTime]::UtcNow.AddSeconds(3)
        do {
            $route = Get-USBRoute $reader $writer
            if (!$route -or $route.'tcp-port' -ne $Port -or $route.busid -ne $Bus) { break }
            Start-Sleep -Milliseconds 100
        } while ([DateTime]::UtcNow -lt $deadline)
        if ($route -and $route.'tcp-port' -eq $Port -and $route.busid -eq $Bus) {
            throw 'QEMU accepted USB removal, but the route is still present.'
        }
        $route = $null
    }
    ConvertTo-Json -InputObject $route -Compress
} finally {
    if ($stream) { $stream.Dispose() }
    $socket.Dispose()
}
