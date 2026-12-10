# Run the unchanged build caller against a controlled owner in an isolated copy.
$ErrorActionPreference='Stop'
if(-not $IsWindows){Write-Host 'SKIP Windows status contention';return}
$root=Split-Path -Parent $PSScriptRoot
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('continuum-status-'+[guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $fixture)
try{
    Copy-Item -LiteralPath (Join-Path $root 'src/desktop/scripts/Invoke-PreviewBuild.ps1') -Destination $fixture
    @'
$ErrorActionPreference='Stop'
$request=[Console]::In.ReadLine() | ConvertFrom-Json
$mode=$request.arguments[0]
$child=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList @('-NoProfile','-Command','Start-Sleep -Seconds 60') -WindowStyle Hidden -PassThru
@(@{id=$PID;started=(Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks},@{id=$child.Id;started=$child.StartTime.ToUniversalTime().Ticks}) | ConvertTo-Json | Set-Content (Join-Path $request.directory 'identities.json')
if($mode -eq 'missing-exit'){exit 0}
if($mode -eq 'directory'){[void][IO.Directory]::CreateDirectory($request.status)}
elseif($mode -ne 'missing' -and $mode -notin @('temporary','persistent','locked-exit')){
    $value=switch($mode){'empty'{''};'malformed'{'bad'};'nonzero'{'37'};default{'0'}}
    [IO.File]::WriteAllText($request.status,$value)
}
if($mode -in @('temporary','persistent','locked-exit')){
    # Publish while already locked: the caller cannot win a write/open race.
    $temporary=$request.status+'.tmp'
    [IO.File]::WriteAllText($temporary,'0')
    $held=[IO.File]::Open($temporary,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Delete)
    [IO.File]::Move($temporary,$request.status)
    if($mode -in @('temporary','locked-exit')){[Threading.Thread]::Sleep(700);$held.Dispose()}
    if($mode -eq 'locked-exit'){exit 0}
}
[void][Console]::In.ReadLine()
'@ | Set-Content -LiteralPath (Join-Path $fixture 'BuildProcessOwner.ps1') -Encoding utf8
    . (Join-Path $fixture 'Invoke-PreviewBuild.ps1')
    $script:realRead=${function:Read-ContinuumBuildExitStatus}
    function Read-ContinuumBuildExitStatus {
        param($Path)
        $value=& $script:realRead -Path $Path
        if($null -eq $value){$script:pending++}
        return $value
    }
    foreach($mode in @('temporary','locked-exit','persistent','missing','missing-exit','directory','empty','malformed','nonzero','zero')){
        $script:pending=0;$result=$null;$failure=''
        $watch=[Diagnostics.Stopwatch]::StartNew()
        try{$result=Invoke-ContinuumBuildProcess -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList @($mode) -WorkingDirectory $fixture -TimeoutSeconds 3}
        catch{$failure=$_.Exception.Message}
        if($watch.Elapsed.TotalSeconds -gt 8){throw "Unbounded caller: $mode"}
        $identities=Get-Content -LiteralPath (Join-Path $fixture 'identities.json') -Raw | ConvertFrom-Json
        foreach($identity in $identities){
            $remaining=Get-Process -Id $identity.id -ErrorAction SilentlyContinue
            if($remaining -and $remaining.StartTime.ToUniversalTime().Ticks -eq $identity.started){
                $remaining.Kill($true);[void]$remaining.WaitForExit(2000)
                throw "Owned process leaked: $mode"
            }
        }
        if($mode -eq 'locked-exit'){
            if($failure -and $failure -notlike '*owner exited without reporting*'){throw $failure}
            if(-not $failure -and ($null -eq $result -or $result.ExitCode -cne 0)){throw 'Invalid owner-exit result'}
        }elseif($mode -in @('temporary','zero','nonzero')){
            $expected=if($mode -eq 'nonzero'){37}else{0}
            if($failure -or $null -eq $result -or $result.ExitCode -cne $expected){throw "Incorrect completed result: $mode / $failure"}
        }elseif(-not $failure -or $null -ne $result){throw "False success: $mode"}
        if($mode -in @('temporary','persistent','locked-exit') -and $script:pending -eq 0){throw "Lock was not observed: $mode"}
        if($mode -in @('persistent','missing','directory') -and $failure -notlike '*timed out*'){throw "Wrong bounded failure: $mode / $failure"}
        if($mode -eq 'missing-exit' -and $failure -notlike '*owner exited without reporting*'){throw "Owner-exit race misclassified: $failure"}
        Write-Host "PASS caller $mode; pending=$script:pending; elapsed=$($watch.Elapsed.TotalSeconds)"
    }
}finally{
    $resolved=[IO.Path]::GetFullPath($fixture)
    if((Split-Path -Parent $resolved) -ne [IO.Path]::GetTempPath().TrimEnd('\') -or (Split-Path -Leaf $resolved) -notlike 'continuum-status-*'){throw 'Unsafe fixture cleanup'}
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
