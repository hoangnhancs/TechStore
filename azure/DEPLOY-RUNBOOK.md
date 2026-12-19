# TechStore — Runbook dựng lại toàn bộ trên Azure (từ trống đến chạy)

Mục đích của file này: sau khi xóa sạch resource group, đọc từ trên xuống dưới là dựng lại được **toàn bộ** hệ thống, và hiểu **vì sao** từng lệnh tồn tại. Có 3 phần:

1. **Bức tranh tổng thể** (mục 0) — các mảnh ghép và thứ tự.
2. **Các bước chi tiết** (mục 1–9) — lệnh nào, tham số nào, tác dụng gì.
3. **Lỗi đã gặp & cách điều tra** (mục 10–11) — triệu chứng → nguyên nhân → cách tìm ra → cách sửa.

> Quy ước: lệnh `az` do **mình tự chạy** (Claude không chạy lệnh Azure). Tên resource dưới đây là tên đang dùng thật.
> Mục nào đã kiểm chứng chạy thật, mục nào **chưa kiểm chứng**, được ghi rõ (xem mục 12).

Các note chi tiết hơn từng mảng nằm ở: `DEPLOY-NOTES-KEYVAULT.md`, `DEPLOY-NOTES-BLOB-STORAGE.md`, `DEPLOY-NOTES-POSTGRES-FLEXIBLE.md`, `DEPLOY-NOTES-BICEP.md`, `DEPLOY-NOTES-IDENTITY.md`.

---

## 0. Bức tranh tổng thể

### 0.1. Có những gì

```
                          Internet
                             │
   Stripe ──webhook──►  api.ec.io.vn  (CNAME ở Nhân Hòa → gateway-svc)
   Trình duyệt ───────►      │
                             ▼
   ┌───────────────────── Container Apps Environment: techstore-env ─────────────────────┐
   │  gateway-svc (YARP, ingress PUBLIC)  ──HTTP──►  cart/order/payment/... (ingress NỘI BỘ)│
   │        │                                                                              │
   │        └─ cart-svc ──gRPC 7777──► product-svc      (các gRPC khác: 7778/7779/7780)    │
   │  contact-svc (ingress PUBLIC, frontend gọi thẳng)      vector-svc (nội bộ, Python)    │
   └──────────────────────────────────────────────────────────────────────────────────────┘
        │ kéo image (AcrPull)              │ đọc secret (Key Vault Secrets User)
        ▼                                  ▼
   ACR: techstoreacr                  Key Vault: techstore-kv-demo
   (chứa 14 image)                    (chứa mọi connection string / key)
                                           │
   Dữ liệu ngoài app:  Postgres Azure techstore-pg-db (db review, voucher)
                       Blob Storage techstorenhan2026 (container review-images)
                       Neon (các DB Postgres còn lại) · Mongo Atlas · CloudAMQP (RabbitMQ) · Stripe
```

### 0.2. Chia hai nhóm: "tạo tay" và "Bicep"

| Nhóm | Gồm | Vì sao |
|---|---|---|
| **Tạo tay bằng `az` (làm 1 lần)** | Resource group, Postgres, Blob Storage, Key Vault (+ secret), DNS ở Nhân Hòa, managed certificate cho domain | Chứa **dữ liệu / bí mật**, không muốn Bicep deploy lại làm hỏng hoặc ghi đè. Một số không khai báo Bicep được (cert lần đầu). |
| **`infra.bicep`** (chạy 1 lần, ít khi đổi) | Log Analytics, Container Apps Environment, ACR, Managed Identity + 2 role assignment | Hạ tầng "khung", không có logic app. |
| **`main.bicep` + `modules/containerapp.bicep`** (chạy mỗi lần deploy) | 14 Container App | Thay đổi thường xuyên (đổi image tag, biến môi trường, số replica). |

### 0.3. Thứ tự dựng lại (checklist tóm tắt)

```
1.  az login + chọn subscription + đăng ký resource provider      (mục 1)
2.  Tạo resource group techstore-rg                                (mục 1)
3.  Key Vault (purge/recover nếu tên đang bị giữ) + quyền cho mình (mục 2.3)
4.  Postgres Flexible Server + db review/voucher + firewall        (mục 2.1)
5.  Blob Storage + container review-images                         (mục 2.2)
6.  Nạp secret lên Key Vault: setup-keyvault-secrets.ps1           (mục 2.4)
7.  infra.bicep  (env, ACR, identity, role)                        (mục 3)
8.  OIDC cho GitHub Actions: setup-github-oidc.ps1                 (mục 6)
9.  build-push-all.ps1  → đẩy 14 image vào ACR                     (mục 4)
10. main.bicep  → tạo 14 Container App (lần đầu: KHÔNG gắn domain) (mục 5)
11. DNS + hostname add/bind → có managed cert                      (mục 7)
12. Bật gatewayCustomDomain trong bicep, deploy lại                (mục 7.4)
13. Stripe webhook                                                 (mục 8)
14. Kiểm tra health                                                (mục 9)
```

---

## 1. Chuẩn bị chung

```powershell
az login
az account show --query "{sub:id, name:name, tenant:tenantId}" -o json    # xem đang ở subscription nào
az account set --subscription "<id hoặc tên>"                              # nếu có nhiều subscription
```
- `az login` mở trình duyệt đăng nhập; từ đây mọi lệnh `az` chạy **với tư cách tài khoản của mình** (xem `DEPLOY-NOTES-IDENTITY.md`, mục "3 danh tính").
- `az account show` để chắc chắn deploy đúng subscription (deploy nhầm subscription là lỗi rất khó nhận ra).

**Đăng ký resource provider** (subscription mới/cũ chưa dùng dịch vụ nào thì chưa đăng ký):
```powershell
foreach ($ns in "Microsoft.App","Microsoft.OperationalInsights","Microsoft.ContainerRegistry",
                "Microsoft.KeyVault","Microsoft.Storage","Microsoft.DBforPostgreSQL","Microsoft.ManagedIdentity") {
    az provider register --namespace $ns --wait
}
```
- `--wait` bắt buộc: thiếu thì lệnh tạo resource chạy ngay sau đó trước khi đăng ký xong, báo lỗi khó hiểu (bài học từ ACR).
- Kiểm tra: `az provider show --namespace Microsoft.App --query registrationState -o tsv` → `Registered`.

**Tạo resource group:**
```powershell
az group create --name techstore-rg --location southeastasia
```
- Resource group là "thùng chứa": xóa thùng = xóa sạch mọi thứ bên trong (`az group delete --name techstore-rg --yes`). Dự án dùng **một** RG duy nhất cho gọn.
- `--location` chỉ là nơi lưu metadata của RG; mỗi resource bên trong tự chọn region riêng (Postgres hiện ở `eastasia`, phần còn lại `southeastasia`).

---

## 2. Dữ liệu và bí mật (tạo tay)

### 2.1. Postgres Flexible Server (`techstore-pg-db`)

```powershell
az postgres flexible-server create `
  --resource-group techstore-rg `
  --name techstore-pg-db `
  --location eastasia `
  --admin-user <admin> `
  --admin-password "<mật khẩu mạnh>" `
  --sku-name Standard_B1ms `
  --tier Burstable `
  --storage-size 32 `
  --version 16 `
  --public-access <IP-máy-mình>
```
| Tham số | Tác dụng |
|---|---|
| `--name` | Tên server, **duy nhất toàn Azure**; thành host `techstore-pg-db.postgres.database.azure.com`. |
| `--sku-name Standard_B1ms` + `--tier Burstable` | Cỡ máy rẻ nhất, hợp việc học/demo. |
| `--storage-size 32` | GB đĩa. |
| `--version 16` | Phiên bản Postgres. |
| `--public-access <IP>` | Mở firewall **chỉ cho đúng IP đó**. Lấy IP: `Invoke-RestMethod https://api.ipify.org`. |

> PowerShell nối dòng bằng dấu backtick `` ` ``, **không** phải `\` (lỗi: `Missing expression after unary operator '--'`).

**Tạo database** (database nằm *bên trong* server; portal không liệt kê ở mức resource group, phải vào server → Settings → Databases):
```powershell
az postgres flexible-server db create --resource-group techstore-rg --server-name techstore-pg-db --name review
az postgres flexible-server db create --resource-group techstore-rg --server-name techstore-pg-db --name voucher
```
> Flag là `--name` (không phải `--database-name`; lệnh `show-connection-string` mới dùng `--database-name`).

**Firewall cho Container Apps** (BẮT BUỘC, dễ quên):
```powershell
az postgres flexible-server firewall-rule create -g techstore-rg `
  -s techstore-pg-db `
  -n AllowAzureServices `
  --start-ip-address 0.0.0.0 --end-ip-address 0.0.0.0
```
> **Cú pháp phụ thuộc phiên bản CLI.** Bản CLI đang dùng: `-s/--server-name` = tên **server**, `-n/--name` = tên **rule**, và **không có** `--rule-name` (lệnh cũ `-n <server> --rule-name ...` báo `unrecognized arguments: --rule-name` hoặc `--server-name is required`). Gặp lỗi tham số thì xem `az postgres flexible-server firewall-rule create -h`.
- Quy ước của Azure: dải `0.0.0.0–0.0.0.0` nghĩa là "cho phép mọi dịch vụ **bên trong Azure**" (không phải cả internet). Container App không có IP cố định nên cần cái này, nếu không review-svc/voucher-svc báo lỗi kết nối DB khi chạy trên Azure dù chạy local vẫn ổn (vì IP máy mình đã được mở).
- Nếu đổi mạng, IP máy đổi → thêm rule mới. Xem các rule hiện có: `az postgres flexible-server firewall-rule list -g techstore-rg -n techstore-pg-db -o table` (nếu bản CLI báo sai tham số, đổi `-n` thành `-s`, xem `-h`).
- **Đã gặp thật khi dựng lại (lỗi 20):** `--public-access <IP-máy-mình>` ở lệnh `create` chỉ mở cho máy mình; thiếu rule này thì app trên Azure bị timeout `Failed to connect to <ip>:5432`, migration không chạy được, kéo theo `relation "OutboxState" does not exist`. Sau khi tạo rule và **restart review-svc**, log hiện `CREATE TABLE "OutboxState"` và hết lỗi. Rule có thể mất vài chục giây mới có hiệu lực.

