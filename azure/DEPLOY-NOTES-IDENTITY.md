# Ghi chú: danh tính, quyền và hạ tầng nền trên Azure

Các khái niệm dễ nhầm khi dựng TechStore trên Azure. Liên quan: `DEPLOY-NOTES-BICEP.md` (cách deploy), `DEPLOY-NOTES-KEYVAULT.md` (secret).

---

## 1. Ba danh tính — ai làm gì

| Danh tính | Ai dùng | Dùng để làm gì |
|---|---|---|
| Tài khoản của mình (`az login`) | Mình, trên máy mình | Chạy lệnh `az`, `az acr build`, deploy bicep, chạy local |
| `techstore-github-actions` (app OIDC, nằm ở Microsoft Entra) | GitHub Actions | Build + **push** image, `az containerapp update` khi push code |
| `techstore-apps-id` (User-Assigned Managed Identity) | 14 Container App trên Azure | **Pull** image từ ACR (role AcrPull), đọc Key Vault (role Key Vault Secrets User) |

- **Push** image KHÔNG dùng `techstore-apps-id`. Push là việc của mình hoặc CI; identity chung chỉ có quyền **pull**.
- Ba danh tính tách biệt để mỗi bên chỉ có đúng quyền cần.
- Cách nhớ: `techstore-apps-id` giống tài khoản `az login` của mình, nhưng dành cho **app khi chạy trên cloud**. Không có username/password, Azure tự quản lý.
- Local: `DefaultAzureCredential` dùng tài khoản `az login`. Trên Azure: tự nhận managed identity. Nhưng app có User-Assigned Identity phải có biến **`AZURE_CLIENT_ID`** (= clientId của identity), nếu không không biết dùng identity nào → đọc Key Vault lỗi.

### Vì sao 1 identity dùng chung thay vì mỗi app một cái (System-Assigned)?
- Gán role 1 lần thay vì 14 lần.
- Tránh "gà - trứng": System-Assigned chỉ tồn tại **sau khi** app tạo xong, nhưng app cần identity đó để pull image ngay lúc tạo → lần deploy đầu fail.
- Đổi lại: mọi service đọc được toàn bộ secret trong vault (chấp nhận được ở quy mô này; muốn tách quyền theo service phải mỗi service 1 vault).

---

## 2. OIDC (GitHub Actions ↔ Azure) — không cần mật khẩu

CI chạy trên máy của GitHub nên không thể dùng tài khoản của mình (không lưu password lên GitHub). Thay vào đó tạo một "tài khoản robot" `techstore-github-actions` ở Entra, quyền **Contributor chỉ trên `techstore-rg`**.

Quy trình mỗi lần workflow chạy:
1. GitHub cấp token tạm, ghi rõ repo + nhánh.
2. Bước `azure/login` đưa token đó cho Azure.
3. Azure so với *federated credential* đã khai báo (`repo:hoangnhancs/TechStore:ref:refs/heads/main`). Khớp thì cho đăng nhập bằng danh tính robot, thời hạn ngắn.

→ Không có secret dài hạn nào để lộ. 3 GitHub secret (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`) chỉ là **định danh**, không phải mật khẩu.

### Sau khi xóa resource group
App registration + federated credential nằm ở **cấp tenant (Entra)** nên KHÔNG mất. Chỉ mất **role assignment** trên resource group. Chạy `azure/setup-github-oidc.ps1` (idempotent: tìm app theo tên, chỉ gán lại role / tạo credential nếu thiếu). Role có hiệu lực sau 1-2 phút.

### Chưa chắc
Contributor có đủ để push khi ACR tắt admin hay không thì **chưa kiểm chứng**. Nếu CI báo `unauthorized` lúc push → gán thêm role **AcrPush** cho app OIDC trên ACR.

---

## 3. `infra.bicep` chứa gì, KHÔNG chứa gì

- **Tạo mới:** Log Analytics, Container Apps Environment, ACR, managed identity + 2 role assignment (AcrPull, Key Vault Secrets User).
- **Chỉ tham chiếu (`existing`):** Key Vault (để gán role lên nó).
- **KHÔNG có:** Blob Storage, Postgres, Key Vault — tạo tay một lần vì chứa dữ liệu/secret; tách khỏi bicep để lỡ deploy lại không đụng tới.
- Muốn đưa chúng vào bicep thì phải xử lý: Key Vault soft-delete → `VaultAlreadyExists`; mật khẩu admin Postgres là param secret; dữ liệu/migration làm riêng.

---

## 4. Log Analytics ≠ Application Insights

- `Microsoft.OperationalInsights/workspaces` = **Log Analytics**: kho chứa log. Container Apps tự đẩy vào đó `stdout/stderr` của container + log hệ thống (khởi động, crash, scale). Không cần sửa code.
- **Application Insights** là dịch vụ khác (request, dependency, exception, thời gian phản hồi, sơ đồ phụ thuộc). Cần SDK + `ApplicationInsights__ConnectionString`. **Chưa có** trong bicep.
- Xem log: `az containerapp logs show -n <app> -g techstore-rg --follow`, hoặc portal → Log Analytics → Logs, bảng `ContainerAppConsoleLogs_CL`.
- Log request chỉ hiện nếu `Microsoft.AspNetCore` để mức Information (dòng `Request starting...`).

---

## 5. Lỗi gặp: `RoleDefinitionDoesNotExist`

`infra.bicep` từng ghi sai GUID role **Key Vault Secrets User** (`4633458b-17de-406a-...` — sai). Đúng: `4633458b-17de-408a-b874-0445c86b69e6`.

Bài học: GUID role là hằng số của Azure, **đừng gõ theo trí nhớ**, kiểm tra bằng:
```powershell
az role definition list --name "Key Vault Secrets User" --query "[0].name" -o tsv
az role definition list --name "AcrPull" --query "[0].name" -o tsv
```
Deploy bicep chạy lại an toàn (idempotent): resource nào đã tạo xong thì giữ nguyên.
