param(
    [string]$Token,
    [string]$RemotePath = "",
    [string]$LocalPath = ".",
    [switch]$ResetToken
)

$ClientID = "ff4d27e8c37d4e14b20cbb519bc37c17"
$baseUrl = "https://webdav.yandex.ru"
$tokenFile = Join-Path $env:LOCALAPPDATA "ydisk\token.txt"
$Script:Token = $Token

# --- Token management ---
function Save-Token {
    $dir = Split-Path $tokenFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Set-Content -Path $tokenFile -Value $Script:Token
    Write-Host "Token saved to $tokenFile"
}

function Prompt-NewToken {
    $authUrl = "https://oauth.yandex.ru/authorize?response_type=token&client_id=$ClientID"
    Write-Host "`nOpen this URL in your browser and authorize access:" -ForegroundColor Yellow
    Write-Host $authUrl -ForegroundColor Cyan
    Start-Process $authUrl
    Write-Host "`nAfter authorizing, paste the token here and press Enter:`n" -ForegroundColor Yellow
    $Script:Token = Read-Host "Token"
    if (-not $Script:Token) { Write-Host "No token provided." -ForegroundColor Red; exit 1 }
    Save-Token
}

function Test-Token {
    $req = [System.Net.WebRequest]::Create("$baseUrl/")
    $req.Method = "PROPFIND"
    $req.Headers["Authorization"] = "OAuth $Script:Token"
    $req.Headers["Depth"] = "0"
    try {
        $resp = $req.GetResponse()
        $resp.Close()
        return $true
    } catch {
        return $false
    }
}

function Load-Token {
    if ($ResetToken -and (Test-Path $tokenFile)) {
        Remove-Item $tokenFile -Force
        Write-Host "Saved token removed."
    }
    if ($Script:Token) { return }
    if (Test-Path $tokenFile) {
        $Script:Token = (Get-Content $tokenFile -Raw).Trim()
        Write-Host "Loaded saved token."
        return
    }
    Prompt-NewToken
}

function Ensure-Token {
    Load-Token
    if (-not (Test-Token)) {
        Write-Host "Token is invalid or expired. Please get a new one." -ForegroundColor Red
        if (Test-Path $tokenFile) { Remove-Item $tokenFile -Force }
        Prompt-NewToken
        if (-not (Test-Token)) {
            Write-Host "New token is also invalid. Aborting." -ForegroundColor Red
            exit 1
        }
    }
    Write-Host "Token is valid." -ForegroundColor Green
}

# --- WebDAV client ---
function Invoke-WebDav {
    param($Method, $Uri, $Body)
    $req = [System.Net.WebRequest]::Create($Uri)
    $req.Method = $Method
    $req.Headers["Authorization"] = "OAuth $Script:Token"
    if ($Body) {
        $req.ContentType = "application/octet-stream"
        $req.ContentLength = $Body.Length
        $stream = $req.GetRequestStream()
        $stream.Write($Body, 0, $Body.Length)
        $stream.Close()
    }
    try {
        $resp = $req.GetResponse()
        $resp.Close()
    } catch {
        $status = $_.Exception.InnerException.Response.StatusCode.value__
        if ($status -in @(409, 201, 405)) { return }
        throw
    }
}

# --- Sync logic ---
function Sync-Dir {
    param($LocalDir, $RemotePrefix)
    $dirName = Split-Path (Resolve-Path $LocalDir) -Leaf

    Get-ChildItem -Path $LocalDir -Force | ForEach-Object {
        if ($_.PSIsContainer) {
            $subRemote = if ($RemotePrefix) { "$RemotePrefix/$dirName" } else { $dirName }
            try { Invoke-WebDav -Method MKCOL -Uri "$baseUrl/$($subRemote)/$($_.Name)/" } catch {}
            Sync-Dir -LocalDir $_.FullName -RemotePrefix $subRemote
        } else {
            $rel = $_.FullName.Substring((Resolve-Path $LocalPath).Length + 1)
            $remoteFile = "$remoteDir/$rel" -replace '\\', '/'
            Write-Host "Uploading: $rel"
            $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
            Invoke-WebDav -Method PUT -Uri "$baseUrl/$remoteFile" -Body $bytes
        }
    }
}

# --- Main ---
Ensure-Token

$folderName = Split-Path (Resolve-Path $LocalPath) -Leaf
$remoteDir = if ($RemotePath) { "$RemotePath/$folderName".TrimStart('/') } else { $folderName }

try {
    Invoke-WebDav -Method MKCOL -Uri "$baseUrl/$remoteDir/"
    Write-Host "Created remote folder: $remoteDir"
} catch {
    $status = $_.Exception.InnerException.Response.StatusCode.value__
    if ($status -eq 401) {
        Write-Host "Token expired during operation. Re-authenticating..." -ForegroundColor Yellow
        if (Test-Path $tokenFile) { Remove-Item $tokenFile -Force }
        Prompt-NewToken
        if (-not (Test-Token)) { Write-Host "New token invalid." -ForegroundColor Red; exit 1 }
        Invoke-WebDav -Method MKCOL -Uri "$baseUrl/$remoteDir/"
    } else {
        Write-Host "Remote folder '$remoteDir' may already exist."
    }
}

$elapsed = Measure-Command { Sync-Dir -LocalDir (Resolve-Path $LocalPath) -RemotePrefix "" }
Write-Host "Done in $($elapsed.TotalSeconds.ToString('F1'))s"
