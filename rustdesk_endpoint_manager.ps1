#Requires -Version 5.1

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic

# --- Actions configuration and helpers ---
$ActionDefinitions = @(
    # -- Disable/Enable via PATCHing a field on the device (common pattern) --
    [PSCustomObject]@{
        Name = 'Disable Device (PATCH)'
        Method = 'PATCH'
        Path = '/api/devices/{id}'
        BodyTemplate = '{ "disabled": true }'
        ConfirmMessage = 'Are you sure you want to DISABLE {count} device(s)?'
    }

Function Get-CandidateIds {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string]$Id
    )
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Id)) { $candidates.Add([string]$Id) | Out-Null }
    # If it's a GUID with dashes, also try simple format (32 chars, no dashes)
    try {
        if ($Id -and $Id.Contains('-')) {
            $simple = $Id -replace '-', ''
            if ($simple.Length -eq 32) { $candidates.Add($simple) | Out-Null }
        }
    } catch {}
    # Try to resolve guid from peers API
    try {
        $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
        $peersUrl = ($ServerUrl.TrimEnd('/')) + "/api/peers?current=1&pageSize=1&id=" + [uri]::EscapeDataString($Id)
        if ($script:EnableApiLogging) { Write-ApiLog ("Resolve GUID via {0}" -f $peersUrl) }
        $resp = Invoke-RestMethod -Uri $peersUrl -Headers $headers -Method GET -ErrorAction Stop
        if ($resp -and $resp.data -and $resp.data.Count -gt 0) {
            $guid = [string]$resp.data[0].guid
            if ($guid) {
                $candidates.Add($guid) | Out-Null
                try {
                    $simple2 = $guid -replace '-', ''
                    if ($simple2.Length -eq 32) { $candidates.Add($simple2) | Out-Null }
                } catch {}
            }
        }
    } catch {
        if ($script:EnableApiLogging) { Write-ApiLog ("Resolve GUID failed for id {0}: {1}" -f $Id, (Get-HttpErrorDetails $_.Exception)) }
        try { $status = [int]$_.Exception.Response.StatusCode } catch { $status = $null }
        if ($status -eq 403) { $script:GuidResolveForbidden = $true }
    }
    return ($candidates | Select-Object -Unique)
}

Function Get-DeviceGuid {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string]$Id
    )
    # For DELETE operations, we need the GUID format (with dashes)
    if ($script:EnableApiLogging) { Write-ApiLog ("Attempting to resolve GUID for ID: {0}" -f $Id) }
    
    # First check: If the ID is already in GUID format (36 chars with dashes), use it
    if ($Id -and $Id.Contains('-') -and $Id.Length -eq 36) {
        if ($script:EnableApiLogging) { Write-ApiLog ("ID is already in GUID format: {0}" -f $Id) }
        return $Id
    }
    
    # Second check: If it's 32 chars without dashes, try to format it as GUID
    if ($Id -and -not $Id.Contains('-') -and $Id.Length -eq 32) {
        try {
            # Try to parse as GUID and format with dashes
            $guidObj = [System.Guid]::Parse($Id)
            $formatted = $guidObj.ToString()
            if ($script:EnableApiLogging) { Write-ApiLog ("Formatted 32-char ID to GUID: {0}" -f $formatted) }
            return $formatted
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Could not parse 32-char ID as GUID: {0}" -f $Id) }
        }
    }
    
    $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
    $baseUrl = $ServerUrl.TrimEnd('/')
    
    # Third check: Try to get device details from /api/devices/{id}
    try {
        $deviceUrl = "$baseUrl/api/devices/$([uri]::EscapeDataString($Id))"
        if ($script:EnableApiLogging) { Write-ApiLog ("Trying /api/devices/{id}: {0}" -f $deviceUrl) }
        $device = Invoke-RestMethod -Uri $deviceUrl -Headers $headers -Method GET -ErrorAction Stop
        
        # Try to extract GUID from various possible fields
        $possibleGuidFields = @('guid', 'id', 'device_id', 'deviceId', 'uuid')
        foreach ($field in $possibleGuidFields) {
            if ($device.PSObject.Properties.Name -contains $field) {
                $guid = [string]$device.$field
                if ($guid -and $guid.Contains('-') -and $guid.Length -eq 36) {
                    if ($script:EnableApiLogging) { Write-ApiLog ("Found GUID in field '{0}': {1}" -f $field, $guid) }
                    return $guid
                }
            }
        }
        
        # Log the device object to help diagnose
        if ($script:EnableApiLogging) {
            try {
                $deviceJson = $device | ConvertTo-Json -Depth 3 -Compress
                Write-ApiLog ("Device object fields: {0}" -f $deviceJson)
            } catch {}
        }
    } catch {
        if ($script:EnableApiLogging) { Write-ApiLog ("Failed to get device details: {0}" -f (Get-HttpErrorDetails $_.Exception)) }
    }
    
    # Fourth check: Try the peers API (only if not already marked as forbidden)
    if (-not $script:GuidResolveForbidden) {
        try {
            $peersUrl = "$baseUrl/api/peers?current=1&pageSize=1&id=$([uri]::EscapeDataString($Id))"
            if ($script:EnableApiLogging) { Write-ApiLog ("Trying /api/peers: {0}" -f $peersUrl) }
            $resp = Invoke-RestMethod -Uri $peersUrl -Headers $headers -Method GET -ErrorAction Stop
            
            if ($resp -and $resp.data -and $resp.data.Count -gt 0) {
                $peer = $resp.data[0]
                
                # Try to extract GUID from various possible fields
                $possibleGuidFields = @('guid', 'id', 'device_id', 'deviceId', 'uuid')
                foreach ($field in $possibleGuidFields) {
                    if ($peer.PSObject.Properties.Name -contains $field) {
                        $guid = [string]$peer.$field
                        if ($guid -and $guid.Contains('-') -and $guid.Length -eq 36) {
                            if ($script:EnableApiLogging) { Write-ApiLog ("Found GUID in peers field '{0}': {1}" -f $field, $guid) }
                            return $guid
                        }
                    }
                }
                
                # Log the peer object to help diagnose
                if ($script:EnableApiLogging) {
                    try {
                        $peerJson = $peer | ConvertTo-Json -Depth 3 -Compress
                        Write-ApiLog ("Peer object fields: {0}" -f $peerJson)
                    } catch {}
                }
            }
        } catch {
            $errorDetails = Get-HttpErrorDetails $_.Exception
            if ($errorDetails -match '403' -or $errorDetails -match 'Forbidden') {
                $script:GuidResolveForbidden = $true
                if ($script:EnableApiLogging) { Write-ApiLog "Peers API returned 403 Forbidden - marking as unavailable" }
            } else {
                if ($script:EnableApiLogging) { Write-ApiLog ("Failed to query peers API: {0}" -f $errorDetails) }
            }
        }
    }
    
    # Fifth check: Just try using the ID as-is (maybe the server accepts it)
    if ($script:EnableApiLogging) { Write-ApiLog ("Could not resolve to GUID format, will try using ID as-is: {0}" -f $Id) }
    return $Id
}

# --- Device detail + state helpers ---
Function Get-DeviceDetails {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string]$DeviceId
    )
    try {
        $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
        $url = ($ServerUrl.TrimEnd('/')) + "/api/devices/" + [uri]::EscapeDataString($DeviceId)
        if ($script:EnableApiLogging) { Write-ApiLog ("Verify GET {0}" -f $url) }
        $obj = Invoke-RestMethod -Uri $url -Headers $headers -Method GET -ErrorAction Stop
        if ($script:EnableApiLogging) {
            try { Write-ApiLog ("Details: " + ($obj | ConvertTo-Json -Depth 6)) } catch {}
        }
        return $obj
    } catch {
        if ($script:EnableApiLogging) { Write-ApiLog ("Verify FAILED for id {0}: {1}" -f $DeviceId, (Get-HttpErrorDetails $_.Exception)) }
        # Fallback to peers endpoint (list API) to fetch a single record for this ID
        try {
            $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
            $peersUrl = ($ServerUrl.TrimEnd('/')) + "/api/peers?current=1&pageSize=1&id=" + [uri]::EscapeDataString($DeviceId)
            if ($script:EnableApiLogging) { Write-ApiLog ("Verify GET {0} (peers)" -f $peersUrl) }
            $resp = Invoke-RestMethod -Uri $peersUrl -Headers $headers -Method GET -ErrorAction Stop
            $obj2 = $resp
            if ($resp -and $resp.data -and $resp.data.Count -gt 0) { $obj2 = $resp.data[0] }
            if ($script:EnableApiLogging) {
                try { Write-ApiLog ("Details(peers): " + ($obj2 | ConvertTo-Json -Depth 6)) } catch {}
            }
            return $obj2
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Verify(peers) FAILED for id {0}: {1}" -f $DeviceId, (Get-HttpErrorDetails $_.Exception)) }
            return $null
        }
    }
}

