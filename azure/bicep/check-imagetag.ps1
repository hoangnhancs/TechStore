# Check imageTag trong main.bicepparam có khớp với image đang chạy thật trên Container App không.
# Chạy script này TRƯỚC mỗi lần az deployment group create (--what-if hoặc deploy thật).

$paramFile = Join-Path $PSScriptRoot "main.bicepparam"

$currentImage = az containerapp show `
    --name product-svc `
    --resource-group techstore-rg `
    --query "properties.template.containers[0].image" `
    -o tsv

if (-not $currentImage) {
    Write-Error "Không lấy được image hiện tại — kiểm tra lại tên Container App / resource group."
    exit 1
}

$currentTag = $currentImage -replace '.*:', ''

$paramContent = Get-Content $paramFile -Raw
if ($paramContent -notmatch "param imageTag = '([^']+)'") {
    Write-Error "Không tìm thấy dòng 'param imageTag' trong $paramFile"
    exit 1
}
$paramTag = $matches[1]

if ($paramTag -eq $currentTag) {
    Write-Host "OK — imageTag khớp với image đang chạy thật ($currentTag)." -ForegroundColor Green
    exit 0
}

Write-Warning "imageTag trong main.bicepparam ('$paramTag') KHAC voi image dang chay that ('$currentTag')."
Write-Warning "Deploy bay gio se doi product-svc sang tag '$paramTag' -- rat co the la ROLLBACK ve ban cu hon."
Write-Host ""
Write-Host "Sua lai bang lenh sau roi chay lai --what-if:" -ForegroundColor Yellow
Write-Host "  (Get-Content '$paramFile') -replace `"param imageTag = '.*'`", `"param imageTag = '$currentTag'`" | Set-Content '$paramFile'"
exit 1
