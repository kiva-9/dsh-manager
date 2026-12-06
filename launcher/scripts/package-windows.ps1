$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Push-Location (Join-Path $PSScriptRoot '..')
try {
    $target = @(go env GOOS GOARCH)
    if ($LASTEXITCODE -ne 0 -or ($target -join '/') -ne 'windows/amd64') {
        throw 'Packaging requires a Windows x64 Go target.'
    }

    $linkerFlags = '-H=windowsgui'
    if ($env:DSH_UPDATE_BUILD_VERSION -or $env:DSH_UPDATE_PUBLIC_KEY) {
        go run -mod=readonly ./cmd/dsh-update validate-build
        if ($LASTEXITCODE -ne 0) { throw 'Invalid app-update build configuration.' }
        $updatePackage = 'github.com/kiva-9/dsh-manager/launcher/internal/appupdate'
        $linkerFlags += " -X $updatePackage.BuildVersion=$env:DSH_UPDATE_BUILD_VERSION -X $updatePackage.BuildPublicKey=$env:DSH_UPDATE_PUBLIC_KEY"
    }

    # Use Git for Windows Bash, not the WSL launcher on some Windows PATHs.
    $gitExec = git --exec-path
    if ($LASTEXITCODE -ne 0) { throw 'Git for Windows is required.' }
    $bash = Join-Path $gitExec '../../../bin/bash.exe'
    if (-not (Test-Path -LiteralPath $bash -PathType Leaf)) {
        throw 'Could not find the Git for Windows Bash executable.'
    }

    $out = Join-Path (Get-Location).Path 'build'
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $stage = Join-Path $out ('.package-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        $exe = Join-Path $stage 'DSHManager.exe'
        $licenses = Join-Path $stage 'Licenses'
        $zip = Join-Path $stage 'DSH-Manager-windows-x64.zip'
        go build -mod=readonly -tags production -trimpath -ldflags $linkerFlags -o $exe ./cmd/dsh-launcher
        if ($LASTEXITCODE -ne 0) { throw 'Windows GUI build failed.' }
        & $bash 'scripts/collect-licenses.sh' ($licenses -replace '\\', '/')
        if ($LASTEXITCODE -ne 0) { throw 'Collecting licenses failed.' }
        Compress-Archive -LiteralPath @($exe, $licenses) -DestinationPath $zip
        Move-Item -LiteralPath $zip -Destination $out -Force
        Write-Output (Join-Path $out 'DSH-Manager-windows-x64.zip')
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
} finally {
    Pop-Location
}
