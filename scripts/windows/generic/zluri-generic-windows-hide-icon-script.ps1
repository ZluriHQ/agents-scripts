# Windows MDM Configuration Script

# Configuration variables
$ORG_TOKEN = "<orgToken>" # needs to be added by the customer
$INTERVAL = 600000  # check enrollment API in ms
$SCREEN_RECORD = "off"  # screen recording permission
$LOCAL_SERVER = "on"  # node auth server
$HIDE_ZLURI_TRAY_ICON = $true  # Setting this flag will not show the zluri icon on the status bar
$REGION = ""  # us or ca. Leave empty if your Zluri account is in the US

# Validate required inputs
if ($ORG_TOKEN -eq "<orgToken>" -or [string]::IsNullOrEmpty($ORG_TOKEN)) {
    Write-Host "Error: ORG_TOKEN must be set in the script"
    exit 1
}

# Function to find Zluri installation entries (works for both per-user and system installs)
function Find-ZluriEntries {
    $uninstallPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"
    )

    # Enumerate all user hives (for per-user installs)
    $userHives = Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^HKEY_USERS' }

    foreach ($hive in $userHives) {
        $uninstallPaths += "$($hive.PSPath)\Software\Microsoft\Windows\CurrentVersion\Uninstall"
    }

    $entries = @()
    foreach ($path in $uninstallPaths) {
        if (Test-Path $path) {
            Get-ChildItem $path | ForEach-Object {
                $props = Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue
                if ($props.DisplayName -match 'zluri') {
                    $entries += [PSCustomObject]@{
                        DisplayName     = $props.DisplayName
                        Version         = $props.DisplayVersion
                        UninstallString = $props.UninstallString
                        KeyPath         = $_.PSPath
                    }
                }
            }
        }
    }
    return $entries
}

# Check if Zluri is installed
$ZluriEntries = @(Find-ZluriEntries)
if ($ZluriEntries.Count -eq 0) {
    Write-Host "Error: Zluri is not installed"
    exit 1
}

# Get the executable path from the first entry
$ZluriEntry = $ZluriEntries[0]
$ZluriExe = $null


# Try to extract executable path from uninstall string
if (-not $ZluriExe -and $ZluriEntry.UninstallString) {
    # Clean up the uninstall string and extract directory
    $uninstallString = $ZluriEntry.UninstallString -replace '"', ''
    
    # Only process if it's an actual executable path (not MSI uninstall)
    if ($uninstallString -match '(.+\.exe)' -and $uninstallString -notmatch 'MsiExec\.exe') {
        $uninstallExe = $matches[1]
        if (Test-Path $uninstallExe) {
            $installDir = Split-Path -Path $uninstallExe -Parent
            $testPath = Join-Path -Path $installDir -ChildPath "zluri.exe"
            if (Test-Path $testPath) {
                $ZluriExe = $testPath
                Write-Host "Found executable via uninstall string: $ZluriExe"
            }
        }
    }
}

# Fallback to common installation paths if not found
if (-not $ZluriExe) {
    Write-Host "Searching common installation locations..."
    
    # Check all user profiles for per-user installs
    $userProfiles = Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue
    
    $commonPaths = @(
        "${env:ProgramFiles}\zluri\zluri.exe",
        "${env:ProgramFiles(x86)}\zluri\zluri.exe"
    )
    
    # Add paths for all user profiles
    foreach ($profile in $userProfiles) {
        $commonPaths += Join-Path $profile.FullName "AppData\Local\Programs\zluri\zluri.exe"
        $commonPaths += Join-Path $profile.FullName "AppData\Roaming\zluri\zluri.exe"
    }
    
    foreach ($path in $commonPaths) {
        Write-Host "Checking: $path"
        if (Test-Path $path) {
            $ZluriExe = $path
            Write-Host "Found at: $path"
            break
        }
    }
}

if (-not $ZluriExe -or -not (Test-Path $ZluriExe)) {
    Write-Host "Error: Zluri executable not found"
    Write-Host "Registry uninstall string: $($ZluriEntry.UninstallString)"
    exit 1
}

Write-Host "Current user: $env:USERNAME"
Write-Host "Zluri found: $($ZluriEntries[0].DisplayName) - Version: $($ZluriEntries[0].Version)"
Write-Host "Zluri executable: $ZluriExe"
Write-Host "Local server: $LOCAL_SERVER"

# Creating config JSON
$configValues = '{
    "org_token": "' + $ORG_TOKEN + '",
    "interval": "' + $INTERVAL + '",
    "screen_recording": "' + $SCREEN_RECORD + '",
    "silent_auth": "on",
    "local_server": "' + $LOCAL_SERVER + '",
    "hide_zluri_tray_icon": "' + $HIDE_ZLURI_TRAY_ICON.ToString().ToLower() + '"' + $(if ($REGION) { ', "region": "' + $REGION + '"' }) + '
}'


# Writing config file to Local App Data directory
$filePath = "$env:localappdata\client-config.json"
New-Item -Path $filePath -ItemType "file" -Force -Value $configValues
Write-Host "Written config to temp directory"

# Creating ProgramData directory if it doesn't exist
$ProgramDataDir = "C:\ProgramData\zluri"
if (-not (Test-Path $ProgramDataDir)) {
    New-Item -ItemType Directory -Path $ProgramDataDir -Force | Out-Null
}

# Writing config file to ProgramData directory
$filePath = "$ProgramDataDir\client-config.json"
New-Item -Path $filePath -ItemType "file" -Force -Value $configValues
Write-Host "Written config to ProgramData directory"


# Kill existing zluri process
$ZluriProcess = Get-Process -Name "zluri" -ErrorAction SilentlyContinue
if ($ZluriProcess) {
    Write-Host "Stopping zluri process"
    Stop-Process -Name "zluri" -Force -ErrorAction SilentlyContinue

    # Wait up to 60 seconds
    Wait-Process -Name "zluri" -Timeout 60 -ErrorAction SilentlyContinue  
    if (-not (Get-Process -Name "zluri" -ErrorAction SilentlyContinue)) {  
        Write-Output "zluri stopped gracefully"  
    }
}

# Start zluri application
Write-Host "Starting zluri application"
try {
    if (-not $ZluriExe -or -not (Test-Path $ZluriExe)) {
        throw "Zluri executable not found at: $ZluriExe"
    }
    
    # Using cmd.exe with start command to fully detach the process
    $cmdArgs = "/c start `"`" `"$ZluriExe`""
    Start-Process -FilePath "cmd.exe" -ArgumentList $cmdArgs -WindowStyle Hidden -ErrorAction Stop
    
    # Wait up to 120 seconds for zluri to start
    for ($i = 0; $i -lt 120; $i++) {
        $proc = Get-Process -Name "zluri" -ErrorAction SilentlyContinue
        if ($proc) {
            Write-Output "zluri started"
            break
        }
        Start-Sleep -Seconds 1
    }
    
    # Verifying it started
    if (Get-Process -Name "zluri" -ErrorAction SilentlyContinue) {
        Write-Host "Zluri started successfully"
    } else {
        Write-Host "Zluri may not have started properly"
    }
} catch {
    Write-Host "Error starting zluri: $_"
    exit 1
}

Write-Host "Configuration completed"
exit 0