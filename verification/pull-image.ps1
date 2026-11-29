<#
.SYNOPSIS
    Pulls a single-platform image from a registry's raw HTTP API into an OCI image
    layout directory, without using docker/ctr to do the pulling.

.DESCRIPTION
    For environments where docker/containerd can't reach a registry directly (e.g. a
    TLS-intercepting security gateway whose CA isn't in docker's/containerd's trust
    store, even though Windows itself trusts it) but PowerShell's HttpClient can (it
    goes through the Windows certificate store). Supports anonymous pulls and the
    standard Bearer-token anonymous-pull flow (needed for ghcr.io; quay.io allows bare
    anonymous GETs for public images).

    Output is a valid OCI image layout: pass the resulting directory (tarred up) to
    `ctr -n k8s.io images import`, then `docker cp` it into the cluster's node
    container first if needed - see sideload-image.ps1 for that half of the process.

    If the image is multi-arch, the top-level index is preserved as its own blob (not
    just the resolved single-platform manifest) so a reference pinned to the INDEX
    digest (image:tag@sha256:indexDigest - common in Helm chart defaults) still
    resolves locally. CRI only recognizes a digest-pinned reference as "present" if
    there's a NAMED image for that exact `repo@sha256:digest` string, not just
    matching content under a different name - after importing, also run:
      ctr -n k8s.io images tag <repo>:<tag> <repo>@sha256:<indexDigest>
    (this script prints the exact command when it detects a multi-arch index).

.EXAMPLE
    ./verification/pull-image.ps1 -Registry quay.io -Repo kiwigrid/k8s-sidecar -Tag 2.14.3 -OutDir /tmp/oci-kiwigrid
    tar -cf /tmp/img.tar -C /tmp/oci-kiwigrid oci-layout index.json blobs
    docker cp /tmp/img.tar <node-container>:/tmp/import.tar
    docker exec <node-container> ctr -n k8s.io images import /tmp/import.tar
#>
param(
    [Parameter(Mandatory=$true)][string]$Registry,
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Tag,
    [Parameter(Mandatory=$true)][string]$OutDir,
    [string]$Platform = "linux/amd64"
)
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Net.Http
$client = New-Object System.Net.Http.HttpClient
$client.Timeout = [TimeSpan]::FromMinutes(10)
$script:bearerToken = $null

function Get-AnonymousToken([string]$challenge, [string]$Repo) {
    # challenge looks like: Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:x:pull"
    if ($challenge -notmatch 'realm="([^"]+)"') { throw "Unparseable WWW-Authenticate: $challenge" }
    $realm = $Matches[1]
    $service = if ($challenge -match 'service="([^"]+)"') { $Matches[1] } else { $null }
    $scope = if ($challenge -match 'scope="([^"]+)"') { $Matches[1] } else { "repository:$Repo`:pull" }
    $tokenUrl = "$realm`?service=$service&scope=$scope"
    $resp = $client.GetAsync($tokenUrl).GetAwaiter().GetResult()
    $resp.EnsureSuccessStatusCode() | Out-Null
    $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    return $body.token
}

function Invoke-Registry([string]$url, [string]$accept) {
    $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $url)
    if ($accept) {
        foreach ($a in $accept.Split(",")) {
            $req.Headers.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new($a))
        }
    }
    if ($script:bearerToken) {
        $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $script:bearerToken)
    }
    $resp = $client.SendAsync($req).GetAwaiter().GetResult()
    if ($resp.StatusCode -eq [System.Net.HttpStatusCode]::Unauthorized -and -not $script:bearerToken) {
        $challenge = $resp.Headers.WwwAuthenticate.ToString()
        Write-Host "Fetching anonymous pull token from challenge: $challenge"
        $script:bearerToken = Get-AnonymousToken $challenge $Repo
        return Invoke-Registry $url $accept
    }
    if (-not $resp.IsSuccessStatusCode) {
        throw "GET $url failed: $($resp.StatusCode)"
    }
    $bytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    return @{ Bytes = $bytes; ContentType = $resp.Content.Headers.ContentType.MediaType }
}

function Sha256Hex([byte[]]$bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = $sha.ComputeHash($bytes)
    return ([BitConverter]::ToString($hash) -replace '-','').ToLower()
}

$blobsDir = Join-Path $OutDir "blobs\sha256"
New-Item -ItemType Directory -Path $blobsDir -Force | Out-Null

function Save-Blob([byte[]]$bytes) {
    $digest = Sha256Hex $bytes
    $path = Join-Path $blobsDir $digest
    [System.IO.File]::WriteAllBytes($path, $bytes)
    return $digest
}