Function Test-DeviceDisabledState {
    param([object]$Device)
    if ($null -eq $Device) { return $false }
    try {
        $propNames = @($Device.PSObject.Properties.Name)
        if ($propNames -contains 'disabled') { if ([bool]$Device.disabled) { return $true } }
        if ($propNames -contains 'enabled')  { if (-not [bool]$Device.enabled) { return $true } }
        if ($propNames -contains 'status') {
            $raw = $Device.status
            if ($raw -is [bool]) { if (-not [bool]$raw) { return $true } }
            elseif ($raw -is [int] -or $raw -is [long] -or $raw -is [double]) { if ([int]$raw -eq 0) { return $true } }
            elseif ($raw -is [string]) { if ($raw.ToLower().Contains('disabled') -or $raw -eq '0') { return $true } }
        }
    } catch {}
    return $false
}

# --- Disable devices using the /api/enable-peers endpoint (for bulk operations) ---
Function Disable-DevicesViaPeersEndpoint {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string[]]$DeviceGuids
    )
    
    if (-not $DeviceGuids -or $DeviceGuids.Count -eq 0) { return $false }
    
    try {
        $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json"; "Content-Type" = "application/json" }
        $baseUrl = $ServerUrl.TrimEnd('/')
        $url = "$baseUrl/api/enable-peers"
        
        $body = @{
            rows = @($DeviceGuids)
            disable = $true
        } | ConvertTo-Json
        
        if ($script:EnableApiLogging) {
            Write-ApiLog ("Disable via /api/enable-peers: {0}" -f $url)
            Write-ApiLog ("Body: {0}" -f $body)
        }
        
        $resp = Invoke-RestMethod -Uri $url -Method PUT -Headers $headers -Body $body -ErrorAction Stop
        if ($script:EnableApiLogging) { Write-ApiLog "Disable via enable-peers: OK" }
        return $true
    } catch {
        if ($script:EnableApiLogging) { Write-ApiLog ("Disable via enable-peers failed: {0}" -f (Get-HttpErrorDetails $_.Exception)) }
        return $false
    }
}

# --- Delete devices with proper GUID format and pre-disable ---
Function Delete-DevicesWithGuid {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string[]]$DeviceIds
    )

    if (-not $DeviceIds -or $DeviceIds.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select one or more devices first.", "No Selection", "OK", "Warning") | Out-Null
        return
    }
    if (-not $ServerUrl -or -not $ApiKey) {
        [System.Windows.Forms.MessageBox]::Show("Server URL and API Key are required.", "Missing Credentials", "OK", "Error") | Out-Null
        return
    }

    $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
    $baseUrl = $ServerUrl.TrimEnd('/')

    $success = @()
    $failed  = @()
    $guidsToDisable = @()

    $mainForm.UseWaitCursor = $true
    try {
        # Step 1: Resolve all IDs to GUIDs (or use ID as-is if resolution fails)
        $guidMap = @{}
        foreach ($id in $DeviceIds) {
            $guid = Get-DeviceGuid -ServerUrl $ServerUrl -ApiKey $ApiKey -Id $id
            if ($guid) {
                $guidMap[$id] = $guid
                $guidsToDisable += $guid
                if ($script:EnableApiLogging) { Write-ApiLog ("Mapped id '{0}' to guid '{1}'" -f $id, $guid) }
            } else {
                # This shouldn't happen since Get-DeviceGuid now returns the ID as fallback
                $failed += "${id}: Could not resolve ID"
                if ($script:EnableApiLogging) { Write-ApiLog ("Failed to resolve id {0}" -f $id) }
            }
        }

        # Step 2: Disable all devices first (recommended before deletion)
        if ($guidsToDisable.Count -gt 0) {
            if ($script:EnableApiLogging) { Write-ApiLog ("Disabling {0} devices before deletion" -f $guidsToDisable.Count) }
            Disable-DevicesViaPeersEndpoint -ServerUrl $ServerUrl -ApiKey $ApiKey -DeviceGuids $guidsToDisable | Out-Null
            Start-Sleep -Milliseconds 500
        }

        # Step 3: Delete each device using its GUID
        foreach ($id in $DeviceIds) {
            if (-not $guidMap.ContainsKey($id)) { continue }
            
            $guid = $guidMap[$id]
            $url = "$baseUrl/api/devices/$([uri]::EscapeDataString($guid))"
            
            try {
                if ($script:EnableApiLogging) { Write-ApiLog ("DELETE {0} (id={1}, guid={2})" -f $url, $id, $guid) }
                $resp = Invoke-RestMethod -Uri $url -Method DELETE -Headers $headers -ErrorAction Stop
                
                # Check for server-side error in response
                $respErr = $null
                try {
                    if ($null -ne $resp -and ($resp.PSObject.Properties.Name -contains 'error') -and $resp.error) {
                        $respErr = [string]$resp.error
                    }
                } catch {}
                
                if ($respErr) {
                    if ($script:EnableApiLogging) { Write-ApiLog ("Server error for id {0}: {1}" -f $id, $respErr) }
                    $failed += "${id}: $respErr"
                } else {
                    # Verify deletion by checking if device still exists
                    Start-Sleep -Milliseconds 200
                    try {
                        $verifyUrl = "$baseUrl/api/devices/$([uri]::EscapeDataString($guid))"
                        $checkResp = Invoke-RestMethod -Uri $verifyUrl -Method GET -Headers $headers -ErrorAction Stop
                        # If we get here, device still exists
                        if ($script:EnableApiLogging) { Write-ApiLog ("VERIFICATION FAILED: Device {0} still exists after deletion" -f $id) }
                        $failed += "${id}: Delete appeared to succeed but device still exists"
                    } catch {
                        # 404 or other error means device is gone - this is success
                        if ($script:EnableApiLogging) { Write-ApiLog ("VERIFIED: Device {0} successfully deleted" -f $id) }
                        $success += "${id}: Deleted and verified"
                    }
                }
            } catch {
                $details = Get-HttpErrorDetails $_.Exception
                if ($script:EnableApiLogging) { Write-ApiLog ("DELETE failed for id {0}: {1}" -f $id, $details) }
                $failed += "${id}: $details"
            }
        }
    } finally {
        $mainForm.UseWaitCursor = $false
    }

    # Auto-refresh the list
    if ($success.Count -gt 0) {
        if ($script:EnableApiLogging) { Write-ApiLog "Refreshing device list after deletion..." }
        try {
            Get-AllRustDeskClients -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Failed to refresh list: {0}" -f $_.Exception.Message) }
        }
    }
    
    # Show results
    $msg = ""
    if ($success.Count -gt 0) { $msg += "Successfully deleted and verified:`r`n - " + ($success -join "`r`n - ") + "`r`n`r`n" }
    if ($failed.Count  -gt 0) { $msg += "Failed:`r`n - "  + ($failed  -join "`r`n - ") }
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "No result." }
    
    $msgTitle = if ($failed.Count -gt 0) { "Delete Results (Some Failed)" } else { "Delete Successful" }
    $msgIcon = if ($failed.Count -gt 0) { "Warning" } else { "Information" }
    [System.Windows.Forms.MessageBox]::Show($msg, $msgTitle, "OK", $msgIcon) | Out-Null
}