Connection string dạng Npgsql (đặt vào Key Vault, mục 2.4):
```
Host=techstore-pg-db.postgres.database.azure.com;Database=review;Port=5432;Username=<admin>;Password=<mật khẩu>;Ssl Mode=Require;Trust Server Certificate=true
```
Xem dữ liệu: portal không có Data Explorer cho Postgres → dùng Navicat/psql (SSL bật + IP đã mở firewall).

### 2.2. Blob Storage (`techstorenhan2026`, container `review-images`)

```powershell
$ST = "techstorenhan2026"     # duy nhất toàn Azure, chỉ chữ thường + số
az storage account create -n $ST -g techstore-rg -l southeastasia --sku Standard_LRS --allow-blob-public-access true
$BLOB = az storage account show-connection-string -n $ST -g techstore-rg --query connectionString -o tsv
az storage container create -n review-images --public-access blob --connection-string $BLOB
```
| Tham số | Tác dụng |
|---|---|
| `--sku Standard_LRS` | Lưu 3 bản trong 1 datacenter, rẻ nhất. |
| `--allow-blob-public-access true` | Công tắc **cấp account**: *cho phép* có container public. Mặc định tắt. |
| `--public-access blob` | Công tắc **cấp container**: container này đọc công khai theo URL (không liệt kê được file). |
- Phải bật **cả hai** lớp thì trình duyệt mới tải được ảnh bằng URL trần. Upload/xóa vẫn cần connection string.
- Bẫy: `az storage container create` trả `{"created": false}` **không phải "đã tồn tại"** mà có thể là thất bại âm thầm khi account chưa bật `allowBlobPublicAccess`. Luôn verify bằng `az storage container list --connection-string $BLOB -o json`.

### 2.3. Key Vault (`techstore-kv-demo`)

```powershell
az keyvault create --name techstore-kv-demo --resource-group techstore-rg --location southeastasia --enable-rbac-authorization true
$ME = az ad signed-in-user show --query id -o tsv
$KV = az keyvault show --name techstore-kv-demo --query id -o tsv
az role assignment create --assignee $ME --role "Key Vault Secrets Officer" --scope $KV
```
| Tham số | Tác dụng |
|---|---|
| `--enable-rbac-authorization true` | Phân quyền bằng role Azure (`az role assignment`) thay vì "access policy" kiểu cũ. App và mình đều được cấp quyền theo cách này. |
| `Key Vault Secrets Officer` (cho mình) | Quyền **ghi** secret. Phải cấp cho chính mình, kể cả khi mình là chủ subscription (quyền quản lý ≠ quyền đọc/ghi dữ liệu bên trong). Role có thể mất 1–2 phút mới có hiệu lực. |

**Sau khi xóa resource group, tên vault vẫn bị giữ** (soft-delete) → `az keyvault create` báo trùng tên. Hai lựa chọn:
```powershell
az keyvault list-deleted -o table
az keyvault purge   --name techstore-kv-demo    # xóa vĩnh viễn, secret cũ mất hẳn → rồi tạo mới
# hoặc
az keyvault recover --name techstore-kv-demo    # lấy lại cả secret cũ (chỉ khôi phục vào đúng RG cũ)
```
(`purge` có thể bị chặn nếu vault bật purge protection — lúc đó phải đợi hết thời gian lưu giữ hoặc đổi tên vault.)

### 2.4. Nạp secret lên Key Vault

```powershell
.\azure\setup-keyvault-secrets.ps1 -DryRun     # chỉ in tên secret sẽ tạo, không đụng Azure
.\azure\setup-keyvault-secrets.ps1             # chạy thật
```
Script đọc `server/*Service/.env` (đã gitignore) và tạo secret trên vault:
- **Quy tắc tên:** `<service>--Section--Key` (env `A__B` ↔ config `A:B`; Key Vault chỉ cho chữ, số, dấu `-` nên `__` đổi thành `--`). Giá trị giống nhau ở mọi service (Jwt key, RabbitMQ, Resend) gom thành `shared--...`.
- Ghi giá trị qua **file tạm UTF-8 không BOM** + `--file ... --encoding utf-8` vì truyền `--value` trực tiếp làm `az.cmd` cắt mất ký tự như `&`, `|`.
- Cuối cùng thêm dòng `KeyVaultUri=https://techstore-kv-demo.vault.azure.net/` vào từng `.env`, để chạy local cũng đọc từ vault.
- Bỏ qua (không phải secret, giữ trong `.env`/bicep): `KeyVaultUri`, `PhotoStorage__Provider`, `AzureBlobSettings__ContainerName`, `AllowedOrigin`, `Contact__RecipientEmail`.

**Thứ tự ưu tiên cấu hình trong app: `appsettings.json` < biến môi trường < Key Vault.** Key Vault được nạp **cuối** nên **ghi đè** `.env`. Hệ quả hay gặp: sửa `.env` mà app vẫn dùng giá trị cũ → phải sửa **secret trên Key Vault** (xem mục 10, lỗi 11). Sửa 1 secret:
```powershell
$tmp = New-TemporaryFile
[IO.File]::WriteAllText($tmp, "<giá trị mới>", (New-Object Text.UTF8Encoding $false))
az keyvault secret set --vault-name techstore-kv-demo --name "voucher--ConnectionStrings--DefaultConnection" --file $tmp --encoding utf-8
Remove-Item $tmp
```
Sau khi sửa secret, app đang chạy **chưa tự đọc lại** → restart revision.

---

## 3. `infra.bicep` — hạ tầng khung

```powershell
az deployment group create -g techstore-rg -f azure/bicep/infra.bicep
```
| Phần của lệnh | Tác dụng |
|---|---|
| `az deployment group create` | Triển khai một template Bicep vào **một resource group**. Idempotent: chạy lại chỉ cập nhật chỗ khác. |
| `-g techstore-rg` | RG đích. |
| `-f infra.bicep` | File template (CLI tự biên dịch Bicep → ARM JSON). |
| `-p file.bicepparam` hoặc `-p name=value` | Truyền tham số (ở đây dùng mặc định nên không cần). |

Nó tạo ra:

| Resource | Tên | Làm gì |
|---|---|---|
| Log Analytics workspace | `techstore-logs` | Nơi gom log mọi Container App (không phải Application Insights — Insights là tầng APM phân tích request/trace, **tách biệt**, chưa dùng). |
| Container Apps Environment | `techstore-env` | "Mạng + hạ tầng chung": các app trong đây gọi nhau bằng DNS nội bộ, chung log workspace, chung `defaultDomain`. Dùng workload profile **Consumption** (trả theo mức dùng, hỗ trợ scale-to-zero). |
| ACR | `techstoreacr` | Kho chứa image. SKU Basic, `adminUserEnabled: false` (không dùng user/password cổ điển). |
| User-Assigned Managed Identity | `techstore-apps-id` | "Tài khoản của máy" dùng **chung cho cả 14 app** để (a) kéo image từ ACR, (b) đọc Key Vault. |
| Role assignment **AcrPull** | identity → ACR | Cho identity quyền kéo image. |
| Role assignment **Key Vault Secrets User** | identity → Key Vault | Cho identity quyền đọc secret. |

Key Vault trong file chỉ khai báo kiểu `existing` (tham chiếu, không tạo).

### 3.1. Giải thích đời thường: hình dung nó như một tòa nhà văn phòng

Cứ tưởng tượng TechStore là **một công ty đang thuê văn phòng**. 14 Container App là 14 nhân viên. Khi đó:

| Resource trong `infra.bicep` | Ngoài đời thường nó giống gì | Thiếu nó thì sao |
|---|---|---|
| **Resource Group** `techstore-rg` | Cái **tòa nhà** chứa tất cả. Phá tòa nhà là mất hết đồ trong đó. | Không có chỗ để đặt gì cả. |
| **Container Apps Environment** `techstore-env` | **Tầng lầu / mạng nội bộ của văn phòng**: nhân viên cùng tầng gọi nhau bằng số nội bộ (`cart-svc`, `product-svc`…), dùng chung wifi, chung camera ghi hình. Ngoài đường chỉ vào được qua cửa lễ tân (ingress public). | Các app không có chỗ chạy chung và không gọi nhau được. |
| **Log Analytics** `techstore-logs` | **Camera + sổ nhật ký** của tầng lầu: ai vào, ai làm gì, ai ngất giữa chừng đều được ghi lại. Khi có chuyện mình xem lại băng. (Nó ghi "chuyện gì xảy ra", **không** tự phân tích "request nào chậm" — việc đó là của Application Insights, một dịch vụ khác, mình chưa dùng.) | App vẫn chạy nhưng khi lỗi mình **mù**, không có log nào để xem. |
| **ACR** (Container Registry) `techstoreacr` | **Kho hàng / thư viện** chứa các "bản sao đóng hộp" của từng nhân viên (image). Mỗi lần có phiên bản mới, đóng hộp rồi cất vào kho với nhãn `v1`, `v2`. Container App khi cần chạy thì ra kho **lấy hộp** về mở ra. Container App không tự biết viết code, chỉ biết lấy hộp từ kho. | Không có hộp để chạy → app không khởi động được. |
| **Managed Identity** `techstore-apps-id` | **Thẻ nhân viên** chung cho cả 14 người. Trên thẻ chỉ in "tôi là nhân viên TechStore", không có mật khẩu nào để bị lộ hay đánh rơi. Azure tự cấp và tự quản. | Mỗi app phải tự cầm mật khẩu để vào kho/két → phải nhét mật khẩu vào cấu hình, dễ lộ. |
| **Role assignment: AcrPull** | **Quyền trong thẻ: "được vào kho hàng lấy hộp"** (chỉ lấy, không được thêm/xóa hộp). | Có thẻ mà bảo vệ kho không cho vào → `ImagePullFail`, app không lên. |
| **Role assignment: Key Vault Secrets User** | **Quyền trong thẻ: "được mở két sắt đọc bí mật"** (chỉ đọc, không được sửa/xóa). | App khởi động, hỏi két sắt, bị từ chối `Forbidden` → không có connection string để chạy. |
| **Key Vault** `techstore-kv-demo` (không tạo trong file này) | **Két sắt** cất chìa khóa: mật khẩu database, khóa JWT, khóa Stripe. Nhân viên cầm thẻ có quyền thì mở két lấy ra dùng lúc khởi động, **không ai viết mật khẩu lên giấy dán màn hình** (tức là không nhét vào code/Git). | Phải để mật khẩu trong code hoặc cấu hình → lộ lên GitHub. |

**Tại sao role (quyền) lại tách ra thành một mục riêng?** Giống như tòa nhà: có **thẻ** (identity) chưa chắc đã được **vào phòng nào**. Việc "gán quyền" là bước bảo vệ nhìn danh sách rồi ghi: *"thẻ này được vào kho hàng, thẻ này được mở két"*. Hai dòng role assignment trong `infra.bicep` chính là hai dòng ghi chú đó. Quên dòng nào thì đúng chức năng đó hỏng (lỗi `ImagePullFail` hoặc `Forbidden`).

**Tại sao dùng một thẻ cho cả 14 nhân viên mà không phát 14 thẻ?** Cho gọn: 14 người cùng cần đúng hai quyền (lấy hộp, mở két) nên một thẻ đủ. Muốn phân quyền riêng (ví dụ chỉ payment mở được khóa Stripe) thì sau này phát thẻ riêng — đó là việc nâng cấp, chưa làm.

**Một ví dụ chạy trọn vẹn** (kể từ lúc mình bấm deploy):
1. Mình đóng hộp (`az acr build`) → hộp `gateway-svc:v2` nằm trong **kho** (ACR).
2. `main.bicep` nói với **tầng lầu** (Environment): "tạo nhân viên `gateway-svc`, giao cho cầm **thẻ** `techstore-apps-id`, bảo ra kho lấy hộp `v2`".
3. Bảo vệ kho nhìn thẻ → có quyền **AcrPull** → cho lấy hộp. Nhân viên mở hộp, bắt đầu làm việc.
4. Nhân viên cần chuỗi kết nối database → đưa thẻ tới **két sắt** (Key Vault) → có quyền **Secrets User** → đọc được → kết nối DB, chạy bình thường.
5. Suốt quá trình, mọi thứ xảy ra đều được **camera** (Log Analytics) ghi lại để mình xem khi có chuyện.

Hai lần gặp lỗi đúng theo hình ảnh này: `MANIFEST_UNKNOWN` = nhân viên ra kho nhưng **hộp `v2` chưa ai cất vào** (mục 10, lỗi 7); `RoleDefinitionDoesNotExist` = ghi nhầm **mã số quyền** trong sổ của bảo vệ nên Azure không hiểu quyền nào (mục 10, lỗi 1).

**Vì sao cần identity riêng:** container chạy **không có session `az login`**. App cần một danh tính do Azure cấp để chứng minh "tôi được phép đọc vault / kéo image". Gắn identity này vào app, đặt biến `AZURE_CLIENT_ID=<clientId của identity>` để `DefaultAzureCredential` trong code biết dùng identity nào (cần vì là *User-Assigned*, có thể có nhiều).

Output hữu ích: `acrLoginServer`, `environmentDefaultDomain`, `identityClientId`. Xem lại bằng `az deployment group show -g techstore-rg -n infra --query properties.outputs`.

**Lỗi đã gặp ở bước này:** `RoleDefinitionDoesNotExist` (xem mục 10, lỗi 1).

---

## 4. Build và push image

### 4.1. Khái niệm

- **Image** = gói đóng sẵn (code đã build + runtime). Container App không build code, chỉ **kéo (pull)** image từ registry rồi chạy.
- **Push** = đẩy image lên registry (ACR); **pull** = kéo xuống. Container App pull bằng managed identity (AcrPull) — mình không phải login.
- **Tag** (`v1`, `v2`) = nhãn phiên bản. App chạy `techstoreacr.azurecr.io/gateway-svc:v2`. **Tag không tồn tại ⇒ pull thất bại ⇒ revision không lên được** (lỗi 7).

### 4.2. `az acr build` — build ngay trên Azure

```powershell
az acr build --registry techstoreacr --image gateway-svc:v2 --file server/GatewayService/Dockerfile .
```
| Tham số | Tác dụng |
|---|---|
| `--registry techstoreacr` | ACR đích. |
| `--image gateway-svc:v2` | Tên:tag image sẽ tạo. Tên image **phải trùng tên Container App** (`gateway-svc`) vì bicep ghép `.../<tên app>:<tag>`. |
| `--file server/GatewayService/Dockerfile` | Dockerfile dùng để build. |
| `.` (dấu chấm cuối) | **Context build = thư mục gốc repo**. Bắt buộc là gốc repo vì Dockerfile `COPY` cả `server/BuildingBlocks`, `server/PhotoService`… ngoài thư mục service. Chạy từ thư mục khác → "file not found". |

- `az acr build` dùng **ACR Tasks**: nén context, upload lên Azure, build + push ở đó. Không cần Docker trên máy. **Chưa kiểm chứng** subscription cho phép ACR Tasks (build gateway lần chạy thật vẫn đang chờ xác nhận); nếu bị từ chối thì fallback: `az acr login --name techstoreacr` rồi `docker build` + `docker push`.
- `--no-logs` (đã bỏ khỏi script): không chờ/hiện log → lỗi build bị che. Không nên dùng.

### 4.3. `build-push-all.ps1`

```powershell
.\azure\build-push-all.ps1                            # build cả 14 image, tag v1
.\azure\build-push-all.ps1 -Only gateway -Tag v2      # build 1 service (nhận cả "gateway" lẫn "gateway-svc")
```
| Tham số | Tác dụng |
|---|---|
| `-Registry` | Mặc định `techstoreacr`. |
| `-Tag` | Tag cho **tất cả** image đang build. |
| `-Only` | Danh sách service cần build; bỏ trống = tất cả. |

Script có một bảng `tên image → thư mục Dockerfile` và gọi `az acr build` cho từng cái. Sau mỗi lần chạy **phải kiểm tra tag thật sự tồn tại**:
```powershell
az acr repository show-tags -n techstoreacr --repository gateway-svc -o tsv
```
(`az acr repository list` chỉ liệt kê **tên repo**, không cho biết tag nào có — đã từng bị đánh lừa vì lệnh này.)

---

## 5. `main.bicep` + `modules/containerapp.bicep` — 14 Container App

```powershell
az deployment group what-if -g techstore-rg -f azure/bicep/main.bicep -p azure/bicep/main.bicepparam   # xem trước
az deployment group create  -g techstore-rg -f azure/bicep/main.bicep -p azure/bicep/main.bicepparam   # deploy thật
```
- `what-if` **chỉ liệt kê** thay đổi sẽ xảy ra, không tạo gì. Dòng cuối kiểu "14 to create" là của what-if, **chưa phải đã deploy** (đã từng nhầm).
- Đặt `$env:CONTACT_RECIPIENT_EMAIL='...'` trước khi chạy (email nhận form liên hệ, không commit vào repo).

### 5.1. `main.bicepparam`

```bicep
using 'main.bicep'
param defaultImageTag = 'v1'
param imageTags = {
  'gateway-svc': 'v2'        // KEY PHẢI LÀ TÊN APP ĐẦY ĐỦ (có -svc)
}
param clientAppUrl = 'https://shop.ec.io.vn'
param contactRecipientEmail = readEnvironmentVariable('CONTACT_RECIPIENT_EMAIL', '')
```
- App nào không có trong `imageTags` dùng `defaultImageTag`.
- **Bẫy:** ghi `gateway: 'v2'` (thiếu `-svc`) → Bicep không tìm thấy key, **im lặng** dùng `v1`. Không có cảnh báo (lỗi 5).
- `.bicepparam` bị gitignore (có thể chứa giá trị riêng); bản mẫu tracked là `main.bicepparam.example`. `check-imagetag.ps1` in ra block `imageTags` từ image đang chạy thật.
- Không còn param secret nào: mọi bí mật nằm ở Key Vault.

### 5.2. `main.bicep` làm gì