$manifestAccept = "application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.oci.image.index.v1+json"
$manifestUrl = "https://$Registry/v2/$Repo/manifests/$Tag"
Write-Host "Fetching manifest: $manifestUrl"
$result = Invoke-Registry $manifestUrl $manifestAccept
$topBytes = $result.Bytes
$manifestJson = [System.Text.Encoding]::UTF8.GetString($topBytes) | ConvertFrom-Json
$topMediaType = $manifestJson.mediaType
if (-not $topMediaType) { $topMediaType = $result.ContentType }

# Always keep the top-level manifest as its own blob, even when it's a multi-arch
# index we're about to resolve past - some deployments pin images by the INDEX
# digest (image:tag@sha256:indexDigest), not the platform-specific manifest digest,
# and that digest must exist as its own content-addressed blob for containerd/CRI to
# resolve it without a network call.
$topDigest = Save-Blob $topBytes
$manifestBytes = $topBytes
$mediaType = $topMediaType
$manifestDigest = $topDigest

$targetOs, $targetArch = $Platform.Split("/")
$isMultiArch = $topMediaType -match "manifest\.list" -or $topMediaType -match "image\.index"

if ($isMultiArch) {
    Write-Host "Multi-arch index detected (sha256:$topDigest), selecting platform $Platform..."
    $entry = $manifestJson.manifests | Where-Object { $_.platform.os -eq $targetOs -and $_.platform.architecture -eq $targetArch } | Select-Object -First 1
    if (-not $entry) { throw "No matching platform $Platform found in index" }
    $digest = $entry.digest
    $manifestUrl2 = "https://$Registry/v2/$Repo/manifests/$digest"
    Write-Host "Fetching platform-specific manifest: $manifestUrl2"
    $result2 = Invoke-Registry $manifestUrl2 $manifestAccept
    $manifestBytes = $result2.Bytes
    $manifestJson = [System.Text.Encoding]::UTF8.GetString($manifestBytes) | ConvertFrom-Json
    $mediaType = $manifestJson.mediaType
    if (-not $mediaType) { $mediaType = $result2.ContentType }
    $manifestDigest = Save-Blob $manifestBytes
    Write-Host "Platform manifest saved as sha256:$manifestDigest"
} else {
    Write-Host "Single-platform manifest saved as sha256:$manifestDigest ($($topBytes.Length) bytes)"
}

$configDigest = $manifestJson.config.digest
Write-Host "Fetching config blob: $configDigest"
$configUrl = "https://$Registry/v2/$Repo/blobs/$configDigest"
$configResult = Invoke-Registry $configUrl $null
Save-Blob $configResult.Bytes | Out-Null

foreach ($layer in $manifestJson.layers) {
    $layerDigest = $layer.digest
    $sizeMB = [math]::Round($layer.size/1MB,1)
    Write-Host "Fetching layer $layerDigest ($sizeMB MB)..."
    $layerUrl = "https://$Registry/v2/$Repo/blobs/$layerDigest"
    $layerResult = Invoke-Registry $layerUrl $null
    Save-Blob $layerResult.Bytes | Out-Null
}

'{"imageLayoutVersion":"1.0.0"}' | Out-File -FilePath (Join-Path $OutDir "oci-layout") -Encoding ascii -NoNewline

$imageRef = "$Registry/$Repo`:$Tag"
$manifestEntries = @(
    [ordered]@{
        # The tag always resolves to the TOP-level manifest's digest (the index digest,
        # for multi-arch images) - that's what a named ref.name must point at.
        mediaType = $topMediaType
        digest = "sha256:$topDigest"
        size = $topBytes.Length
        annotations = [ordered]@{ "org.opencontainers.image.ref.name" = $imageRef }
    }
)
if ($isMultiArch) {
    $manifestEntries += [ordered]@{
        mediaType = $mediaType
        digest = "sha256:$manifestDigest"
        size = $manifestBytes.Length
    }
}
$indexObj = [ordered]@{
    schemaVersion = 2
    manifests = $manifestEntries
}
($indexObj | ConvertTo-Json -Depth 10) | Out-File -FilePath (Join-Path $OutDir "index.json") -Encoding ascii -NoNewline

Write-Host "Done. OCI layout at $OutDir, image ref: $imageRef"
if ($isMultiArch) {
    Write-Host "NOTE: this image is multi-arch. If anything pins it by digest (repo@sha256:...)"
    Write-Host "      rather than by tag, after importing this tar you must ALSO run:"
    Write-Host "        ctr -n k8s.io images tag $imageRef $Registry/$Repo@sha256:$topDigest"
    Write-Host "      CRI only resolves a reference it has an exact NAMED image for - having"
    Write-Host "      the content present under that digest is not enough by itself."
}