# --- Disable devices by auto-detecting the working endpoint/field ---
Function Disable-DevicesAuto {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string[]]$DeviceIds
    )

    if (-not $DeviceIds -or $DeviceIds.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select one or more devices first.", "No Selection", "OK", "Warning") | Out-Null
        return
    }
    if (-not $ServerUrl -or -not $ApiKey) {
        [System.Windows.Forms.MessageBox]::Show("Server URL and API Key are required.", "Missing Credentials", "OK", "Error") | Out-Null
        return
    }

    $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
    $baseUrl = $ServerUrl.TrimEnd('/')

    $attempts = @(
        # Prefer the working POST endpoint for this server
        [PSCustomObject]@{ Method='POST';  Path='/api/devices/{id}/disable'; Body=$null;            ContentType=$null },
        # Fallback PATCH patterns (may not be supported)
        [PSCustomObject]@{ Method='PATCH'; Path='/api/devices/{id}'; Body='{ "disabled": true }';  ContentType='application/merge-patch+json' },
        [PSCustomObject]@{ Method='PATCH'; Path='/api/devices/{id}'; Body='{ "enabled": false }';  ContentType='application/merge-patch+json' },
        [PSCustomObject]@{ Method='PATCH'; Path='/api/devices/{id}'; Body='{ "status": 0 }';      ContentType='application/merge-patch+json' }
    )

    $success = @()
    $failed  = @()

    $mainForm.UseWaitCursor = $true
    try {
        foreach ($id in $DeviceIds) {
            $idCandidates = Get-CandidateIds -ServerUrl $ServerUrl -ApiKey $ApiKey -Id $id
            # Note: We don't warn about GuidResolveForbidden anymore since we can work without /api/peers
            $ok = $false
            $lastErr = $null
            foreach ($try in $attempts) {
                foreach ($cid in $idCandidates) {
                    $endpoint = $try.Path -replace '\{id\}', [uri]::EscapeDataString($cid)
                    $url = "$baseUrl$endpoint"
                    $irm = @{ Uri=$url; Method=$try.Method; Headers=$headers; ErrorAction='Stop' }
                    if ($try.Body) { $irm.Body = $try.Body }
                    if ($try.ContentType) { $irm.ContentType = $try.ContentType }
                    try {
                        if ($script:EnableApiLogging) {
                            Write-ApiLog ("Attempt: {0} {1} (cand={2})" -f $try.Method, $url, $cid)
                            if ($try.ContentType) { Write-ApiLog ("Content-Type: {0}" -f $try.ContentType) }
                            if ($try.Body) { Write-ApiLog ("Body: {0}" -f $try.Body) }
                        }
                        $resp = Invoke-RestMethod @irm
                        $respErr = $null
                        try {
                            if ($null -ne $resp -and ($resp.PSObject.Properties.Name -contains 'error') -and $resp.error) { $respErr = [string]$resp.error }
                        } catch {}
                        if ($respErr) { throw [System.Exception]::new($respErr) }
                        if ($script:EnableApiLogging) { Write-ApiLog ("200 OK using {0} {1} for id {2} (cand={3})" -f $try.Method, $try.Path, $id, $cid) }

                        # Trust 200 OK response without verification (verification requires permissions we may not have)
                        $success += "${id}: OK"
                        $ok = $true
                        break
                    } catch {
                        $lastErr = Get-HttpErrorDetails $_.Exception
                        if ($script:EnableApiLogging) { Write-ApiLog ("Failed attempt {0} {1} for id {2} (cand={3}): {4}" -f $try.Method, $try.Path, $id, $cid, $lastErr) }
                        continue
                    }
                }
                if ($ok) { break }
            }
            if (-not $ok) { $failed += "${id}: $lastErr" }
        }
    } finally {
        $mainForm.UseWaitCursor = $false
    }

    $msg = ""
    if ($success.Count -gt 0) { $msg += "Success:`r`n - " + ($success -join "`r`n - ") + "`r`n`r`n" }
    if ($failed.Count  -gt 0) { $msg += "Failed:`r`n - "  + ($failed  -join "`r`n - ") }
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "No result." }
    [System.Windows.Forms.MessageBox]::Show($msg, "Disable (Auto) Results", "OK", "Information") | Out-Null

    # Auto-refresh the list
    if ($success.Count -gt 0) {
        try {
            Get-AllRustDeskClients -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Failed to refresh list: {0}" -f $_.Exception.Message) }
        }
    }
}
    [PSCustomObject]@{
        Name = 'Enable Device (PATCH)'
        Method = 'PATCH'
        Path = '/api/devices/{id}'
        BodyTemplate = '{ "disabled": false }'
        ConfirmMessage = $null
    }

    # -- Disable/Enable via dedicated endpoints (alternative pattern) --
    [PSCustomObject]@{
        Name = 'Disable Device (POST endpoint)'
        Method = 'POST'
        Path = '/api/devices/{id}/disable'
        BodyTemplate = $null
        ConfirmMessage = 'Are you sure you want to DISABLE {count} device(s)?'
    }
    [PSCustomObject]@{
        Name = 'Enable Device (POST endpoint)'
        Method = 'POST'
        Path = '/api/devices/{id}/enable'
        BodyTemplate = $null
        ConfirmMessage = $null
    }

    # Delete Device - Uses improved deletion with GUID resolution
    # Note: This is handled by a special function, not the generic action handler
)

# --- Simple settings persistence (per-user) ---
$script:ConfigDir = Join-Path $env:APPDATA 'RustDeskOfflineClient'
$script:ConfigPath = Join-Path $script:ConfigDir 'config.json'

Function Get-Settings {
    try {
        if (Test-Path -LiteralPath $script:ConfigPath) {
            $cfg = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
            if ($cfg.Url)    { $urlTextBox.Text = [string]$cfg.Url }
            if ($cfg.ApiKey) { $apiKeyTextBox.Text = [string]$cfg.ApiKey }
        }
    } catch {
        # Ignore errors; run with defaults
    }
}

Function Set-Settings {
    try {
        if (-not (Test-Path -LiteralPath $script:ConfigDir)) {
            New-Item -ItemType Directory -Path $script:ConfigDir -Force | Out-Null
        }
        $cfg = [PSCustomObject]@{
            Url         = $urlTextBox.Text
            ApiKey      = $apiKeyTextBox.Text
            SavedAt     = (Get-Date).ToString('s')
        }
        $cfg | ConvertTo-Json | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
    } catch {
        # Swallow errors quietly
    }
}

# --- Logging helpers ---
$script:EnableApiLogging = $true
$script:GuidResolveForbidden = $false
$script:GuidResolveWarned   = $false
$script:DeviceStructureLogged = $false
$script:NameFieldLogged = $false
$script:SessionCookie = $null  # For address book access (actually a Bearer token from localStorage)
Function Write-ApiLog { param([string]$Message) try { Write-Host ("[{0}] {1}" -f (Get-Date).ToString('HH:mm:ss'), $Message) } catch {} }
Function Get-HttpErrorDetails {
    param([System.Exception]$Exception)
    $sb = New-Object System.Text.StringBuilder
    try {
        $resp = $Exception.Response
        if ($resp) {
            $statusCode = $null; $statusDesc = $null
            try { $statusCode = [int]$resp.StatusCode } catch {}
            try { $statusDesc = [string]$resp.StatusDescription } catch {}
            [void]$sb.AppendFormat('HTTP {0} {1}', $statusCode, $statusDesc)
            try {
                $stream = $resp.GetResponseStream()
                if ($stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $body = $reader.ReadToEnd()
                    if ($body) { [void]$sb.AppendLine(); [void]$sb.Append('Body: ' + $body) }
                }
            } catch {}
        } else {
            [void]$sb.Append($Exception.Message)
        }
    } catch {
        [void]$sb.Append($Exception.Message)
    }
    return $sb.ToString()
}

Function Invoke-RustDeskDeviceActions {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string]$Method,
        [string]$Path,
        [string]$BodyTemplate,
        [string[]]$DeviceIds
    )

    if (-not $DeviceIds -or $DeviceIds.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select one or more devices first.", "No Selection", "OK", "Warning") | Out-Null
        return
    }
    if (-not $ServerUrl -or -not $ApiKey) {
        [System.Windows.Forms.MessageBox]::Show("Server URL and API Key are required.", "Missing Credentials", "OK", "Error") | Out-Null
        return
    }

    $headers = @{ "Authorization" = "Bearer $ApiKey"; "Accept" = "application/json" }
    $baseUrl = $ServerUrl.TrimEnd('/')

    $success = @()
    $failed  = @()

    $mainForm.UseWaitCursor = $true
    try {
        foreach ($id in $DeviceIds) {
            $idCandidates = Get-CandidateIds -ServerUrl $ServerUrl -ApiKey $ApiKey -Id $id
            $didOk = $false
            foreach ($cid in $idCandidates) {
                $endpoint = $Path
                $url = "$baseUrl$($endpoint.Replace('{id}', [uri]::EscapeDataString($cid)))"
                $body = $null
                if ($BodyTemplate) { $body = $BodyTemplate.Replace('{id}', $cid) }

                try {
                    $irmParams = @{ Uri = $url; Method = $Method; Headers = $headers; ErrorAction = 'Stop' }
                    $ct = $null
                    if ($body) {
                        $irmParams.Body = $body
                        $ct = 'application/json'
                        if ($Method -ieq 'PATCH') { $ct = 'application/merge-patch+json' }
                        $irmParams.ContentType = $ct
                    }
                    if ($script:EnableApiLogging) {
                        Write-ApiLog ("Request: {0} {1} (cand={2})" -f $Method, $url, $cid)
                        if ($ct) { Write-ApiLog ("Content-Type: {0}" -f $ct) }
                        if ($body) { Write-ApiLog ("Body: {0}" -f $body) }
                    }
                    $resp = Invoke-RestMethod @irmParams
                    $respErr = $null
                    try {
                        if ($null -ne $resp) {
                            $json = $resp | ConvertTo-Json -Depth 8
                            if ($json) { Write-ApiLog ("Response body: " + $json) }
                            # Detect server-side error returned with 200
                            if ($resp.PSObject.Properties.Name -contains 'error' -and $resp.error) { $respErr = [string]$resp.error }
                        }
                    } catch {}
                    if ($respErr) {
                        if ($script:EnableApiLogging) { Write-ApiLog ("Server reported error for id {0} cand {1}: {2}" -f $id, $cid, $respErr) }
                        throw [System.Exception]::new($respErr)
                    }
                    if ($script:EnableApiLogging) { Write-ApiLog ("Response: OK for id {0} (cand={1})" -f $id, $cid) }
                    $success += "${id}: OK"
                    $didOk = $true
                    break
                } catch {
                    $details = Get-HttpErrorDetails $_.Exception
                    if ($script:EnableApiLogging) { Write-ApiLog ("ERROR for id {0} (cand={1}): {2}" -f $id, $cid, $details) }
                    continue
                }
            }
            if (-not $didOk) { $failed += "${id}: All candidates failed" }
        }
    } finally {
        $mainForm.UseWaitCursor = $false
    }

    $msg = ""
    if ($success.Count -gt 0) { $msg += "Success:`r`n - " + ($success -join "`r`n - ") + "`r`n`r`n" }
    if ($failed.Count  -gt 0) { $msg += "Failed:`r`n - "  + ($failed  -join "`r`n - ") }
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "No result." }
    [System.Windows.Forms.MessageBox]::Show($msg, "Action Results", "OK", "Information") | Out-Null

    # Auto-refresh the list to reflect updated device statuses if any succeeded
    if ($success.Count -gt 0) {
        try {
            Get-AllRustDeskClients -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Failed to refresh list: {0}" -f $_.Exception.Message) }
        }
    }
}

