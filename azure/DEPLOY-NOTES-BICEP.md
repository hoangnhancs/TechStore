# Ghi chú: chuyển `product-svc` từ YAML tay sang Bicep (IaC)

Mục tiêu: thay `az containerapp update --yaml containerapp-product-svc.yaml` (sửa tay, dễ quên sync như vụ ACR password) bằng Bicep — có `--what-if` xem trước khi apply, validate cú pháp lúc viết, tham chiếu resource động thay vì copy tay ID/URL.

---

## PHẦN 1 — Setup

```bash
az bicep version   # đã có sẵn từ az CLI 2.20+, không thì: az bicep install
```
Cài thêm extension VS Code **Bicep** (`ms-azuretools.vscode-bicep`) — autocomplete + validate schema ngay lúc gõ.

Cấu trúc file:
```
azure/bicep/
  main.bicep          ← track Git, không chứa secret thật
  main.bicepparam      ← KHÔNG track Git (gitignore), chứa giá trị secret thật
  check-imagetag.ps1   ← script check an toàn trước khi deploy (xem Phần 4.3)
```

---

## PHẦN 2 — Khai báo param + resource tham chiếu

### 2.1. Param secret — dùng `@secure()`
```bicep
@secure()
param jwtKey string
@secure()
param rabbitMqConnectionString string
@secure()
param dbConnectionString string
@secure()
param acrPassword string
param imageTag string   // KHÔNG @secure() — image tag không phải secret
```
`@secure()` ngăn Azure lưu giá trị param vào **deployment history** (`az deployment group show`) — khác với `secretRef`/`secrets:` của Container App (ngăn giá trị hiện ra khi `az containerapp show`/Portal). 2 cơ chế này bảo vệ ở 2 tầng khác nhau, phải dùng cả 2.

### 2.2. Reference resource đã tồn tại (`existing`)
```bicep
resource kv 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: 'techstore-kv-demo'   // cùng resource group đang deploy nên không cần scope (xem Phần 4.2)
}

resource env 'Microsoft.App/managedEnvironments@2026-07-01' existing = {
  name: 'techstore-env'
}
```
`existing` = không tạo mới, chỉ tra cứu để lấy property (`kv.properties.vaultUri`, `env.id`) — ARM tự ghép resource ID từ `subscription (phiên az login) + resource group (từ --resource-group lúc deploy, hoặc scope: nếu khai tường minh) + resource type + name`, không cần copy tay chuỗi resource ID dài.

### 2.3. `main.bicep` map 1-1 với field trong YAML cũ
| YAML cũ | Bicep |
|---|---|
| `properties.environmentId` (copy tay resource ID) | `environmentId: env.id` |
| `configuration.ingress` | `configuration.ingress` (giống hệt) |
| `configuration.secrets[].value` (hard-code) | `configuration.secrets[].value: jwtKey` (từ `@secure()` param) |
| `template.containers[0].env[].value` (hard-code URL) | ví dụ `KeyVaultUri: kv.properties.vaultUri` (tham chiếu động) |

---

## PHẦN 3 — Validate trước khi deploy thật

```bash
az bicep build --file azure/bicep/main.bicep   # compile ra main.json để xem/debug, KHÔNG bắt buộc để deploy

az deployment group create \
  --resource-group techstore-rg \
  --template-file azure/bicep/main.bicep \
  --parameters azure/bicep/main.bicepparam \
  --what-if
```
`--what-if` in ra `~ Modify` (không phải `+ Create`) vì resource cùng tên/loại/RG đã tồn tại — xác nhận đây là update in-place, không tạo trùng.

---

## PHẦN 4 — Bug gặp phải

### 4.1. API version nhầm `-preview`
```bash
az provider show --namespace Microsoft.App --query "resourceTypes[?resourceType=='containerApps'].apiVersions[0]" -o tsv
```
Kết quả là dạng ngày (`2026-07-01`), không phải semver — mỗi resource provider (`Microsoft.App`, `Microsoft.KeyVault`...) version **độc lập** nhau, không suy ra cái này từ cái kia. Chú ý hậu tố `-preview`/`-PREVIEW` — tránh dùng cho hạ tầng thật, lọc lấy bản ổn định mới nhất:
```bash
az provider show --namespace Microsoft.KeyVault --query "resourceTypes[?resourceType=='vaults'].apiVersions" -o tsv
```

### 4.2. `ResourceNotFound` — Key Vault khác resource group
```
"The Resource 'Microsoft.KeyVault/vaults/techstore-kv-demo' under resource group 'techstore-rg' was not found."
```
Nguyên nhân: `techstore-kv-demo` thực ra nằm ở **`testRG`** (tạo từ hồi làm Phần 2 Key Vault notes), không phải `techstore-rg` — khai `existing` không ghi `scope` thì Bicep mặc định tìm trong **resource group đang deploy** (`--resource-group` lúc chạy lệnh).