1. Khai báo tham chiếu `existing`: Key Vault, Container Apps Environment, ACR, Managed Identity (đã tạo ở bước 3).
2. `commonEnv`: biến môi trường **chung** cho mọi service .NET:
   - `ASPNETCORE_ENVIRONMENT=Docker`
   - `KeyVaultUri=https://techstore-kv-demo.vault.azure.net/`
   - `AZURE_CLIENT_ID=<clientId identity>` (để `DefaultAzureCredential` chọn đúng identity)
   - `Jwt__Issuer/Audience` (hiện vẫn là `https://localhost:...`; mọi service phải giống nhau; nên đổi sang domain thật sau).
3. Mảng `services` — mỗi phần tử: `name`, `port` (cổng app listen), `grpc` (cổng gRPC nếu có), `min` (min replica), `cpu/memory`, `external`, `customDomain`, `env` (biến riêng).
4. Vòng lặp `module apps '...' = [for s in services: {...}]` gọi module cho từng app, truyền tham số.
5. Module `vector` riêng (Python, 1 vCPU/2Gi, không dùng Key Vault).
6. Output `gatewayUrl`, `contactUrl`.

**Địa chỉ giữa các app (quan trọng):**
- HTTP nội bộ: `https://<app>.internal.<defaultDomain>` (cổng 443 → `targetPort`). Gateway (YARP) dùng địa chỉ này cho 11 cluster.
- gRPC: `http://<app>:<grpcPort>` (hiện là tên ngắn; xem mục 12 — chưa kiểm chứng chạy được).
- `<defaultDomain>` chỉ biết lúc deploy mà Bicep không cho dùng giá trị đó trong `for` (lỗi BCP178) → dùng token `__DOMAIN__` trong `main.bicep`, module thay bằng `defaultDomain` thật bằng `replace()`.

**`min` (số replica tối thiểu) — vì sao quan trọng:**
- `0` = scale-to-zero: rẻ, nhưng **cold start** (request đầu chậm/lỗi) và **không tự thức dậy khi có tin RabbitMQ**.
- Service có consumer RabbitMQ (Product, Search, Order, Payment, Notification, Recommendation, Voucher) → `min: 1`.
- Cart đặt `min: 1` vì nằm trên đường tải mọi trang (`/basket`). Gateway hiện vẫn `min: 0` (**cân nhắc đặt 1**: nó là cửa vào duy nhất).
- App `min: 0` đang ngủ thì `az containerapp logs show/exec` báo `Could not find a replica` — bình thường, không phải hỏng.

### 5.3. `modules/containerapp.bicep` — khuôn dùng chung

Một "khuôn" tạo 1 Container App; `main.bicep` gọi 14 lần với tham số khác nhau.

| Tham số | Ý nghĩa |
|---|---|
| `name`, `location`, `environmentId` | Tên app, region, environment chứa nó. |
| `image`, `acrServer` | Image đầy đủ + địa chỉ ACR. Khối `registries` dùng `identity: identityId` → kéo image bằng managed identity (không password). |
| `identityId` | Gắn User-Assigned Identity vào app. |
| `targetPort` | Cổng app thực sự listen (phải khớp `ASPNETCORE_URLS`/Dockerfile, nếu sai thì Envoy không tới được app). |
| `external` | `true` = có URL công khai. Chỉ gateway và contact. Còn lại `false` (chỉ gọi được từ trong environment). |
| `grpcPort` | Nếu > 0: thêm `additionalPortMappings` (`external:false`, `targetPort`, `exposedPort` = cùng số) để mở thêm cổng gRPC. |
| `minReplicas` / `maxReplicas` | Scale. Max = 1 (demo, tránh tốn tiền). |
| `cpu` / `memory` | Consumption chỉ nhận tổ hợp: 0.25/0.5Gi, 0.5/1Gi, 0.75/1.5Gi, 1/2Gi… |
| `domain` | `defaultDomain`, dùng để thay `__DOMAIN__`. |
| `customDomainName` / `certificateName` | Gắn domain tùy chỉnh + managed cert vào ingress (mục 7). |
| `env` | Mảng `{name,value}`; sau khi `replace('__DOMAIN__', domain)` thành biến môi trường container. |

Một số thuộc tính cấu hình đáng nhớ:
- `activeRevisionsMode: 'Single'` — chỉ một revision nhận traffic.
- `workloadProfileName: 'Consumption'`.
- `transport: 'auto'` — ingress tự nhận HTTP/1.1 hoặc HTTP/2.

### 5.4. Revision — khái niệm cần hiểu để debug

- Mỗi khi **template** của app đổi (image, env, scale, probe…) Azure tạo **revision mới**. Đổi cấu hình ingress thuần túy có thể chỉ cập nhật revision hiện tại (log: *"No new revision was provisioned"*).
- Chế độ Single: traffic chuyển sang revision mới **chỉ khi nó khỏe**. Nếu revision mới `ActivationFailed`, traffic **ở lại revision cũ** → hệ thống vẫn trả lời, nhưng là **bản cũ** (lỗi 7).
- `az containerapp show ... template.containers[0].image` chỉ cho biết **cấu hình mong muốn**, không phải image đang chạy thật. Muốn biết thật: `revision list` (xem `Traffic`, `Health`, `Running`).
- `logs show` và `exec` nhắm vào **revision mới nhất** → nếu revision đó hỏng/ngủ thì báo `Could not find a replica` dù hệ thống vẫn phục vụ từ revision cũ.
- **Deploy Bicep ghi đè cả khối `ingress`.** Mọi thứ cấu hình tay bằng CLI trên ingress (như domain tùy chỉnh) sẽ **bị gỡ** nếu không khai báo trong Bicep (lỗi 6).

### 5.5. Giải thích đời thường cho các khái niệm trong `containerapp.bicep` (vẫn theo hình ảnh tòa nhà văn phòng)

| Khái niệm | Hình dung đời thường |
|---|---|
| **Container App** | Một **nhân viên** làm đúng một việc (giỏ hàng, thanh toán…). |
| **Image + tag** (`gateway-svc:v2`) | **Hộp đóng sẵn** của nhân viên và **nhãn phiên bản** dán trên hộp. Nhân viên được giao việc bằng cách "mở hộp số `v2`". Nhãn không có trong kho thì không có gì để mở. |
| **Ingress external / internal** | **Cửa đón khách**. `external: true` = nhân viên ngồi ở **quầy lễ tân**, khách ngoài đường vào gặp được (gateway, contact). `external: false` = nhân viên ngồi **phòng trong**, chỉ đồng nghiệp cùng tầng gọi được. Gateway là lễ tân: khách chỉ nói chuyện với gateway, gateway chuyển việc vào phòng trong. |
| **targetPort** | **Số cửa của phòng**. Nếu nhân viên ngồi cửa 5004 mà mình ghi 5001 thì người tới gõ nhầm cửa, không ai mở. |
| **gRPC / `additionalPortMappings`** | **Đường dây nóng riêng** giữa hai nhân viên (cart hỏi product "sản phẩm này giá bao nhiêu?"), ngoài cửa chính. Mỗi đường dây nóng cần **số máy lẻ** riêng (7777, 7778…), không được trùng nhau trong cả tầng. Lỗi `DeadlineExceeded` = nhấc máy gọi nhưng **không ai bắt máy** sau 5 giây. |
| **minReplicas = 0 (scale-to-zero)** | Nhân viên **về nhà khi không có khách**, tiết kiệm lương. Khách tới thì gọi nhân viên đi làm lại — mất thời gian **ra khỏi nhà, đi tới công ty** (cold start), khách đầu tiên phải chờ lâu, có khi bỏ về (lỗi 500/504 đầu tiên). Nhân viên nhận **tin nhắn RabbitMQ** thì phải **ngồi sẵn** (`min: 1`) vì tin nhắn không biết gọi ai dậy. |
| **Revision** | Mỗi lần mình đổi hộp/cấu hình là Azure **thuê một nhân viên mới** làm theo bản mới. Nhân viên cũ **chưa nghỉ ngay**: Azure đợi người mới **làm thử, báo khỏe** rồi mới chuyển khách sang. Nếu người mới ốm (`ActivationFailed`) thì khách **vẫn gặp người cũ** — nên hệ thống trông như vẫn chạy nhưng là **bản cũ** (lỗi 7). Vì thế đừng chỉ nhìn "đã deploy", phải xem nhân viên mới có vào làm được không (`revision list`). |
| **Deploy Bicep ghi đè ingress** | Mỗi lần dán lại **bảng chỉ dẫn ở cửa**, Azure thay **toàn bộ tờ cũ** bằng tờ mới theo file. Dòng "khách đến `api.ec.io.vn` thì vào đây" mà mình viết tay thêm bằng bút lúc trước sẽ **biến mất** nếu tờ mới không có dòng đó. Phải in dòng đó vào **file gốc** (`customDomains` trong bicep) để lần sau không mất. |
| **Domain + cert** | **Biển hiệu công ty** (`api.ec.io.vn`) kèm **giấy phép kinh doanh** (cert HTTPS). DNS ở Nhân Hòa là **danh bạ**: ghi "tên này → địa chỉ gateway". Record `asuid` là tờ giấy chứng minh "tôi mới là chủ biển hiệu này". |
| **Webhook Stripe** | **Người đưa thư của ngân hàng**: khi có khoản tiền chuyển, Stripe tự tới gõ cửa `api.ec.io.vn/webhook/stripe` báo "đơn này trả tiền rồi". **Chữ ký (`whsec_`)** là con dấu trên phong bì để mình biết thư thật chứ không phải ai đó giả mạo. Gateway chuyển phong bì vào phòng payment. Destination `Disabled` = người đưa thư bị **cấm tới**, thư cứ thế bị giữ. |