Function Get-SelectedDevices {
    $ids = @()
    $names = @()
    foreach ($it in $listView.SelectedItems) {
        $ids += $it.Text
        if ($it.SubItems.Count -ge 2) { $names += $it.SubItems[1].Text } else { $names += "" }
    }
    return [PSCustomObject]@{ Ids = $ids; Names = $names }
}
 
# Custom comparer to sort ListView by column, with special handling for dates
Add-Type -ReferencedAssemblies 'System.Windows.Forms' -TypeDefinition @"
using System;
using System.Collections;

public class ListViewItemComparer : IComparer
{
    public int Column { get; set; }
    public System.Windows.Forms.SortOrder Order { get; set; }

    public ListViewItemComparer(int column, System.Windows.Forms.SortOrder order)
    {
        Column = column;
        Order = order;
    }

    public int Compare(object x, object y)
    {
        var itemX = (System.Windows.Forms.ListViewItem)x;
        var itemY = (System.Windows.Forms.ListViewItem)y;

        string a = itemX.SubItems[Column].Text ?? string.Empty;
        string b = itemY.SubItems[Column].Text ?? string.Empty;

        // Column index 4 corresponds to "Last Online" in this script (after adding Status column)
        if (Column == 4)
        {
            DateTime dx, dy;
            bool px = DateTime.TryParse(a, out dx);
            bool py = DateTime.TryParse(b, out dy);
            if (px && py)
            {
                int cmp = DateTime.Compare(dx, dy);
                return Order == System.Windows.Forms.SortOrder.Ascending ? cmp : -cmp;
            }
            if (px && !py) return Order == System.Windows.Forms.SortOrder.Ascending ? -1 : 1; // dates before N/A
            if (!px && py) return Order == System.Windows.Forms.SortOrder.Ascending ? 1 : -1;
            // both non-dates, fall through to string compare
        }

        int result = string.Compare(a, b, StringComparison.CurrentCultureIgnoreCase);
        return Order == System.Windows.Forms.SortOrder.Ascending ? result : -result;
    }
}
"@

