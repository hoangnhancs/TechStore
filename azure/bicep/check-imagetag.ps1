# In ra block `param imageTags = { ... }` khớp với image ĐANG CHẠY THẬT trên từng Container App.
# Chạy TRƯỚC mỗi lần deploy lại main.bicep (what-if hoặc thật), rồi dán block vào main.bicepparam.
#
# Vì sao cần: CI/CD (az containerapp update --image) đổi image ngoài Bicep. Nếu main.bicepparam còn
# tag cũ thì deploy Bicep sẽ kéo app lùi về bản cũ.

param(
    [string]$ResourceGroup = "techstore-rg"
)

$apps = az containerapp list --resource-group $ResourceGroup `
    --query "[].{name:name, image:properties.template.containers[0].image}" -o json | ConvertFrom-Json

if (-not $apps) {
    Write-Error "Không tìm thấy Container App nào trong $ResourceGroup."
    exit 1
}

Write-Host "param imageTags = {"
foreach ($app in ($apps | Sort-Object name)) {
    $tag = $app.image -replace '.*:', ''
    Write-Host ("  '{0}': '{1}'" -f $app.name, $tag)
}
Write-Host "}"