---

## 6. OIDC cho GitHub Actions

```powershell
.\azure\setup-github-oidc.ps1       # idempotent: có rồi thì bỏ qua, thiếu thì tạo
```
Ba "danh tính" khác nhau (chi tiết ở `DEPLOY-NOTES-IDENTITY.md`): tài khoản `az login` của mình; app OIDC `techstore-github-actions` (cho CI); managed identity `techstore-apps-id` (cho app chạy).

Script làm 4 việc:
1. Tìm/tạo **App registration** `techstore-github-actions` (ở Microsoft Entra, cấp tenant → **vẫn còn sau khi xóa RG**).
2. Tìm/tạo **Service Principal** cho app đó.
3. Gán role **Contributor** trên `techstore-rg` (đây là thứ **bị mất** khi xóa RG, vì role gắn vào scope của RG).
4. Tạo **federated credential** `github-main` với `subject = repo:hoangnhancs/TechStore:ref:refs/heads/main` — nghĩa là "chỉ workflow chạy trên nhánh `main` của repo này mới được đổi token GitHub lấy token Azure", **không cần lưu password nào**.

Rồi in 3 giá trị đặt vào GitHub → Settings → Secrets → Actions: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (không phải bí mật cao, nhưng đặt dạng secret cho gọn). Nếu app được dùng lại thì giá trị cũ vẫn đúng.

**Chưa kiểm chứng:** role Contributor có đủ để `docker push` vào ACR khi `adminUserEnabled:false` hay không (có thể cần thêm role **AcrPush**). Hiện chỉ 4 service có workflow CI; 10 service còn lại chưa có.

---

## 7. Domain tùy chỉnh `api.ec.io.vn` cho gateway

DNS của `ec.io.vn` quản lý ở **Nhân Hòa**. Gateway cần 2 record:

| Loại | Tên | Giá trị | Mục đích |
|---|---|---|---|
| `CNAME` | `api` | `<fqdn gateway>` (vd `gateway-svc.<defaultDomain>`) | Đưa traffic từ `api.ec.io.vn` tới gateway |
| `TXT` | `asuid.api` | `<customDomainVerificationId>` | Chứng minh mình sở hữu domain (Azure kiểm tra khi cấp cert) |

**Khi dựng lại môi trường, `defaultDomain` đổi** (ví dụ `jollycoast-…` → `ashydune-…`) và `verificationId` cũng đổi → **phải sửa cả hai record**. Record cũ trỏ vào môi trường đã xóa là lý do webhook/API fail sau khi xóa RG.

### 7.1. Lấy giá trị

```powershell
az containerapp show -g techstore-rg -n gateway-svc `
  --query "{fqdn:properties.configuration.ingress.fqdn, verifyId:properties.customDomainVerificationId}" -o json
```

### 7.2. Kiểm tra DNS đã cập nhật

```powershell
nslookup -type=CNAME api.ec.io.vn
nslookup -type=TXT   asuid.api.ec.io.vn
```
TTL 5 phút ⇒ có thể chờ vài phút.

### 7.3. Gắn domain + cấp cert (làm tay, một lần)

**Cách khuyến nghị: tạo cert với TÊN CỐ ĐỊNH (`api-ec-io-vn`) rồi gắn vào hostname.**

```powershell
az containerapp hostname add -g techstore-rg -n gateway-svc --hostname api.ec.io.vn
az containerapp env certificate create -g techstore-rg -n techstore-env `
  --hostname api.ec.io.vn --certificate-name api-ec-io-vn --validation-method CNAME
az containerapp hostname bind -g techstore-rg -n gateway-svc --environment techstore-env `
  --hostname api.ec.io.vn --certificate api-ec-io-vn
```
- `hostname add`: khai báo hostname cho app (chưa có cert).
- `env certificate create --certificate-name`: tạo **managed certificate** miễn phí (xác thực qua CNAME) với tên mình đặt. Mất 1–2 phút.
- `hostname bind --certificate`: **chỉ gắn** cert có sẵn vào hostname, không tạo cert mới. Kết quả có `bindingType: SniEnabled`.
- Cert là resource của **environment**. Xem: `az containerapp env certificate list -g techstore-rg -n techstore-env -o table`.
- Nếu `certificate create` báo `Certificate name 'api-ec-io-vn' is not available`: chạy `certificate list`. Cert đã có và `Succeeded` thì **bỏ qua `create`, chạy thẳng `bind`** (đã làm thế và chạy được). Cert `Failed`/`Pending` thì `az containerapp env certificate delete ... --certificate api-ec-io-vn` rồi tạo lại.

**Vì sao nên đặt tên cố định:** nếu chỉ chạy `hostname bind --validation-method CNAME` (không tạo cert trước), CLI **tự sinh tên ngẫu nhiên** dạng `mc-<env>-<domain>-<số>` (vd `...-8560`), số này đổi mỗi lần tạo lại. Tên cố định giúp tham số trong Bicep không phải sửa mỗi lần dựng lại.

### 7.4. Đưa domain vào Bicep để deploy không làm mất

`main.bicep` có 2 param: `gatewayCustomDomain` (mặc định `api.ec.io.vn`) và `gatewayCertificateName` (mặc định `mc-techstore-env-api-ec-io-vn-8560`, **tên cert của môi trường cũ**). Module dùng chúng dựng `customDomains` với `certificateId = <environmentId>/managedCertificates/<tên cert>`.

> **Bicep không tạo cert, chỉ tham chiếu theo tên.** Tên đó phải đang tồn tại trong Environment lúc deploy. Cert là resource của Environment ⇒ **xóa RG là mất cert**. Sau khi dựng lại, mặc định `...-8560` trỏ vào cert không còn ⇒ lỗi `CertificateNotFound` (lỗi 17), dù mình không sửa file nào.

⚠️ **Thứ tự khi dựng lại từ đầu:** cert chưa tồn tại thì template tham chiếu cert sẽ lỗi. Vì vậy:
1. Lần deploy `main.bicep` đầu tiên: đặt `param gatewayCustomDomain = ''` trong `main.bicepparam` (không gắn domain; chuỗi rỗng ⇒ module bỏ qua `customDomains`).
2. Làm mục 7.1–7.3 để có cert (tên cố định `api-ec-io-vn`).
3. **Xóa** dòng `gatewayCustomDomain = ''` (để mặc định `api.ec.io.vn` có hiệu lực) và thêm `param gatewayCertificateName = 'api-ec-io-vn'` trong `main.bicepparam`, rồi deploy lại. Thiếu dòng `gatewayCertificateName` ⇒ Bicep dùng tên mặc định cũ ⇒ `CertificateNotFound`. Quên xóa `= ''` ⇒ mỗi lần deploy gỡ domain.
   - Muốn khỏi khai báo ở `main.bicepparam`: đổi mặc định `gatewayCertificateName` trong `main.bicep` thành `'api-ec-io-vn'`.

(Các bước 7.1–7.3 và `bind --certificate` đã chạy thật. Bước 3 (deploy lại có domain) chưa xác nhận kết quả; việc Bicep gỡ domain khi không khai báo và lỗi `CertificateNotFound` đã gặp thật.)

---

## 8. Stripe webhook

Luồng: Stripe → `https://api.ec.io.vn/webhook/stripe` → gateway (route `payment-webhook`, `POST`, **không đổi path**) → payment-svc (`[HttpPost("~/webhook/stripe")]`, dấu `~` bỏ prefix `api/payment`).

Các bước:
1. Gateway phải chạy image có route `payment-webhook` trong `server/GatewayService/appsettings.json`.
2. Stripe Dashboard (**Test mode**) → Developers → Workbench → Webhooks → destination `techstore-stripe-webhook`:
   - URL: `https://api.ec.io.vn/webhook/stripe`
   - Events: `payment_intent.succeeded`, `payment_intent.payment_failed` (code chỉ xử lý 2 event này).
   - Trạng thái phải là **Enabled** (destination `Disabled` không nhận event mới).
3. Lấy **Signing secret** (`whsec_…`) của destination (Reveal) → đặt vào Key Vault secret `payment--StripeSettings--WebhookSecret` → **restart payment-svc** (app chỉ đọc Key Vault lúc khởi động). Đã làm thật theo cách: sửa dòng `StripeSettings__WebhookSecret` trong `server/PaymentService/.env` rồi chạy `.\azure\setup-keyvault-secrets.ps1` (ghi đè cả vault, chấp nhận được vì chưa từng sửa tay secret nào trên vault). Nếu chỉ muốn đổi **một** secret thì dùng `az keyvault secret set --file` như ở mục 2.4, tránh ghi đè cả vault.
   - ⚠️ Đừng dán `whsec_` vào chat/Git. Lỡ lộ thì bấm **Roll secret** trên Stripe rồi nạp lại.
   - Nếu `.env` đang giữ `whsec_` của `stripe listen` (local), Key Vault cũng sẽ giữ cái đó → webhook thật bị `400 signature verification failed` (lỗi 16).
4. Kiểm tra route sống: `curl.exe -i -X POST https://api.ec.io.vn/webhook/stripe -H "Content-Type: application/json" -d "{}"` ⇒ mong đợi **400** (sai chữ ký). **404** = gateway chưa có route (hoặc chạy revision cũ); **5xx** = payment chưa chạy.
5. Stripe → **Event deliveries** → **Resend** để thử lại. Xem log: `az containerapp logs show -g techstore-rg -n payment-svc --tail 50`.