# --- Function to Fetch and Display Clients ---
# --- Address Book Functions ---
Function Get-AddressBooks {
    param(
        [string]$ServerUrl,
        [string]$ApiKey
    )
    
    $baseUrl = $ServerUrl.TrimEnd('/')
    
    # Address books use Bearer token from localStorage (not API tokens or cookies)
    if ($script:SessionCookie) {
        $headers = @{ 
            "Authorization" = "Bearer $($script:SessionCookie)"
            "Accept" = "application/json" 
        }
        
        # Fetch shared address books only
        try {
            $url = "$baseUrl/api/ab/shared/profiles?current=1&pageSize=100"
            if ($script:EnableApiLogging) { Write-ApiLog ("Fetching shared address books: {0}" -f $url) }
            
            $response = Invoke-RestMethod -Uri $url -Method POST -Headers $headers -ErrorAction Stop
            
            if ($response -and $response.data) {
                # Mark each address book as Shared type
                foreach ($ab in $response.data) {
                    $ab | Add-Member -NotePropertyName "ab_type" -NotePropertyValue "Shared" -Force
                }
                
                if ($script:EnableApiLogging) { 
                    Write-ApiLog ("Found {0} shared address book(s)" -f $response.data.Count)
                    try {
                        $json = $response.data | ConvertTo-Json -Depth 2 -Compress
                        Write-ApiLog ("Address books: {0}" -f $json)
                    } catch {}
                }
                
                # Return the response object directly (has 'data' and 'total' fields)
                return $response
            }
        } catch {
            $details = Get-HttpErrorDetails $_.Exception
            if ($script:EnableApiLogging) { Write-ApiLog ("Failed to fetch shared address books: {0}" -f $details) }
        }
        
        if ($script:EnableApiLogging) { Write-ApiLog "No address books found" }
    }
    
    # Show instructions for getting session cookie
    $msg = @"
Address Book API requires browser session authentication (API tokens don't work for this yet).

To access address books, follow these steps:

1. Open your RustDesk web console in Chrome/Edge:
   $ServerUrl

2. Login to the console

3. Press F12 to open Developer Tools

4. Go to the 'Application' or 'Storage' tab

5. Under 'Cookies', find your server URL

6. Copy the entire cookie string (looks like: "session=abc123; path=/")

7. Click 'Set Session Cookie' button below and paste it

Note: The session cookie expires when you log out, so you'll need to refresh it periodically.
"@
    
    [System.Windows.Forms.MessageBox]::Show($msg, "Session Cookie Required", "OK", "Information") | Out-Null
    return $null
}

Function Get-AddressBookPeers {
    param(
        [string]$ServerUrl,
        [string]$ApiKey,
        [string]$AddressBookId
    )
    
    if (-not $script:SessionCookie) {
        [System.Windows.Forms.MessageBox]::Show("Please set your access token first by clicking 'Set Session Cookie' button.", "Token Required", "OK", "Warning") | Out-Null
        return $null
    }
    
    try {
        # Use Bearer token authentication (same as Get-AddressBooks)
        $headers = @{ 
            "Authorization" = "Bearer $($script:SessionCookie)"
            "Accept" = "application/json" 
        }
        
        $baseUrl = $ServerUrl.TrimEnd('/')
        $url = "$baseUrl/api/ab/peers?current=1&pageSize=100&ab=$([uri]::EscapeDataString($AddressBookId))"
        
        if ($script:EnableApiLogging) { 
            Write-ApiLog ("Fetching peers from address book {0}: {1}" -f $AddressBookId, $url) 
            Write-ApiLog ("Using Bearer token: {0}..." -f $script:SessionCookie.Substring(0, [Math]::Min(10, $script:SessionCookie.Length)))
        }
        
        $response = Invoke-RestMethod -Uri $url -Method GET -Headers $headers -ErrorAction Stop
        
        if ($script:EnableApiLogging) {
            try {
                $json = $response | ConvertTo-Json -Depth 2 -Compress
                Write-ApiLog ("Address book peers response: {0}" -f $json)
            } catch {}
        }
        
        return $response
    } catch {
        $details = Get-HttpErrorDetails $_.Exception
        if ($script:EnableApiLogging) { Write-ApiLog ("Failed to fetch address book peers: {0}" -f $details) }
        [System.Windows.Forms.MessageBox]::Show("Failed to fetch peers from address book.`n`nYour session may have expired. Please update your session cookie.`n`n$details", "API Error", "OK", "Error") | Out-Null
        return $null
    }
}

Function Get-AllRustDeskClients {
    param(
        [string]$ServerUrl,
        [string]$ApiKey
    )

    # Clear previous results
    $listView.Items.Clear()
    $mainForm.Update()
    $mainForm.UseWaitCursor = $true

    # Validate inputs
    if (-not $ServerUrl -or -not $ApiKey) {
        [System.Windows.Forms.MessageBox]::Show("Please fill in Server URL and API Key.", "Input Error", "OK", "Error")
        $mainForm.UseWaitCursor = $false
        return
    }
    
    # Ensure URL has protocol
    if (-not $ServerUrl.StartsWith('http://') -and -not $ServerUrl.StartsWith('https://')) {
        $ServerUrl = "https://$ServerUrl"
        if ($script:EnableApiLogging) { Write-ApiLog ("Added https:// to URL: {0}" -f $ServerUrl) }
    }

    $headers = @{
        "Authorization" = "Bearer $ApiKey"
    }

    $allDevices = @()
    $currentPage = 1
    $pageSize = 100 # Fetch 100 devices per page

    # Loop through paginated results
    while ($true) {
        $apiUrl = "$($ServerUrl.TrimEnd('/'))/api/devices?current=$currentPage&pageSize=$pageSize"
        try {
            $response = Invoke-RestMethod -Uri $apiUrl -Method Get -Headers $headers -ErrorAction Stop
            if ($response.data) {
                $allDevices += $response.data
                if ($response.data.Count -lt $pageSize) {
                    break # Last page
                }
                $currentPage++
            } else {
                break # No more data
            }
        } catch {
            $errorDetails = Get-HttpErrorDetails $_.Exception
            $mainForm.UseWaitCursor = $false
            [System.Windows.Forms.MessageBox]::Show("Failed to fetch data from API. Check Server URL and API Key.`n`nURL Called: $apiUrl`n`nError: $errorDetails`n`nTroubleshooting:`n- Ensure Server URL includes https://`n- Verify API key has 'Read' permissions`n- Check API key is not expired", "API Error", "OK", "Error")
            return
        }
    }

    # Fetch address book associations and tags
    $addressBookMap = @{}
    if ($script:SessionCookie) {
        try {
            if ($script:EnableApiLogging) { Write-ApiLog "Fetching address book associations..." }
            $abHeaders = @{ "Authorization" = "Bearer $($script:SessionCookie)"; "Accept" = "application/json" }
            $abUrl = "$($ServerUrl.TrimEnd('/'))/api/ab/shared/profiles?current=1&pageSize=100"
            $abResponse = Invoke-RestMethod -Uri $abUrl -Method POST -Headers $abHeaders -ErrorAction Stop
            
            if ($abResponse.data) {
                foreach ($ab in $abResponse.data) {
                    $abName = if ($ab.name) { $ab.name } else { "Unknown" }
                    $abId = if ($ab.guid) { $ab.guid } else { continue }
                    
                    # Fetch peers for this address book
                    try {
                        $peersUrl = "$($ServerUrl.TrimEnd('/'))/api/ab/peers?current=1&pageSize=1000&ab=$([uri]::EscapeDataString($abId))"
                        $peersResp = Invoke-RestMethod -Uri $peersUrl -Method GET -Headers $abHeaders -ErrorAction Stop
                        
                        if ($peersResp.data) {
                            foreach ($peer in $peersResp.data) {
                                if ($peer.guid) {
                                    $peerGuid = [string]$peer.guid
                                    if (-not $addressBookMap.ContainsKey($peerGuid)) {
                                        $addressBookMap[$peerGuid] = @{ AddressBooks = @(); Tags = @() }
                                    }
                                    $addressBookMap[$peerGuid].AddressBooks += $abName
                                    
                                    # Extract tags from peer
                                    if ($peer.tags) {
                                        if ($peer.tags -is [array]) {
                                            $addressBookMap[$peerGuid].Tags += $peer.tags
                                        } else {
                                            $addressBookMap[$peerGuid].Tags += [string]$peer.tags
                                        }
                                    }
                                }
                            }
                        }
                    } catch {
                        if ($script:EnableApiLogging) { Write-ApiLog ("Failed to fetch peers for address book {0}" -f $abName) }
                    }
                }
                if ($script:EnableApiLogging) { Write-ApiLog ("Mapped {0} devices to address books" -f $addressBookMap.Count) }
            }
        } catch {
            if ($script:EnableApiLogging) { Write-ApiLog ("Failed to fetch address book associations: {0}" -f $_.Exception.Message) }
        }
    }
    
    # Log first device structure for debugging (only once)
    if ($script:EnableApiLogging -and $allDevices.Count -gt 0 -and -not $script:DeviceStructureLogged) {
        try {
            $sampleDevice = $allDevices[0]
            $deviceJson = $sampleDevice | ConvertTo-Json -Depth 2 -Compress
            Write-ApiLog ("Sample device structure: {0}" -f $deviceJson)
            $script:DeviceStructureLogged = $true
        } catch {}
    }

    foreach ($device in $allDevices) {
        $lastOnlineString = "N/A"
        if ($device.last_online) {
            try {
                $lastOnlineDate = [datetime]::Parse($device.last_online, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)
                $lastOnlineString = $lastOnlineDate.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
            } catch {
                $lastOnlineString = "Invalid Date Format"
            }
        }

        # Include all devices (no filtering)
        if ($true) {
            # Try to get GUID first (preferred for DELETE operations), fallback to id
            $idString = $null
            if ($device.PSObject.Properties.Name -contains 'guid' -and -not [string]::IsNullOrEmpty($device.guid)) {
                $idString = [string]$device.guid
            } elseif ($device.PSObject.Properties.Name -contains 'id' -and -not [string]::IsNullOrEmpty($device.id)) {
                $idString = [string]$device.id
            } else {
                $idString = "(no id)"
            }

            # Resolve Device Name from common fields in RustDesk API responses
            $deviceName = $null
            
            # First check if there's an 'info' object with nested fields
            if ($device.PSObject.Properties.Name -contains 'info' -and $null -ne $device.info) {
                $info = $device.info
                $infoNameFields = @('device_name', 'username', 'hostname', 'name', 'cpu', 'os')
                foreach ($key in $infoNameFields) {
                    if ($info.PSObject.Properties.Name -contains $key) {
                        $val = [string]$info.$key
                        if (-not [string]::IsNullOrWhiteSpace($val)) { 
                            $deviceName = $val
                            if ($script:EnableApiLogging -and -not $script:NameFieldLogged) {
                                Write-ApiLog ("Using field 'info.{0}' for device name: {1}" -f $key, $val)
                                $script:NameFieldLogged = $true
                            }
                            break 
                        }
                    }
                }
            }
            
            # If not found in info object, try top-level fields
            if ([string]::IsNullOrWhiteSpace($deviceName)) {
                $nameFields = @('username', 'device_name', 'name', 'hostname', 'deviceName', 'alias', 'remark', 'note', 'cpu', 'os')
                foreach ($key in $nameFields) {
                    if ($device.PSObject.Properties.Name -contains $key) {
                        $val = [string]$device.$key
                        if (-not [string]::IsNullOrWhiteSpace($val)) { 
                            $deviceName = $val
                            if ($script:EnableApiLogging -and -not $script:NameFieldLogged) {
                                Write-ApiLog ("Using field '{0}' for device name: {1}" -f $key, $val)
                                $script:NameFieldLogged = $true
                            }
                            break 
                        }
                    }
                }
            }
            
            if ([string]::IsNullOrWhiteSpace($deviceName)) { 
                # If still no name, try to use the GUID or ID as fallback
                $deviceName = if ($idString -ne "(no id)") { $idString } else { 'N/A' }
            }

            # Resolve User Name from common fields
            $userName = $null
            
            # First check info object
            if ($device.PSObject.Properties.Name -contains 'info' -and $null -ne $device.info) {
                $info = $device.info
                foreach ($key in @('username', 'user', 'owner', 'user_name')) {
                    if ($info.PSObject.Properties.Name -contains $key) {
                        $val = [string]$info.$key
                        if (-not [string]::IsNullOrWhiteSpace($val)) { $userName = $val; break }
                    }
                }
            }
            
            # If not found, check top-level fields
            if ([string]::IsNullOrWhiteSpace($userName)) {
                foreach ($key in @('user_name', 'user', 'owner', 'username')) {
                    if ($device.PSObject.Properties.Name -contains $key) {
                        $val = [string]$device.$key
                        if (-not [string]::IsNullOrWhiteSpace($val)) { $userName = $val; break }
                    }
                }
            }
            
            if ([string]::IsNullOrWhiteSpace($userName)) { $userName = 'N/A' }
            
            # Get address book and tags info
            $deviceTags = ""
            $addressBooks = ""
            if ($addressBookMap.ContainsKey($idString)) {
                $abInfo = $addressBookMap[$idString]
                if ($abInfo.Tags.Count -gt 0) {
                    $deviceTags = ($abInfo.Tags | Select-Object -Unique) -join ", "
                }
                if ($abInfo.AddressBooks.Count -gt 0) {
                    $addressBooks = ($abInfo.AddressBooks | Select-Object -Unique) -join ", "
                }
            }
            
            # Determine online status
            $isOnline = $false
            if ($device.PSObject.Properties.Name -contains 'is_online') {
                $isOnline = [bool]$device.is_online
            }
            $onlineStatus = if ($isOnline) { "Online" } else { "Offline" }

            # Determine device status (Enabled/Disabled/Unknown)
            $statusString = 'Unknown'
            $propNames = @($device.PSObject.Properties.Name)
            if ($propNames -contains 'disabled') {
                try {
                    if ([bool]$device.disabled) { $statusString = 'Disabled' } else { $statusString = 'Enabled' }
                } catch {}
            } elseif ($propNames -contains 'enabled') {
                try {
                    if ([bool]$device.enabled) { $statusString = 'Enabled' } else { $statusString = 'Disabled' }
                } catch {}
            } elseif ($propNames -contains 'status') {
                # Map numeric/boolean status to friendly text when possible
                try {
                    $raw = $device.status
                    if ($null -ne $raw -and ($raw -is [bool])) {
                        if ($raw) { $statusString = 'Enabled' } else { $statusString = 'Disabled' }
                    } elseif ($null -ne $raw -and ($raw -is [int] -or $raw -is [long] -or $raw -is [double])) {
                        if ([int]$raw -eq 1) { $statusString = 'Enabled' }
                        elseif ([int]$raw -eq 0) { $statusString = 'Disabled' }
                        else { $statusString = [string]$raw }
                    } else {
                        $statusString = [string]$raw
                    }
                } catch { $statusString = 'Unknown' }
            }

            # Treat unresolved/unknown values as Disabled per user preference
            if ([string]::IsNullOrWhiteSpace($statusString) -or $statusString -eq 'Unknown') {
                $statusString = 'Disabled'
            }

            $item = New-Object System.Windows.Forms.ListViewItem($idString)
            $item.SubItems.Add($deviceName)
            $item.SubItems.Add($userName)
            $item.SubItems.Add($deviceTags)
            $item.SubItems.Add($onlineStatus)
            $item.SubItems.Add($statusString)
            $item.SubItems.Add($addressBooks)
            $item.SubItems.Add($lastOnlineString)
            $listView.Items.Add($item) | Out-Null
        }
    }
    
    # Cache all items for search functionality
    $script:AllDevicesCache = @()
    foreach ($item in $listView.Items) {
        $script:AllDevicesCache += $item
    }
    
    $mainForm.UseWaitCursor = $false
    
    if ($listView.Items.Count -eq 0) {
         [System.Windows.Forms.MessageBox]::Show("No clients found.", "Information", "OK", "Information")
    } else {
        [System.Windows.Forms.MessageBox]::Show("Loaded $($listView.Items.Count) device(s).", "Success", "OK", "Information") | Out-Null
    }
}

# --- GUI SETUP ---
$mainForm = New-Object System.Windows.Forms.Form
$mainForm.Text = "RustDesk Client Manager"
$mainForm.Size = New-Object System.Drawing.Size(800, 600)
$mainForm.StartPosition = "CenterScreen"

# --- Server URL ---
$urlLabel = New-Object System.Windows.Forms.Label
$urlLabel.Location = New-Object System.Drawing.Point(10, 20)
$urlLabel.Size = New-Object System.Drawing.Size(100, 20)
$urlLabel.Text = "Server URL:"
$mainForm.Controls.Add($urlLabel)

$urlTextBox = New-Object System.Windows.Forms.TextBox
$urlTextBox.Location = New-Object System.Drawing.Point(120, 20)
$urlTextBox.Size = New-Object System.Drawing.Size(450, 20)
$urlTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$mainForm.Controls.Add($urlTextBox)

# --- API Key ---
$apiKeyLabel = New-Object System.Windows.Forms.Label
$apiKeyLabel.Location = New-Object System.Drawing.Point(10, 50)
$apiKeyLabel.Size = New-Object System.Drawing.Size(100, 20)
$apiKeyLabel.Text = "API Key:"
$mainForm.Controls.Add($apiKeyLabel)

$apiKeyTextBox = New-Object System.Windows.Forms.TextBox
$apiKeyTextBox.Location = New-Object System.Drawing.Point(120, 50)
$apiKeyTextBox.Size = New-Object System.Drawing.Size(450, 20)
$apiKeyTextBox.PasswordChar = '*'
$apiKeyTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$mainForm.Controls.Add($apiKeyTextBox)

# --- Search Box ---
$searchLabel = New-Object System.Windows.Forms.Label
$searchLabel.Location = New-Object System.Drawing.Point(10, 80)
$searchLabel.Size = New-Object System.Drawing.Size(100, 20)
$searchLabel.Text = "Search:"
$mainForm.Controls.Add($searchLabel)

$searchTextBox = New-Object System.Windows.Forms.TextBox
$searchTextBox.Location = New-Object System.Drawing.Point(120, 80)
$searchTextBox.Size = New-Object System.Drawing.Size(300, 20)
$searchTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
$mainForm.Controls.Add($searchTextBox)

$searchButton = New-Object System.Windows.Forms.Button
$searchButton.Location = New-Object System.Drawing.Point(430, 78)
$searchButton.Size = New-Object System.Drawing.Size(80, 24)
$searchButton.Text = "Search"
$searchButton.Add_Click({
    if ([string]::IsNullOrWhiteSpace($searchTextBox.Text)) {
        # If search is empty, show all items
        foreach ($item in $listView.Items) {
            $item.Remove()
        }
        if ($script:AllDevicesCache) {
            foreach ($item in $script:AllDevicesCache) {
                $listView.Items.Add($item) | Out-Null
            }
        }
        return
    }
    
    $searchTerm = $searchTextBox.Text.ToLower()
    $listView.Items.Clear()
    
    # Search through cached items
    if ($script:AllDevicesCache) {
        foreach ($item in $script:AllDevicesCache) {
            $match = $false
            # Search in all columns
            if ($item.Text.ToLower().Contains($searchTerm)) { $match = $true }
            foreach ($subItem in $item.SubItems) {
                if ($subItem.Text.ToLower().Contains($searchTerm)) {
                    $match = $true
                    break
                }
            }
            if ($match) {
                $listView.Items.Add($item) | Out-Null
            }
        }
    }
})
$mainForm.Controls.Add($searchButton)

$clearSearchButton = New-Object System.Windows.Forms.Button
$clearSearchButton.Location = New-Object System.Drawing.Point(520, 78)
$clearSearchButton.Size = New-Object System.Drawing.Size(50, 24)
$clearSearchButton.Text = "Clear"
$clearSearchButton.Add_Click({
    $searchTextBox.Text = ""
    # Restore all items
    $listView.Items.Clear()
    if ($script:AllDevicesCache) {
        foreach ($item in $script:AllDevicesCache) {
            $listView.Items.Add($item) | Out-Null
        }
    }
})
$mainForm.Controls.Add($clearSearchButton)

# --- Address Book Selection ---
$abLabel = New-Object System.Windows.Forms.Label
$abLabel.Location = New-Object System.Drawing.Point(10, 110)
$abLabel.Size = New-Object System.Drawing.Size(100, 20)
$abLabel.Text = "Address Book:"
$mainForm.Controls.Add($abLabel)

$abComboBox = New-Object System.Windows.Forms.ComboBox
$abComboBox.Location = New-Object System.Drawing.Point(120, 110)
$abComboBox.Size = New-Object System.Drawing.Size(180, 20)
$abComboBox.DropDownStyle = 'DropDownList'
$abComboBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
$mainForm.Controls.Add($abComboBox)

# --- Set Session Cookie Button ---
$setSessionButton = New-Object System.Windows.Forms.Button
$setSessionButton.Location = New-Object System.Drawing.Point(310, 108)
$setSessionButton.Size = New-Object System.Drawing.Size(110, 24)
$setSessionButton.Text = "Set Session Cookie"
$setSessionButton.Add_Click({
    $cookieForm = New-Object System.Windows.Forms.Form
    $cookieForm.Text = "Set Session Cookie"
    $cookieForm.Size = New-Object System.Drawing.Size(600, 250)
    $cookieForm.StartPosition = "CenterParent"
    
    $instructLabel = New-Object System.Windows.Forms.Label
    $instructLabel.Location = New-Object System.Drawing.Point(10, 10)
    $instructLabel.Size = New-Object System.Drawing.Size(570, 60)
    $instructLabel.Text = @"
To access address books:
1. Open RustDesk web console and login
2. Press F12 → Application tab → Storage → Local Storage
3. Find 'access_token' and copy its VALUE (e.g., 'HW6RTaITR4mizG1E1OvDLw==')
4. Paste the token value below:
"@
    $cookieForm.Controls.Add($instructLabel)
    
    $cookieLabel = New-Object System.Windows.Forms.Label
    $cookieLabel.Location = New-Object System.Drawing.Point(10, 75)
    $cookieLabel.Size = New-Object System.Drawing.Size(100, 20)
    $cookieLabel.Text = "Access Token:"
    $cookieForm.Controls.Add($cookieLabel)
    
    $cookieTextBox = New-Object System.Windows.Forms.TextBox
    $cookieTextBox.Location = New-Object System.Drawing.Point(10, 100)
    $cookieTextBox.Size = New-Object System.Drawing.Size(560, 60)
    $cookieTextBox.Multiline = $true
    if ($script:SessionCookie) { $cookieTextBox.Text = $script:SessionCookie }
    $cookieForm.Controls.Add($cookieTextBox)
    
    $saveButton = New-Object System.Windows.Forms.Button
    $saveButton.Location = New-Object System.Drawing.Point(200, 170)
    $saveButton.Size = New-Object System.Drawing.Size(100, 30)
    $saveButton.Text = "Save"
    $saveButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cookieForm.Controls.Add($saveButton)
    
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Location = New-Object System.Drawing.Point(310, 170)
    $cancelButton.Size = New-Object System.Drawing.Size(100, 30)
    $cancelButton.Text = "Cancel"
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cookieForm.Controls.Add($cancelButton)
    
    $cookieForm.AcceptButton = $saveButton
    $cookieForm.CancelButton = $cancelButton
    
    $result = $cookieForm.ShowDialog()
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:SessionCookie = $cookieTextBox.Text.Trim()
        if ($script:SessionCookie) {
            [System.Windows.Forms.MessageBox]::Show("Session cookie saved! You can now load address books.", "Success", "OK", "Information") | Out-Null
        }
    }
})
$mainForm.Controls.Add($setSessionButton)