**Fix lúc đó**: thêm `scope: resourceGroup('testRG')` vào resource `kv`.

**Hiện tại**: đã gộp mọi resource về `techstore-rg` nên dòng `scope` được bỏ. Bài học vẫn đúng: tham chiếu resource ở group khác thì phải khai `scope`.

### 4.3. Hard-code image tag → rollback về bản cũ
`main.bicep` copy nguyên `image: '...product-svc:v1'` từ YAML cũ (`v1` là bản deploy thủ công đầu tiên, trước khi có Key Vault/App Insights). `--what-if` lộ ra:
```
~ image: "...:8b96e9cb148a82e8e641d9bf61831fad9eda7e2f" => "...:v1"
```
Deploy thật sẽ **rollback** image đang chạy về bản rất cũ. Fix: biến `image` thành param (`imageTag`), không hard-code — vì tag thay đổi mỗi lần CI/CD deploy, không phải giá trị cố định của hạ tầng.

**Script phòng ngừa lặp lại lỗi này** — [`check-imagetag.ps1`](bicep/check-imagetag.ps1), chạy trước mỗi lần deploy Bicep, so `imageTag` trong `main.bicepparam` với image đang chạy thật (`az containerapp show --query properties.template.containers[0].image`), cảnh báo nếu lệch:
```powershell
.\azure\bicep\check-imagetag.ps1
```

---

## PHẦN 5 — Khi nào tạo revision mới (quan trọng, dễ nhầm)

Container App tách field thành 2 tầng:
- **`template`** (containers, image, env list, scale) — đổi gì ở đây → Azure **tự tạo revision mới** → tự restart (replica mới chạy lại từ đầu, đọc lại Key Vault/secret).
- **`configuration`** (ingress, registries, **giá trị** secrets) — đổi áp dụng tức thì vào Container App, **không** tạo revision mới, **không** restart.

**Hệ quả hay bị nhầm**: đổi **giá trị** 1 secret (vd rotate `jwt-key`) chỉ đổi `configuration.secrets[].value` — dòng `env` tương ứng (`secretRef: 'jwt-key'`) trong `template` không đổi gì cả → Azure không thấy `template` đổi → **không** tạo revision mới → container đang chạy **vẫn dùng giá trị secret cũ**. Phải ép tạo revision mới bằng tay:
```bash
az containerapp update --name product-svc --resource-group techstore-rg --revision-suffix rotate1
```

**Đã verify bằng thực nghiệm**: thêm 1 env var vô hại (`DeployTest__Marker`) vào `template.containers[0].env`, deploy — ra revision mới (`product-svc--0000009`) dù **không có commit/image mới nào**. Xác nhận: số đếm revision (`--0000008` → `--0000009`) là bộ đếm nội bộ của Azure, **không liên quan gì tới git SHA** (git SHA chỉ gắn với tag của image, 2 khái niệm độc lập).

---

## PHẦN 6 — Cheat sheet

| Việc | Lệnh |
|---|---|
| Tra API version mới nhất (loại preview) | `az provider show --namespace <Namespace> --query "resourceTypes[?resourceType=='<type>'].apiVersions" -o tsv` |
| Check imageTag có khớp trước khi deploy | `.\azure\bicep\check-imagetag.ps1` |
| Preview thay đổi, chưa apply | `az deployment group create -g techstore-rg --template-file azure/bicep/main.bicep --parameters azure/bicep/main.bicepparam --what-if` |
| Deploy thật | bỏ `--what-if` khỏi lệnh trên |
| Xem deployment vừa chạy thành công chưa | `az deployment group show -g techstore-rg --name main --query properties.provisioningState -o tsv` |
| Compile xem ARM JSON (không bắt buộc) | `az bicep build --file azure/bicep/main.bicep` |

---

## Còn tồn đọng
- Mới chuyển mỗi `product-svc` sang Bicep — `identity-svc`/`gateway-svc` (khi deploy) vẫn nên viết thêm `resource` block trong cùng `main.bicep` (hoặc tách module riêng), tận dụng lại `kv`/`env` đã khai.
- CI/CD (`deploy-product-svc.yml`) vẫn giữ nguyên `az containerapp update --image` cho deploy code thường ngày — **không** đổi sang gọi Bicep mỗi lần push, vì tần suất đổi code (theo giờ) khác hẳn tần suất đổi hạ tầng (theo tuần/tháng). Chỉ chạy `main.bicep` khi chủ động đổi config/secret/scale.
- `DeployTest__Marker` trong `main.bicep` chỉ để thực nghiệm Phần 5 — nên xoá khi không cần nữa (không hại gì nếu để quên, nhưng là rác).
