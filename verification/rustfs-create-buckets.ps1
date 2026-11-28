param(
    [string]$Namespace = "monitoring",
    [string]$Endpoint  = "http://localhost:19000",
    [string]$AccessKey = "admin",
    [string]$SecretKey = "password123",
    [string]$Region    = "us-east-1",
    [string[]]$Buckets = @("loki","tempo","pyroscope","mimir")
)

$service = "s3"

function Hmac-SHA256([byte[]]$key, [string]$data) {
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    $hmac.Key = $key
    return $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($data))
}

function Invoke-S3CreateBucket([string]$bucket) {
    $date             = [DateTime]::UtcNow
    $amzDate          = $date.ToString("yyyyMMddTHHmmssZ")
    $dateStamp        = $date.ToString("yyyyMMdd")
    $uri              = New-Object Uri("$Endpoint/$bucket")
    $hostHdr          = $uri.Authority

    $canonicalUri     = "/$bucket"
    $canonicalHeaders = "host:$hostHdr`nx-amz-date:$amzDate`n"
    $signedHeaders    = "host;x-amz-date"
    $emptyHash        = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    $canonicalReq     = "PUT`n$canonicalUri`n`n$canonicalHeaders`n$signedHeaders`n$emptyHash"

    $sha256    = [System.Security.Cryptography.SHA256]::Create()
    $canonHash = [BitConverter]::ToString($sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonicalReq))).Replace("-","").ToLower()

    $credScope    = "$dateStamp/$Region/$service/aws4_request"
    $stringToSign = "AWS4-HMAC-SHA256`n$amzDate`n$credScope`n$canonHash"

    $kDate    = Hmac-SHA256 ([System.Text.Encoding]::UTF8.GetBytes("AWS4$SecretKey")) $dateStamp
    $kRegion  = Hmac-SHA256 $kDate $Region
    $kService = Hmac-SHA256 $kRegion $service
    $kSigning = Hmac-SHA256 $kService "aws4_request"
    $hmacFinal = New-Object System.Security.Cryptography.HMACSHA256
    $hmacFinal.Key = $kSigning
    $sig = [BitConverter]::ToString($hmacFinal.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($stringToSign))).Replace("-","").ToLower()

    $authHeader = "AWS4-HMAC-SHA256 Credential=$AccessKey/$credScope, SignedHeaders=$signedHeaders, Signature=$sig"

    # Use HttpClient to bypass PowerShell's restricted header list
    $handler = New-Object System.Net.Http.HttpClientHandler
    $client  = New-Object System.Net.Http.HttpClient($handler)
    $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Put, $uri)
    $request.Headers.TryAddWithoutValidation("Authorization", $authHeader) | Out-Null
    $request.Headers.TryAddWithoutValidation("x-amz-date", $amzDate) | Out-Null
    $request.Headers.TryAddWithoutValidation("x-amz-content-sha256", $emptyHash) | Out-Null
    $request.Headers.Host = $hostHdr
    $request.Content = [System.Net.Http.StringContent]::new("")

    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        $code = [int]$response.StatusCode
        if ($code -eq 200 -or $code -eq 204) {
            Write-Host "  [OK] bucket '$bucket' created (HTTP $code)" -ForegroundColor Green
        } elseif ($code -eq 409) {
            Write-Host "  [--] bucket '$bucket' already exists" -ForegroundColor Yellow
        } else {
            $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            Write-Error "  [!!] bucket '$bucket' failed: HTTP $code - $body"
            exit 1
        }
    } finally {
        $client.Dispose()
    }
}

Write-Host ">>> Creating RustFS buckets in namespace '$Namespace'..." -ForegroundColor Cyan

# Start port-forward on local port 19000 -> RustFS 9000
$pf = Start-Process kubectl `
    -ArgumentList "port-forward svc/rustfs-svc 19000:9000 -n $Namespace" `
    -PassThru -WindowStyle Hidden

Start-Sleep -Seconds 3   # wait for tunnel to establish

try {
    foreach ($b in $Buckets) {
        Invoke-S3CreateBucket $b
    }
    Write-Host ">>> Done." -ForegroundColor Cyan
} finally {
    Stop-Process -Id $pf.Id -ErrorAction SilentlyContinue
}