# --- Load Address Books Button ---
$loadAbButton = New-Object System.Windows.Forms.Button
$loadAbButton.Location = New-Object System.Drawing.Point(430, 108)
$loadAbButton.Size = New-Object System.Drawing.Size(140, 24)
$loadAbButton.Text = "Load Address Books"
$loadAbButton.Add_Click({
    $abComboBox.Items.Clear()
    $abComboBox.Tag = $null
    $addressBooks = Get-AddressBooks -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text
    if ($addressBooks) {
        # Store the full address book objects
        $script:AddressBookData = @()
        
        # Handle different response formats from /api/ab/shared/profiles
        # The response structure is: {"total":1,"data":[{address book objects}]}
        $books = $null
        if ($addressBooks.PSObject.Properties.Name -contains 'data' -and $addressBooks.data) {
            # Response has a 'data' field containing the array of address books
            $books = $addressBooks.data
            if ($script:EnableApiLogging) { Write-ApiLog ("Extracted {0} address book(s) from 'data' field" -f $books.Count) }
        } elseif ($addressBooks -is [array]) {
            $books = $addressBooks
        } elseif ($addressBooks.PSObject.Properties.Name -contains 'rows') {
            $books = $addressBooks.rows
        } else {
            $books = @($addressBooks)
        }
        
        if ($books -and $books.Count -gt 0) {
            foreach ($ab in $books) {
                $script:AddressBookData += $ab
                
                if ($script:EnableApiLogging) {
                    try {
                        $abJson = $ab | ConvertTo-Json -Depth 1 -Compress
                        Write-ApiLog ("Processing address book: {0}" -f $abJson)
                    } catch {}
                }
                
                # Get the type
                $abType = "Unknown"
                if ($ab.PSObject.Properties.Name -contains 'ab_type' -and $ab.ab_type) {
                    $abType = [string]$ab.ab_type
                }
                
                # Try to get a display name
                $displayName = $null
                $nameFields = @('name', 'ab_name', 'title', 'label')
                foreach ($field in $nameFields) {
                    if ($ab.PSObject.Properties.Name -contains $field) {
                        $val = $ab.$field
                        if ($null -ne $val -and -not [string]::IsNullOrWhiteSpace([string]$val)) {
                            $displayName = [string]$val
                            if ($script:EnableApiLogging) { Write-ApiLog ("Found name in field '{0}': {1}" -f $field, $displayName) }
                            break
                        }
                    }
                }
                
                if (-not $displayName) {
                    # Try to use ID as name
                    foreach ($field in @('id', 'guid', 'ab_id')) {
                        if ($ab.PSObject.Properties.Name -contains $field) {
                            $val = $ab.$field
                            if ($null -ne $val -and -not [string]::IsNullOrWhiteSpace([string]$val)) {
                                $displayName = [string]$val
                                if ($script:EnableApiLogging) { Write-ApiLog ("Using ID field '{0}': {1}" -f $field, $displayName) }
                                break
                            }
                        }
                    }
                }
                
                if (-not $displayName) { 
                    $displayName = "Address Book $($script:AddressBookData.Count)" 
                    if ($script:EnableApiLogging) { Write-ApiLog "No name found, using default" }
                }
                
                # Add type indicator
                $fullDisplayName = "[$abType] $displayName"
                
                if ($script:EnableApiLogging) { Write-ApiLog ("Adding to dropdown: {0}" -f $fullDisplayName) }
                
                [void]$abComboBox.Items.Add($fullDisplayName)
            }
            if ($abComboBox.Items.Count -gt 0) { $abComboBox.SelectedIndex = 0 }
            [System.Windows.Forms.MessageBox]::Show("Loaded $($abComboBox.Items.Count) address book(s).", "Success", "OK", "Information") | Out-Null
        } else {
            [System.Windows.Forms.MessageBox]::Show("No address books found.", "Information", "OK", "Information") | Out-Null
        }
    }
})
$mainForm.Controls.Add($loadAbButton)

