# ------------------------------------------------------------
# RustDesk unattended deployment helper
#
# What it does:
#   - Downloads the newest 64-bit RustDesk MSI from GitHub
#   - Installs it silently, registers/starts the Windows service
#   - Applies your config ID, password, and assigns the device
#   - Prints the RustDesk ID and password when finished
#
# How to use:
#   1. Edit the variables below:
#        $rustdesk_pw  – password to set on every endpoint
#        $rustdesk_cfg – config ID from your RustDesk server
#        $rd_token     – RustDesk server token for --assign
#        $rd_user      – user/tech ID to own the device
#   2. Copy this script to the target Windows PC.
#   3. Run PowerShell as Administrator (script relaunches elevated if needed).
#   4. (Optional) If execution policy blocks the run:
#        Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
#   5. Execute: .\RustdeskDeploy.ps1
#
# The machine will show up on your RustDesk server with the supplied
# credentials once the script completes.
# ------------------------------------------------------------

# Set error action preference
$ErrorActionPreference = 'Stop'

# Define variables
$rustdesk_pw = ""
$rustdesk_cfg = ""
$rd_token = ""
$rd_user = ""
$tempDir = "C:\Temp"
$installerPath = "$tempDir\rustdesk_installer.msi"
$serviceName = "RustDesk"

# Function to retrieve the latest RustDesk MSI download link
function Get-LatestRustDesk {
    try {
        $releasePage = Invoke-WebRequest -Uri 'https://github.com/rustdesk/rustdesk/releases/latest' -UseBasicParsing
        if ($releasePage.StatusCode -ne 200) {
            Write-Error "Failed to retrieve the latest release page. Status code: $($releasePage.StatusCode)"
            exit 1
        }

        # Extract the download link for the latest MSI installer
        $downloadLink = ($releasePage.Links | Where-Object {
            $_.href -match '/rustdesk/rustdesk/releases/download/[\d\.]+/rustdesk-[\d\.]+-x86_64\.msi$'
        } | Select-Object -First 1).href

        if (-not $downloadLink) {
            Write-Error "Failed to find the download link for the latest RustDesk MSI installer."
            exit 1
        }

        # Check if the href is an absolute URL
        if ($downloadLink -match '^https://') {
            return $downloadLink
        } else {
            return "https://github.com$downloadLink"
        }
    } catch {
        Write-Error "Error retrieving the latest RustDesk version: $_"
        exit 1
    }
}

# Ensure the script is running with administrative privileges
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Output "Restarting script with administrative privileges..."
    Start-Process PowerShell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

# Create temporary directory if it doesn't exist
if (-not (Test-Path -Path $tempDir)) {
    New-Item -ItemType Directory -Path $tempDir | Out-Null
}

# Retrieve the latest RustDesk download link
$downloadLink = Get-LatestRustDesk

# Download the RustDesk installer
Write-Output "Downloading RustDesk MSI installer..."
try {
    Invoke-WebRequest -Uri $downloadLink -OutFile $installerPath -UseBasicParsing
    Write-Output "Download completed."
} catch {
    Write-Error "Failed to download RustDesk installer from ${downloadLink}: $_"
    exit 1
}

# Install RustDesk silently
Write-Output "Installing RustDesk..."
try {
    $msiArguments = @(
        "/i", "`"$installerPath`"",
        "/qn",
        "INSTALLFOLDER=`"C:\Program Files\RustDesk`"",
        "CREATESTARTMENUSHORTCUTS=Y",
        "CREATEDESKTOPSHORTCUTS=N",
        "/l*v", "`"$env:TEMP\rustdesk_install.log`""
    )
    Start-Process -FilePath "msiexec.exe" -ArgumentList $msiArguments -Wait -NoNewWindow
    Write-Output "RustDesk installed successfully."
} catch {
    Write-Error "RustDesk installation failed. Check the log at $env:TEMP\rustdesk_install.log for details."
    exit 1
}

# Clean up installer
Remove-Item -Path $installerPath -Force
Write-Output "Installer cleaned up."

# Install RustDesk service if not present
try {
    if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) {
        Write-Output "Installing RustDesk service..."
        Start-Process -FilePath "$env:ProgramFiles\RustDesk\rustdesk.exe" -ArgumentList '--install-service' -Wait -NoNewWindow
        Start-Sleep -Seconds 10
    }
} catch {
    Write-Error "Failed to install RustDesk service: $_"
    exit 1
}

# Start RustDesk service if not running
try {
    $service = Get-Service -Name $serviceName
    if ($service.Status -ne 'Running') {
        Start-Service -Name $serviceName
        Write-Output "RustDesk service started."
    }
} catch {
    Write-Error "Failed to start RustDesk service: $_"
    exit 1
}

# Apply RustDesk configuration
Write-Output "Applying RustDesk configuration..."
try {
    & "$env:ProgramFiles\RustDesk\rustdesk.exe" --config $rustdesk_cfg | Out-Null
    & "$env:ProgramFiles\RustDesk\rustdesk.exe" --password $rustdesk_pw | Out-Null
    & "$env:ProgramFiles\RustDesk\rustdesk.exe" --assign --token $rd_token --user_name $rd_user | Out-Null
    Write-Output "Configuration applied successfully."
} catch {
    Write-Error "Failed to apply RustDesk configuration: $_"
    exit 1
}

# Retrieve and display RustDesk ID with output suppression for stability
try {
    $rustdesk_id = & "$env:ProgramFiles\RustDesk\rustdesk.exe" --get-id 2>&1 | Out-String
    Write-Output "RustDesk ID: $rustdesk_id"
    Write-Output "Password: $rustdesk_pw"
} catch {
    Write-Error "Failed to retrieve RustDesk ID: $_"
    exit 1
}

Write-Output "Deployment completed."