Lưu ý:
- Secret `whsec_` của `stripe listen` (local) **khác** secret của destination trên Dashboard.
- Local: `stripe listen --forward-to http://localhost:5006/webhook/stripe --events "payment_intent.succeeded,payment_intent.payment_failed"` (phải **đặt dấu nháy** quanh danh sách event, PowerShell biến dấu phẩy thành mảng).
- Cái `[500]` lúc chạy `stripe trigger` ở local trước đây **nhiều khả năng là lỗi DI** (lỗi 15), không phải do thiếu `orderId` như đoán ban đầu (chưa có log lúc đó để chắc). Tuy vậy `stripe trigger` tạo PaymentIntent **không có metadata `orderId`**, và code `paymentIntent.Metadata["orderId"]` có thể ném `KeyNotFoundException` → 500. Test đầy đủ phải đặt đơn thật (thẻ `4242 4242 4242 4242`). **Chưa sửa** chỗ này (đề xuất `TryGetValue` + trả 200).
- Trạng thái: webhook qua `api.ec.io.vn` → gateway → payment-svc **đã chạy được** (bạn xác nhận sau khi sửa lỗi 15 và 16).

---

## 9. Kiểm tra health (từ ngoài vào trong)

```powershell
# 1) Trạng thái các app
az containerapp list -g techstore-rg --query "[].{name:name, state:properties.provisioningState, running:properties.runningStatus}" -o table

# 2) Revision của 1 app — QUAN TRỌNG nhất, xem Traffic/Health/Running
az containerapp revision list -g techstore-rg -n gateway-svc `
  --query "[].{rev:name, active:properties.active, traffic:properties.trafficWeight, health:properties.healthState, running:properties.runningState, replicas:properties.replicas, created:properties.createdTime}" -o table

# 3) Log của app (cần có replica đang chạy)
az containerapp logs show -g techstore-rg -n cart-svc --tail 60
az containerapp logs show -g techstore-rg -n cart-svc --tail 300 | Select-String "listening|error|fail"

# 4) Sự kiện hệ thống (pull image, probe, crash…) — chỉ stream sự kiện MỚI
az containerapp logs show -g techstore-rg -n cart-svc --type system --tail 40

# 5) Gọi thật
curl.exe -i https://api.ec.io.vn/category
```
- `az containerapp list` ra **rỗng** ⇒ chưa có app nào (chưa deploy `main.bicep`, hoặc mới chỉ chạy `what-if`).
- Revision `ActivationFailed` / `Failed` ⇒ xem lý do ở mục 10 (lỗi 7) bằng Log Analytics.

**Truy vấn lịch sử sự kiện hệ thống bằng Log Analytics** (khi `--type system` không đủ vì chỉ thấy sự kiện mới):
```powershell
$ws = az monitor log-analytics workspace show -g techstore-rg -n techstore-logs --query customerId -o tsv
az monitor log-analytics query -w $ws --analytics-query "ContainerAppSystemLogs_CL | where RevisionName_s == 'gateway-svc--0000001' | project TimeGenerated, Reason_s, Log_s | order by TimeGenerated desc | take 20" -o table
```
- `customerId` = Workspace ID (không phải resource id).
- Bảng `ContainerAppSystemLogs_CL` = sự kiện hệ thống; `ContainerAppConsoleLogs_CL` = log stdout của app.
- Log mới có thể trễ vài phút mới vào bảng.

**Vào bên trong container** (cần replica đang chạy; truyền lệnh nhiều dấu nháy qua `--command` hay hỏng, nên vào shell rồi gõ):
```powershell
az containerapp exec -g techstore-rg -n cart-svc --command bash
# trong shell:
timeout 3 bash -c 'echo > /dev/tcp/product-svc/7777' && echo OPEN || echo CLOSED
```
`/dev/tcp/<host>/<port>` kiểm tra kết nối TCP có mở không mà không cần cài thêm công cụ.

---

## 10. Các lỗi đã gặp — triệu chứng, cách điều tra, cách sửa

### Lỗi 1. `RoleDefinitionDoesNotExist` khi chạy `infra.bicep`
- **Triệu chứng:** deploy dừng ở role assignment, báo role definition id không tồn tại.
- **Nguyên nhân:** GUID role Key Vault Secrets User trong bicep **sai** (do tự điền theo trí nhớ).
- **Điều tra:** GUID role là mã chuẩn của Azure, tra bằng CLI chứ không đoán:
  ```powershell
  az role definition list --name "Key Vault Secrets User" --query "[0].name" -o tsv
  az role definition list --name "AcrPull" --query "[0].name" -o tsv
  ```
- **Sửa:** dùng GUID đúng — Key Vault Secrets User `4633458b-17de-408a-b874-0445c86b69e6`, AcrPull `7f951dda-4ed3-4680-a7ca-43fe172d538d`; deploy lại (idempotent).

### Lỗi 2. BCP178 — vòng `for` không dùng được giá trị lúc deploy
- **Triệu chứng:** Bicep không biên dịch: giá trị của `for` phụ thuộc `defaultDomain` (chỉ biết lúc deploy).
- **Sửa:** dùng token `__DOMAIN__` + `replace()` trong module (mục 5.2). Kiểm tra offline: `az bicep build --file azure/bicep/main.bicep` (chỉ ra các thông báo Info BCP187 về thuộc tính tùy chọn `.?` là **bình thường**).

### Lỗi 3. `az containerapp list` ra rỗng sau khi "deploy xong"
- **Nguyên nhân:** mới chạy `what-if` ("14 to create" chỉ là dự báo), chưa chạy `create`.
- **Điều tra:** `az resource list -g techstore-rg -o table` — nếu chỉ thấy env/ACR/identity/log thì `main.bicep` chưa được deploy.

### Lỗi 4. ReviewService: `relation "OutboxState" does not exist`
- **Triệu chứng:** log báo thiếu bảng `OutboxState` (MassTransit outbox).
- **Điều tra:** nghi migration không chạy hết. Sinh SQL migration **offline** (`dotnet ef migrations script --no-build`) → thấy **hai** migration cùng `CREATE TABLE "UserInformations"` (dòng ~93 và ~109). EF Core 9 chạy cả chuỗi migration trong **một transaction**: migration thứ hai lỗi ⇒ **rollback toàn bộ**, không bảng nào được tạo. `Program.cs` chỉ log lỗi migration rồi cho app chạy tiếp, nên chỉ thấy hậu quả (thiếu OutboxState).
- **Sửa:** làm migration trùng thành no-op (`Up/Down` rỗng). Commit `62e406d`.
- **Bài học:** app "chạy được" không có nghĩa migration thành công — đọc log migration.

### Lỗi 5. Đổi `imageTags` mà image vẫn `v1`
- **Nguyên nhân:** key trong `imageTags` là `gateway` nhưng bicep tra `imageTags[?s.name]` với `s.name = 'gateway-svc'` ⇒ không khớp ⇒ im lặng rơi về `defaultImageTag`.
- **Sửa:** `'gateway-svc': 'v2'`. Luôn dùng **tên app đầy đủ** làm key.

### Lỗi 6. `ERR_CONNECTION_RESET` ở `api.ec.io.vn` ngay sau khi deploy
- **Triệu chứng:** trước deploy vẫn chạy, sau deploy mọi request tới domain bị reset (không có JSON lỗi, không có status).
- **Nguyên nhân:** domain gắn tay bằng `hostname bind`, còn `main.bicep` không khai báo `customDomains`. Deploy ghi đè khối `ingress` ⇒ domain bị gỡ ⇒ TLS không còn biết `api.ec.io.vn` thuộc app nào ⇒ reset. DNS và cert vẫn còn nguyên.
- **Điều tra:** `az containerapp show -g techstore-rg -n gateway-svc --query "properties.configuration.ingress.customDomains"` ra `null`/`[]`.
- **Sửa nhanh:** `az containerapp hostname bind ...` lại. **Sửa bền:** khai báo `customDomains` trong bicep (mục 7.4).

### Lỗi 7. Webhook 404 / image "v2" nhưng hệ thống chạy bản cũ
Chuỗi nguyên nhân (mất nhiều bước mới ra):
1. Stripe destination đang **Disabled** ⇒ không gửi gì. (Bật lại.)
2. Bật rồi vẫn `404` — `curl` POST `/webhook/stripe` ra 404, `server: Kestrel`. Header này **không phân biệt** 404 do gateway hay do payment-svc (cả hai đều Kestrel).
3. `az containerapp show` báo image `:v2` nhưng `logs show`/`exec` báo `Could not find a replica`.
4. `revision list` cho thấy **hai revision**: revision `v1` Healthy nhưng `Traffic 0`, revision `v2` `Traffic 100` nhưng **`ActivationFailed`, 0 replica**.
5. Log Analytics (`ContainerAppSystemLogs_CL`) → `ImagePullFail ... MANIFEST_UNKNOWN: manifest tagged by "v2" is not found`: **tag `v2` chưa có trong ACR**.
6. Vì sao chưa có: `build-push-all.ps1 -Only gateway` **không build gì** — script so khớp `-Only` với tên đầy đủ `gateway-svc`, gõ `gateway` thì mọi service đều bị `continue`, rồi in "Xong" ngay (chạy xong cực nhanh là dấu hiệu). `az acr repository list` không cho biết tag nên không phát hiện.
- **Sửa:** script nay nhận tên ngắn, báo lỗi nếu tên lạ hoặc không build service nào, bỏ `--no-logs`, và in lệnh `show-tags` để kiểm tra. Build lại, kiểm tra `show-tags` có `v2`, rồi `az containerapp revision restart -g techstore-rg -n gateway-svc --revision <tên revision lỗi>`.
- **Bài học:** (a) "deploy thành công" ≠ "revision chạy được"; (b) luôn xem `revision list`; (c) lệnh quá nhanh là đáng ngờ; (d) kiểm tra tag bằng `show-tags`.
- **Sau khi tag đã có, revision vẫn kẹt:** `az containerapp revision restart` báo "Restart succeeded" nhưng revision `0000001` vẫn `ActivationFailed`, `Health = None`, 0 replica (restart **không** kích hoạt lại revision đã bị đánh dấu thất bại). Cách chắc: **ép Azure tạo revision mới** bằng cách đổi template, ví dụ `az containerapp update -g techstore-rg -n gateway-svc --set-env-vars REDEPLOY=1` (hoặc deploy lại bicep có đổi gì đó). Revision mới kéo lại image khi tag đã tồn tại. Sau đó gateway `v2` lên được (bạn xác nhận "đã lên v2"; mình không biết chính xác lệnh nào bạn dùng để chốt).
- Biến `REDEPLOY` chỉ là mẹo tạm; lần deploy bicep sau nó bị bỏ đi và sinh thêm một revision, không sao.

### Lỗi 8. Cart `500`, rồi `Could not find a replica`
- **Điều tra:** log cart (sau khi ép `--min-replicas 1`) cho thấy app **khởi động bình thường** (kết nối DB, `Now listening on: http://[::]:5004`). Vậy 500 đầu tiên là **cold start** của app `min: 0`, không phải crash. Nút Restart trên portal không đánh thức được app ở 0 replica.
- **Sửa:** `min: 1` cho cart trong bicep (không chỉ `az containerapp update`, vì deploy Bicep sau đó sẽ ghi đè về 0).

