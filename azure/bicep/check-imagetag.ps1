# Check imageTag trong main.bicepparam có khớp với image đang chạy thật trên từng Container App không.
# Chạy script này TRƯỚC mỗi lần az deployment group create (--what-if hoặc deploy thật).

$paramFile = Join-Path $PSScriptRoot "main.bicepparam"
$paramContent = Get-Content $paramFile -Raw

# Mỗi service 1 cặp (tên Container App, tên param imageTag tương ứng trong main.bicepparam)
$services = @(
    @{ ContainerApp = "product-svc"; ParamName = "productImageTag" }
    @{ ContainerApp = "identity-svc"; ParamName = "identityImageTag" }
    @{ ContainerApp = "search-svc"; ParamName = "searchImageTag" }
    @{ ContainerApp = "gateway-svc"; ParamName = "gatewayImageTag" }
)

$hasMismatch = $false

foreach ($svc in $services) {
    $currentImage = az containerapp show `
        --name $svc.ContainerApp `
        --resource-group techstore-rg `
        --query "properties.template.containers[0].image" `
        -o tsv

    if (-not $currentImage) {
        Write-Error "[$($svc.ContainerApp)] Không lấy được image hiện tại — kiểm tra lại tên Container App / resource group."
        $hasMismatch = $true
        continue
    }

    $currentTag = $currentImage -replace '.*:', ''

    if ($paramContent -notmatch "param $($svc.ParamName) = '([^']+)'") {
        Write-Error "[$($svc.ContainerApp)] Không tìm thấy dòng 'param $($svc.ParamName)' trong $paramFile"
        $hasMismatch = $true
        continue
    }
    $paramTag = $matches[1]

    if ($paramTag -eq $currentTag) {
        Write-Host "OK — [$($svc.ContainerApp)] $($svc.ParamName) khớp với image đang chạy thật ($currentTag)." -ForegroundColor Green
        continue
    }

    $hasMismatch = $true
    Write-Warning "[$($svc.ContainerApp)] $($svc.ParamName) ('$paramTag') KHAC voi image dang chay that ('$currentTag')."
    Write-Warning "Deploy bay gio se doi $($svc.ContainerApp) sang tag '$paramTag' -- rat co the la ROLLBACK ve ban cu hon."
    Write-Host "Sua lai bang lenh sau roi chay lai --what-if:" -ForegroundColor Yellow
    Write-Host "  (Get-Content '$paramFile') -replace `"param $($svc.ParamName) = '.*'`", `"param $($svc.ParamName) = '$currentTag'`" | Set-Content '$paramFile'"
    Write-Host ""
}

if ($hasMismatch) { exit 1 }
exit 0