# --- Fetch Address Book Peers Button ---
$fetchAbPeersButton = New-Object System.Windows.Forms.Button
$fetchAbPeersButton.Location = New-Object System.Drawing.Point(580, 108)
$fetchAbPeersButton.Size = New-Object System.Drawing.Size(180, 24)
$fetchAbPeersButton.Text = "Fetch AB Peers"
$fetchAbPeersButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$fetchAbPeersButton.Add_Click({
    if ($abComboBox.SelectedIndex -lt 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select an address book first.", "No Selection", "OK", "Warning") | Out-Null
        return
    }
    
    $selectedAb = $script:AddressBookData[$abComboBox.SelectedIndex]
    $abId = $null
    foreach ($field in @('id', 'guid', 'address_book_id', 'ab_id')) {
        if ($selectedAb.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace($selectedAb.$field)) {
            $abId = [string]$selectedAb.$field
            break
        }
    }
    
    if (-not $abId) {
        [System.Windows.Forms.MessageBox]::Show("Could not determine address book ID.", "Error", "OK", "Error") | Out-Null
        return
    }
    
    $listView.Items.Clear()
    $mainForm.UseWaitCursor = $true
    
    try {
        $peers = Get-AddressBookPeers -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text -AddressBookId $abId
        
        if ($peers) {
            $peerList = $null
            if ($peers -is [array]) {
                $peerList = $peers
            } elseif ($peers.PSObject.Properties.Name -contains 'data') {
                $peerList = $peers.data
            } elseif ($peers.PSObject.Properties.Name -contains 'peers') {
                $peerList = $peers.peers
            } else {
                $peerList = @($peers)
            }
            
            # Fetch all devices to cross-reference for last online dates
            $deviceMap = @{}
            try {
                if ($script:EnableApiLogging) { Write-ApiLog "Fetching device list for cross-reference..." }
                $headers = @{ "Authorization" = "Bearer $($apiKeyTextBox.Text)" }
                $devicesUrl = "$($urlTextBox.Text.TrimEnd('/'))/api/devices?current=1&pageSize=1000"
                $devicesResp = Invoke-RestMethod -Uri $devicesUrl -Headers $headers -Method GET -ErrorAction Stop
                if ($devicesResp.data) {
                    foreach ($dev in $devicesResp.data) {
                        if ($dev.guid) {
                            $deviceMap[$dev.guid] = $dev
                        }
                    }
                    if ($script:EnableApiLogging) { Write-ApiLog ("Loaded {0} devices for cross-reference" -f $deviceMap.Count) }
                }
            } catch {
                if ($script:EnableApiLogging) { Write-ApiLog ("Failed to fetch devices for cross-reference: {0}" -f $_.Exception.Message) }
            }
            
            foreach ($peer in $peerList) {
                # Extract ID/GUID
                $peerId = $null
                foreach ($field in @('guid', 'id', 'peer_id')) {
                    if ($peer.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace($peer.$field)) {
                        $peerId = [string]$peer.$field
                        break
                    }
                }
                if (-not $peerId) { $peerId = "(no id)" }
                
                # Extract name from peer
                $peerName = $null
                foreach ($field in @('username', 'name', 'hostname', 'alias', 'note')) {
                    if ($peer.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace($peer.$field)) {
                        $peerName = [string]$peer.$field
                        break
                    }
                }
                if (-not $peerName) { $peerName = $peerId }
                
                # Extract tags from peer
                $tags = ""
                if ($peer.PSObject.Properties.Name -contains 'tags' -and $peer.tags) {
                    if ($peer.tags -is [array]) {
                        $tags = ($peer.tags -join ", ")
                    } else {
                        $tags = [string]$peer.tags
                    }
                }
                
                # Extract user from peer
                $peerUser = $null
                foreach ($field in @('user', 'owner', 'user_name')) {
                    if ($peer.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace($peer.$field)) {
                        $peerUser = [string]$peer.$field
                        break
                    }
                }
                if (-not $peerUser) { $peerUser = "N/A" }
                
                # Try to get device info from cross-reference
                $status = "Address Book"
                $lastOnline = "N/A"
                
                if ($deviceMap.ContainsKey($peerId)) {
                    $device = $deviceMap[$peerId]
                    
                    # Get last online from device
                    if ($device.last_online) {
                        try {
                            $lastOnlineDate = [datetime]::Parse($device.last_online, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)
                            $lastOnline = $lastOnlineDate.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
                        } catch {
                            $lastOnline = "Invalid Date"
                        }
                    }
                    
                    # Get status from device
                    if ($device.PSObject.Properties.Name -contains 'is_online' -and $device.is_online) {
                        $status = "Online"
                    } elseif ($device.PSObject.Properties.Name -contains 'status') {
                        if ($device.status -eq 1) { $status = "Enabled" } else { $status = "Disabled" }
                    }
                    
                    # Use device name if peer name is just the ID
                    if ($peerName -eq $peerId -and $device.PSObject.Properties.Name -contains 'info' -and $device.info.device_name) {
                        $peerName = $device.info.device_name
                    }
                }
                
                $item = New-Object System.Windows.Forms.ListViewItem($peerId)
                $item.SubItems.Add($peerName)
                $item.SubItems.Add($peerUser)
                $item.SubItems.Add($tags)  # Tags in separate column
                $item.SubItems.Add($status)
                $item.SubItems.Add($lastOnline)
                $listView.Items.Add($item) | Out-Null
            }
        }
        
        if ($listView.Items.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("No peers found in this address book.", "Information", "OK", "Information") | Out-Null
        }
    } finally {
        $mainForm.UseWaitCursor = $false
    }
})
$mainForm.Controls.Add($fetchAbPeersButton)