### Lỗi 9. Cart → Product: `DeadlineExceeded` (gRPC)
- **Triệu chứng:** `/basket` trả `{"statusCode":500,"message":"Timeout getting products from gRPC service"}`; log cart: `gRPC call deadline exceeded ... DeadlineExceeded, Message: ''` sau đúng ~5 giây (deadline cố định 5s trong `GrpcProductClient`).
- **Đã loại trừ:** product-svc chạy bình thường, Kestrel listen cả `5001` và `7777` (log `Now listening on`). Log product **không có dấu vết nào** của cuộc gọi ⇒ request **không tới** Kestrel ⇒ lỗi ở đường mạng/ingress, không phải code.
- **Nghi ngờ:** `additionalPortMappings` có `exposedPort: null`; và địa chỉ `http://product-svc.internal.<domain>:7777`.
- **Đã thử đổi (chưa xác nhận hiệu quả):** khai báo `exposedPort` = `targetPort`; đổi địa chỉ gRPC sang `http://<app>:<port>`.
- **Công cụ để chốt:** `az containerapp exec` vào cart rồi dùng `/dev/tcp/product-svc/7777` (mục 9). **Xem mục 12.**

### Lỗi 10. VoucherService kết nối `localhost:5432`
- **Nguyên nhân:** service duy nhất còn trỏ Postgres local (Docker không chạy). Tạo db `voucher` trên Azure rồi đổi connection string.
- **Lưu ý đi kèm:** `.env` đổi nhưng **Key Vault ghi đè** → phải sửa cả secret `voucher--ConnectionStrings--DefaultConnection`.

### Lỗi 11. Sửa `.env` mà app vẫn dùng giá trị cũ
- **Nguyên nhân:** thứ tự `appsettings < env < Key Vault` — vault nạp cuối.
- **Sửa:** `az keyvault secret set` (mục 2.4) rồi restart.

### Lỗi 12. Stripe: `stripe listen` / webhook 500
- `must specify events to forward using --events...` ⇒ thêm `--events`.
- PowerShell biến `a,b` thành mảng ⇒ bọc `"a,b"` trong dấu nháy.
- `[500]` với `stripe trigger` ở local ⇒ nhiều khả năng là lỗi DI (lỗi 15); thiếu `orderId` trong metadata là khả năng thứ hai, chưa kiểm chứng (mục 8).

### Lỗi 13. Các "bẫy" PowerShell 5.1
| Hiện tượng | Nguyên nhân / cách xử lý |
|---|---|
| `Missing expression after unary operator '--'` | Dùng `\` nối dòng của bash. PowerShell dùng backtick `` ` ``. |
| `curl -s ...` hỏi `Uri:` | `curl` là alias của `Invoke-WebRequest`. Dùng `curl.exe`. |
| Tham số có dấu phẩy bị tách | PowerShell coi `a,b` là mảng → bọc dấu nháy. |
| Tiếng Việt trong `.ps1` thành ký tự lạ | File `.ps1` phải **UTF-8 có BOM**. |
| `az ... --value "có & hoặc |"` bị cắt | `az.cmd` xử lý ký tự đặc biệt; ghi giá trị vào file tạm rồi dùng `--file`. |
| `az ad app federated-credential create` lỗi JSON | `Out-File -Encoding utf8` thêm BOM; ghi bằng `-Encoding ascii` rồi truyền `@file`. |
| `az` báo thiếu `--name` ở `db create` | Mỗi lệnh con dùng tên flag khác nhau (`--name` vs `--database-name`). |

### Lỗi 14. Chạy local nhiều service song song: CS2012
- **Triệu chứng:** `dotnet run` nhiều service cùng lúc → file DLL dùng chung (`Shared.Core.EF.dll`, `Shared.Web.dll`) bị khóa.
- **Sửa:** `dotnet build` một lần rồi `dotnet run --no-build` từng service, mỗi service một terminal.

---

### Lỗi 15. Webhook `500`: `Unable to resolve service for type 'StripePaymentService'`
- **Triệu chứng:** sau khi gateway có route (hết 404), `curl -X POST https://api.ec.io.vn/webhook/stripe` trả `500` với JSON `{"message":"Unable to resolve service for type 'PaymentService.Services.StripePaymentService' while attempting to activate 'PaymentService.Controllers.PaymentsController'"}`. Header `server: Kestrel` + JSON do `ExceptionMiddleware` của app ⇒ request **đã tới payment-svc**, lỗi nằm trong code.
- **Nguyên nhân:** bug có sẵn trong code: `PaymentsController` inject **lớp cụ thể** `StripePaymentService`, nhưng `Program.cs` chỉ đăng ký `AddScoped<IPaymentService, StripePaymentService>()`. DI chỉ trả về thứ được đăng ký **đúng theo kiểu được xin** (ở đây chìa khóa là `IPaymentService`), nên lớp cụ thể "không tồn tại". Endpoint webhook chưa từng chạy được ở môi trường nào.
- **Điều tra:** đọc thông điệp lỗi (nó nêu rõ kiểu nào, controller nào) → `Grep` chỗ đăng ký DI và constructor controller → thấy hai bên không khớp.
- **Sửa (commit `569d0a1`):** controller inject `IWebhookPaymentService` (interface đã có `HandleWebhookAsync`); `Program.cs`: `AddScoped<IWebhookPaymentService, StripePaymentService>()` + `AddScoped<IPaymentService>(sp => sp.GetRequiredService<IWebhookPaymentService>())` để cả hai interface cùng trỏ một instance và `PaymentServiceFactory` vẫn thấy Stripe trong `IEnumerable<IPaymentService>`.
- **Bài học:** 404 → 500 là **tiến bộ** (request đi sâu hơn một tầng). Mỗi mã lỗi mới cho biết request đã đi tới đâu.
- Nhớ build lại **cả image payment** (`build-push-all.ps1 -Only payment -Tag v2`), kiểm tra `show-tags`, thêm `'payment-svc': 'v2'` vào `imageTags`, deploy lại, kiểm tra revision `Healthy`.

### Lỗi 16. Webhook `400`: `The expected signature was not found in the Stripe-Signature header`
- **Triệu chứng:** sau khi sửa lỗi 15, Stripe nhận `400`; log payment-svc có `Stripe webhook signature verification failed ... Make sure you're using the correct webhook secret (whsec_)`.
- **Ý nghĩa:** **tiến bộ** nữa: route + DI đúng, payment-svc đã kiểm tra chữ ký và **từ chối** vì secret không khớp. Với `curl` tay không có chữ ký thì `400` là kết quả **mong đợi** (bằng chứng route sống).
- **Nguyên nhân:** secret `payment--StripeSettings--WebhookSecret` trong Key Vault **không phải** signing secret của destination trên Stripe (Key Vault nạp từ `.env`, mà `.env` có thể đang giữ `whsec_` của `stripe listen`). Mỗi destination (và Stripe CLI) có `whsec_` **riêng**; đổi URL của destination **không** đổi `whsec_` của nó.
- **Điều tra không lộ secret:** so **4 ký tự cuối**: `$v = az keyvault secret show --vault-name techstore-kv-demo --name "payment--StripeSettings--WebhookSecret" --query value -o tsv; $v.Substring($v.Length - 4)` đối chiếu với `Reveal` trên Stripe.
- **Sửa:** ghi `whsec_` đúng vào `.env` rồi `setup-keyvault-secrets.ps1` (hoặc `az keyvault secret set --file` cho riêng secret đó) → **restart payment-svc** → Stripe **Resend**. Kết quả `200`.

