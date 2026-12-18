# Tiny zero-dependency HTTP server for Ondelo PS3 Receiver
# Run on your PC, then open http://<YOUR-PC-IP>:8080 on your PS3 browser.

param(
    [int]$Port = 8080
)

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Listener = New-Object System.Net.HttpListener
$Listener.Prefixes.Add("http://+:$Port/")

try {
    $Listener.Start()
} catch {
    $Listener = New-Object System.Net.HttpListener
    $Listener.Prefixes.Add("http://localhost:$Port/")
    $Listener.Start()
    Write-Host "Note: Run PowerShell as Administrator to bind all LAN IPs (http://+:$Port/)." -ForegroundColor Yellow
}

$LocalIps = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } | Select-Object -ExpandProperty IPAddress
Write-Host "Ondelo PS3 Receiver serving $Root on port $Port" -ForegroundColor Green
foreach ($ip in $LocalIps) {
    Write-Host "  Open on PS3: http://${ip}:$Port/" -ForegroundColor Cyan
}
Write-Host "Press Ctrl+C to stop."

try {
    while ($Listener.IsListening) {
        $Ctx = $Listener.GetContext()
        $Path = $Ctx.Request.Url.AbsolutePath.TrimStart('/')
        if ([string]::IsNullOrWhiteSpace($Path)) { $Path = "index.html" }
        $File = Join-Path $Root $Path
        if (Test-Path $File -PathType Leaf) {
            $Bytes = [System.IO.File]::ReadAllBytes($File)
            $Ctx.Response.ContentType = if ($File.EndsWith(".html")) { "text/html; charset=utf-8" } else { "application/octet-stream" }
            $Ctx.Response.ContentLength64 = $Bytes.Length
            $Ctx.Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
        } else {
            $Ctx.Response.StatusCode = 404
        }
        $Ctx.Response.Close()
    }
} finally {
    $Listener.Stop()
}
