$ErrorActionPreference = 'Stop'
$taskRoot = Split-Path $PSScriptRoot -Parent
$taskOld = (docker inspect imagefind-local | ConvertFrom-Json)[0]
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect the existing container.' }
if ($taskOld.Mounts.Count -ne 1 -or $taskOld.Mounts[0].Name -ne 'imagefind-local-data' -or $taskOld.Mounts[0].Destination -ne '/data') { throw 'Unexpected data mounts; refusing to replace the container.' }
$taskBinding = $taskOld.HostConfig.PortBindings.'8765/tcp'
if ($taskBinding.Count -ne 1 -or $taskBinding[0].HostIp -ne '127.0.0.1' -or $taskBinding[0].HostPort -ne '8765') { throw 'Unexpected localhost port binding.' }
if ($taskOld.HostConfig.NetworkMode -ne 'bridge' -or $taskOld.HostConfig.Privileged -or $taskOld.HostConfig.Devices.Count) { throw 'Unexpected runtime configuration.' }
$taskRollback = 'imagefind-local-rollback-20261007'
if (docker ps --all --filter name=^/imagefind-local-rollback-20261007$ --format '{{.Names}}') { $taskRollback = 'imagefind-local-ui-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') }
$taskImage = 'imagefind-local:player-spacing-20261008'
$taskArgs = @('run','--detach','--name','imagefind-local','--network','bridge','--restart',$taskOld.HostConfig.RestartPolicy.Name,'--shm-size',[string]$taskOld.HostConfig.ShmSize,'--publish','127.0.0.1:8765:8765','--volume','imagefind-local-data:/data')
foreach ($taskEnv in $taskOld.Config.Env) { $taskArgs += @('--env',$taskEnv) }
foreach ($taskLabel in $taskOld.Config.Labels.PSObject.Properties) { $taskArgs += @('--label',"$($taskLabel.Name)=$($taskLabel.Value)") }
$taskArgs += $taskImage
docker stop imagefind-local | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot stop the existing container.' }
docker rename imagefind-local $taskRollback
if ($LASTEXITCODE -ne 0) { docker start imagefind-local | Out-Null; throw 'Cannot retain the rollback container.' }
try {
    & docker @taskArgs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Cannot start the aligned UI container.' }
    $taskReady = $false
    for ($taskAttempt=0; $taskAttempt -lt 30; $taskAttempt++) {
        try { $taskStatus=Invoke-RestMethod 'http://127.0.0.1:8765/api/v1/status' -TimeoutSec 3; if($taskStatus.configured){$taskReady=$true;break} } catch { }
        Start-Sleep -Seconds 2
    }
    if (!$taskReady) { throw 'The replacement container did not become ready.' }
    $taskLocalIndex=Get-Content (Join-Path $taskRoot 'frontend/dist/index.html') -Raw
    $taskServedIndex=(Invoke-WebRequest 'http://127.0.0.1:8765/' -TimeoutSec 5).Content
    $taskAsset=[regex]::Match($taskLocalIndex,'assets/index-[^" ]+\.js').Value
    if (!$taskAsset -or !$taskServedIndex.Contains($taskAsset)) { throw 'The served frontend does not match the build.' }
    $taskNew=(docker inspect imagefind-local | ConvertFrom-Json)[0]
    [pscustomobject]@{updated_at=(Get-Date).ToString('o');container='imagefind-local';image=$taskImage;image_id=$taskNew.Image;rollback_container=$taskRollback;rollback_image='imagefind-local:before-player-spacing-20261008';data_volume='imagefind-local-data';url='http://127.0.0.1:8765';env_preserved=(@(Compare-Object $taskOld.Config.Env $taskNew.Config.Env).Count -eq 0);frontend_asset=$taskAsset} | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'dist/player-spacing-20261008/deployment.json') -Encoding utf8
    Write-Output 'Updated frontend and backend deployed; original image, container, environment and data volume retained.'
} catch {
    docker rm --force imagefind-local 2>$null | Out-Null
    docker rename $taskRollback imagefind-local
    docker start imagefind-local | Out-Null
    throw
}