### Lỗi 17. Dựng lại: `main.bicep` báo `CertificateNotFound` (gateway-svc)
- **Triệu chứng:** `az deployment group create ... main.bicep` fail ở `app-gateway-svc`: `Certificate '.../managedCertificates/mc-techstore-env-api-ec-io-vn-8560' doesn't exist.` Các app khác vẫn tạo được.
- **Nguyên nhân:** cert thuộc Environment, mất cùng RG; tên mặc định trong `main.bicep` trỏ vào cert cũ. Hoặc lần deploy đầu quên `gatewayCustomDomain = ''` (khi chưa có cert).
- **Sửa:** làm theo mục 7.4 (3 bước). Lần đầu `gatewayCustomDomain = ''`; sau khi tạo cert thì xóa dòng đó và đặt `gatewayCertificateName = 'api-ec-io-vn'`.

### Lỗi 18. Dựng lại: `MANIFEST_UNKNOWN ... v2` khi tạo app
- **Triệu chứng:** deploy fail ở một app (vd `payment-svc`): `Field 'template.containers.payment-svc.image' is invalid ... MANIFEST_UNKNOWN: manifest tagged by "v2" is not found`.
- **Nguyên nhân:** `imageTags` trong `main.bicepparam` còn tag `v2` của lần trước, nhưng ACR mới chỉ có tag `v1` (do `build-push-all.ps1` mặc định tag `v1`).
- **Sửa:** dựng từ đầu thì để `param imageTags = {}` (image `v1` mới build từ code hiện tại, đã có các bản sửa). Hoặc build đúng tag đó: `.\azure\build-push-all.ps1 -Only payment-svc -Tag v2`. Kiểm tra tag có chưa: `az acr repository show-tags -n techstoreacr --repository payment-svc -o table`.

### Lỗi 19. Tạo Postgres: `SkuNotAvailable`, rồi đổi region lại báo `InvalidResourceLocation`
- **Triệu chứng:** tạo server ở `southeastasia` báo `SkuNotAvailable` (B1ms không có ở region đó). Đổi sang `eastasia`, cùng tên: `The resource '<tên>' already exists in location 'southeastasia' ... A resource with the same name cannot be created in location 'eastasia'`.
- **Nguyên nhân:** lần tạo thất bại đầu để lại bản ghi tên ở region cũ. `az postgres flexible-server list` và `az resource list` **không thấy** nó, nên không xóa được.
- **Sửa:** **đổi tên server** (vd `techstore-pg-eas`) rồi tạo lại ở `eastasia`. Nhớ cập nhật host mới trong connection string (`.env` → `setup-keyvault-secrets.ps1`) và tạo lại hai database `review`, `voucher`.
- **Phòng tránh:** chọn region có SKU từ đầu (`az postgres flexible-server list-skus -l <region> -o table`).

### Lỗi 20. review-svc: `Failed to connect to <ip>:5432` (timeout), rồi `relation "OutboxState" does not exist`
- **Triệu chứng:** log review-svc lặp stack trace Npgsql/MassTransit (`BusOutboxDeliveryService ... DeliverOutbox`) mà **dòng lỗi gốc bị cắt**; `logs show --tail` chỉ tối đa **300** dòng (`--tail 400` báo lỗi).
- **Điều tra:** xem log realtime (portal → Log stream) hoặc `az containerapp logs show ... --tail 300 | Select-String "Failed to connect|does not exist|NpgsqlException|timeout"`. Dòng `Failed to connect to <ip>:5432 ... TimeoutException` = **firewall** (tên phân giải được ra IP nhưng gói tin bị chặn); khác với `Name or service not known` (sai host) và `password authentication failed` (sai mật khẩu).
- **Nguyên nhân:** chưa có firewall rule `AllowAzureServices` (mục 2.1). Không kết nối được ⇒ migration lúc khởi động không chạy ⇒ thiếu bảng `OutboxState`. (Khác lỗi 4, nơi migration chạy nhưng bị rollback do migration trùng.)
- **Sửa:** tạo rule `AllowAzureServices` (mục 2.1) → restart review-svc và voucher-svc (app chỉ chạy migration lúc khởi động).
- **Xác nhận:** log có `CREATE TABLE "OutboxState"` rồi câu `SELECT ... FROM "OutboxState"` không còn lỗi.

### Tóm tắt "thang lỗi" của webhook (mỗi mã cho biết request đi tới đâu)
| Mã | Ai trả | Nghĩa là | Việc cần làm |
|---|---|---|---|
| Không có response / reset | Ingress | Domain/cert sai (lỗi 6) | Gắn lại domain |
| `404` | Gateway (hoặc revision cũ) | Gateway chưa có route / đang chạy image cũ (lỗi 7) | Build + deploy gateway, kiểm tra revision |
| `500` JSON DI | payment-svc | Code đăng ký DI sai (lỗi 15) | Sửa code, build + deploy payment |
| `400` signature | payment-svc | Secret `whsec_` không khớp (lỗi 16) | Nạp đúng secret, restart |
| `200` | payment-svc | Xong | — |

---

## 11. Bộ công cụ điều tra — nên dùng theo thứ tự nào

Khi một request fail, đi **từ ngoài vào trong**, mỗi bước loại trừ một tầng:

1. **Có tới được hệ thống không?** `curl.exe -i https://api.ec.io.vn/...`
   - Reset/không kết nối ⇒ domain/DNS/cert/ingress (lỗi 6).
   - Có JSON lỗi của app ⇒ tới app rồi, xem service nào.
2. **App đó có replica & revision khỏe không?** `revision list` → `Traffic`, `Health`, `Running`, `Replicas` (lỗi 7, 8).
3. **Vì sao revision không lên?** `ContainerAppSystemLogs_CL` (pull image, probe, crash).
4. **Lên rồi nhưng lỗi?** `logs show` (console log), tìm `fail|error|exception`.
5. **Hai app không nói chuyện được?** `exec` vào app gọi, thử `/dev/tcp/<host>/<port>` (lỗi 9).
6. **Cấu hình thật là gì?** `az containerapp show -g ... -n ... --query "properties.configuration.ingress"` / `properties.template.containers[0].env`. Nhớ: đây là **cấu hình mong muốn**, đối chiếu với revision đang chạy.
7. **Offline trước khi deploy:** `az bicep build`, `what-if`, parse `.ps1` (`[Parser]::ParseFile`), sinh SQL migration offline.

---

## 12. Chưa kiểm chứng / còn tồn đọng (đọc kỹ trước khi tin vào runbook này)

**Chưa kiểm chứng chạy thật:**
- **gRPC giữa các app** (cart→product, và 3 cặp khác) qua `additionalPortMappings` với ingress nội bộ. Lần gần nhất vẫn `DeadlineExceeded`; đã đổi `exposedPort` + địa chỉ tên ngắn nhưng chưa có xác nhận kết quả. Nếu vẫn lỗi: thử `exec` + `/dev/tcp`; cân nhắc đặt cổng gRPC làm ingress chính (HTTP/2) hoặc cho gRPC chạy chung cổng HTTP/2 trên cổng ingress.
- **`az acr build` (ACR Tasks)** có được subscription cho phép không; fallback `docker build/push`.
- ✅ **Đã kiểm chứng:** gateway `v2` + route webhook lên, payment-svc `v2` (đã sửa DI) lên, webhook Stripe → `api.ec.io.vn` → gateway → payment-svc chạy được với `whsec_` đúng (bạn xác nhận "ngon rồi").
- **Role Contributor có đủ để CI push image** hay cần AcrPush.
- **Firewall `AllowAzureServices` của Postgres** đã có ở lần dựng này.
- **Kịch bản dựng lại domain 3 bước** (7.4) chạy trọn vẹn từ môi trường trống.
- Review có ảnh end-to-end trên trình duyệt; payment end-to-end.

**Còn tồn đọng (chưa làm):**
- Jwt `Issuer/Audience` vẫn `https://localhost:...` — nên đổi sang domain thật (mọi service phải đồng nhất).
- CI workflow cho 10 service còn lại; thêm path filter `server/BuildingBlocks/**` (gateway, contact) và `server/PhotoService/**` (product, review).
- Gateway `min: 0` (cold start ở cửa vào duy nhất).
- Webhook Stripe: cân nhắc `TryGetValue` cho `orderId` (event test không có metadata sẽ ném lỗi); đặt đơn thật với thẻ test để kiểm tra trọn luồng thanh toán.
- Event `payment_intent.created` cũng bị gửi tới destination (destination nghe 4 event) nhưng code chỉ xử lý 2 event; chưa kiểm tra code trả mã gì cho event không xử lý — nếu thấy Failed liên tục thì bỏ event thừa khỏi destination.
- Chưa dùng Application Insights.
- Nếu Recommendation chuyển sang Postgres Azure: cần bật extension `VECTOR` (pgvector).
- **Git:** đã commit `569d0a1` (fix payment DI) và `d623d79` (route gateway `/webhook/stripe`) — chưa push. Các file Azure (`main.bicep`, `infra.bicep`, `modules/`, `main.bicepparam.example`, `check-imagetag.ps1`, các `DEPLOY-NOTES-*.md`, file này) **chưa commit**; `azure/*.ps1` bị gitignore (trừ `check-imagetag.ps1`) nên `build-push-all.ps1` đã sửa chỉ nằm trên máy.
- Gateway nhận `v2` là do build tay; nếu CI build gateway từ `main` thì cần merge nhánh có route `payment-webhook` trước, nếu không webhook lại 404.