# --- Fetch Button ---
$fetchButton = New-Object System.Windows.Forms.Button
$fetchButton.Location = New-Object System.Drawing.Point(580, 48)
$fetchButton.Size = New-Object System.Drawing.Size(180, 52)
$fetchButton.Text = "Fetch All Clients"
$fetchButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$fetchButton.Add_Click({ 
    Set-Settings
    Get-AllRustDeskClients -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text
})
$mainForm.Controls.Add($fetchButton)

# --- Results ListView ---
$listView = New-Object System.Windows.Forms.ListView
$listView.Location = New-Object System.Drawing.Point(10, 145)
$listView.Size = New-Object System.Drawing.Size(760, 395)
$listView.View = 'Details'
$listView.FullRowSelect = $true
$listView.GridLines = $true
$listView.MultiSelect = $true
$listView.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

$listView.Columns.Add("ID", 180)
$listView.Columns.Add("Device Name", 180)
$listView.Columns.Add("User Name", 120)
$listView.Columns.Add("Tags", 120)
$listView.Columns.Add("Online", 80)
$listView.Columns.Add("Status", 80)
$listView.Columns.Add("Address Book", 150)
$listView.Columns.Add("Last Online", 150)

# Enable sorting by clicking column headers
$script:lvSortColumn = -1
$script:lvSortOrder = [System.Windows.Forms.SortOrder]::None

$listView.Add_ColumnClick({
    param($src, $e)

    if ($script:lvSortColumn -eq $e.Column) {
        # Toggle sort order
        if ($script:lvSortOrder -eq [System.Windows.Forms.SortOrder]::Ascending) {
            $script:lvSortOrder = [System.Windows.Forms.SortOrder]::Descending
        } else {
            $script:lvSortOrder = [System.Windows.Forms.SortOrder]::Ascending
        }
    } else {
        $script:lvSortColumn = $e.Column
        $script:lvSortOrder = [System.Windows.Forms.SortOrder]::Ascending
    }

    $src.ListViewItemSorter = New-Object -TypeName ListViewItemComparer -ArgumentList @($script:lvSortColumn, $script:lvSortOrder)
    $src.Sort()
})

# --- Context Menu for ListView ---
$contextMenu = New-Object System.Windows.Forms.ContextMenuStrip

$copyIdsItem = $contextMenu.Items.Add("Copy Device ID(s)")
$copyIdsItem.Add_Click({
    $sel = Get-SelectedDevices
    if ($sel.Ids.Count -eq 0) { return }
    [System.Windows.Forms.Clipboard]::SetText(($sel.Ids -join "`r`n"))
})

$copyNamesItem = $contextMenu.Items.Add("Copy Device Name(s)")
$copyNamesItem.Add_Click({
    $sel = Get-SelectedDevices
    if ($sel.Names.Count -eq 0) { return }
    [System.Windows.Forms.Clipboard]::SetText(($sel.Names -join "`r`n"))
})

$contextMenu.Items.Add("-") | Out-Null

# Disable Device (Auto) – tries several patterns until one works
$disableAutoItem = $contextMenu.Items.Add("Disable Device (Auto)")
$disableAutoItem.Add_Click({
    $sel = Get-SelectedDevices
    $count = $sel.Ids.Count
    if ($count -eq 0) { return }
    $confirm = "Are you sure you want to DISABLE {count} device(s)?".Replace('{count}', "$count")
    $res = [System.Windows.Forms.MessageBox]::Show($confirm, "Confirm", "YesNo", "Warning")
    if ($res -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    Disable-DevicesAuto -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text -DeviceIds $sel.Ids
})

$contextMenu.Items.Add("-") | Out-Null

# Add Delete Device action with improved GUID handling
$deleteDeviceItem = $contextMenu.Items.Add("Delete Device (with GUID resolution)")
$deleteDeviceItem.Add_Click({
    $sel = Get-SelectedDevices
    $count = $sel.Ids.Count
    if ($count -eq 0) { return }
    $confirm = "Are you sure you want to DELETE {count} device(s)?`r`n`r`nThis will:`r`n1. Resolve device IDs to GUIDs`r`n2. Disable the devices`r`n3. Delete them from the server`r`n`r`nThis action cannot be undone!".Replace('{count}', "$count")
    $res = [System.Windows.Forms.MessageBox]::Show($confirm, "Confirm Deletion", "YesNo", "Warning")
    if ($res -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    Delete-DevicesWithGuid -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text -DeviceIds $sel.Ids
})

$contextMenu.Items.Add("-") | Out-Null

# Add configured actions (user can populate $ActionDefinitions at top)
foreach ($act in $ActionDefinitions) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem($act.Name)
    # Attach the action object to the menu item to avoid closure-on-loop-variable issue
    $item.Tag = $act
    $item.Add_Click({
        param($s, $e)
        $action = $s.Tag
        if (-not $action) { return }

        $sel = Get-SelectedDevices
        $count = $sel.Ids.Count
        if ($count -eq 0) { return }

        $confirmText = $action.ConfirmMessage
        if ($confirmText) {
            $confirmText = $confirmText.Replace('{count}', "$count")
            $res = [System.Windows.Forms.MessageBox]::Show($confirmText, "Confirm", "YesNo", "Warning")
            if ($res -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }
        Invoke-RustDeskDeviceActions -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text -Method $action.Method -Path $action.Path -BodyTemplate $action.BodyTemplate -DeviceIds $sel.Ids
    })
    $contextMenu.Items.Add($item) | Out-Null
}

if ($ActionDefinitions.Count -gt 0) { $contextMenu.Items.Add("-") | Out-Null }

$customActionItem = $contextMenu.Items.Add("Run Custom API Action...")
$customActionItem.Add_Click({
    $sel = Get-SelectedDevices
    if ($sel.Ids.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select one or more devices first.", "No Selection", "OK", "Warning") | Out-Null
        return
    }
    $method = [Microsoft.VisualBasic.Interaction]::InputBox("HTTP method (GET, POST, PUT, DELETE):", "Custom API Action", "POST")
    if ([string]::IsNullOrWhiteSpace($method)) { return }
    $path = [Microsoft.VisualBasic.Interaction]::InputBox("Endpoint path on server (use {id} for device id), e.g. /api/devices/{id}/...", "Custom API Action", "/api/devices/{id}")
    if ([string]::IsNullOrWhiteSpace($path)) { return }
    $body = [Microsoft.VisualBasic.Interaction]::InputBox("JSON body template (optional). You can use {id} token.", "Custom API Action", "")
    Invoke-RustDeskDeviceActions -ServerUrl $urlTextBox.Text -ApiKey $apiKeyTextBox.Text -Method $method.ToUpper() -Path $path -BodyTemplate $body -DeviceIds $sel.Ids
})

# Enable/disable items on opening depending on selection
$contextMenu.Add_Opening({
    if ($listView.SelectedItems.Count -gt 0) {
        foreach ($it in $contextMenu.Items) { $it.Enabled = $true }
    } else {
        foreach ($it in $contextMenu.Items) { $it.Enabled = $false }
    }
})

$listView.ContextMenuStrip = $contextMenu

# Preserve multi-selection on right-click
$listView.Add_MouseDown({
    param($src, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
        $hit = $listView.HitTest($e.X, $e.Y)
        if ($hit -and $hit.Item -and -not $hit.Item.Selected) {
            $hit.Item.Selected = $true
            $hit.Item.Focused = $true
        }
    }
})

$mainForm.Controls.Add($listView)

# --- Load saved settings on form shown; save on form closing ---
$mainForm.Add_Shown({ Get-Settings })
$mainForm.Add_FormClosing({ Set-Settings })

# --- Show Form ---
$mainForm.ShowDialog() | Out-Null