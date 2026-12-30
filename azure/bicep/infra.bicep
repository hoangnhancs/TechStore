// Hạ tầng nền — deploy MỘT LẦN, TRƯỚC main.bicep (apps cần ACR/Environment/Identity đã tồn tại).
//
//   az deployment group create -g techstore-rg -f infra.bicep
//
// Tạo: Log Analytics, Container Apps Environment, ACR, 1 User-Assigned Managed Identity dùng chung
// cho mọi app (pull image từ ACR + đọc secret từ Key Vault).
//
// Vì sao dùng chung 1 User-Assigned Identity thay vì System-Assigned mỗi app?
//  - Gán role (AcrPull, Key Vault Secrets User) 1 lần duy nhất thay vì 14 lần.
//  - Tránh "gà - trứng": system-assigned identity chỉ có SAU khi app tạo xong, nhưng app lại cần
//    identity đó để pull image ngay lúc tạo -> lần deploy đầu fail.
//  - Đổi lại: mọi service đọc được toàn bộ secret trong vault (chấp nhận được cho dự án này;
//    muốn tách quyền theo service thì phải mỗi service 1 vault).

param location string = resourceGroup().location

@description('Tên ACR: toàn cục duy nhất, chỉ chữ + số. Workflow CI hiện hard-code techstoreacr.')
param acrName string = 'techstoreacr'

param keyVaultName string = 'techstore-kv-demo'
param environmentName string = 'techstore-env'
param identityName string = 'techstore-apps-id'

resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'techstore-logs'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource env 'Microsoft.App/managedEnvironments@2026-07-01' = {
  name: environmentName
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: law.properties.customerId
        sharedKey: law.listKeys().primarySharedKey
      }
    }
    // Có workloadProfiles => environment "v2"; apps tham chiếu workloadProfileName: 'Consumption'.
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}

resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: acrName
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false // không dùng user/password, apps pull bằng managed identity
  }
}

resource appsIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: identityName
  location: location
}

// Key Vault đã tạo tay trước đó (cùng resource group) -> chỉ tham chiếu.
resource kv 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: keyVaultName
}

var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6' // Key Vault Secrets User

// ROLE ASSIGNMENT = "ai (principal) được làm gì (role) trên cái gì (scope)".
// Cả 2 assignment dưới đây có chung:
//   - Ai?    -> appsIdentity (User-Assigned Managed Identity 'techstore-apps-id', dùng chung cho 14 app)
//   - Ở đâu? -> `scope:` (mỗi cái 1 resource khác nhau, chỉ có hiệu lực trên resource đó)
//   - Làm gì? -> role trong roleDefinitionId (GUID ở các biến *RoleId phía trên)
// name: guid(...) = tên cố định sinh từ (scope, identity, role) => deploy lại là idempotent, không tạo trùng.
// principalType: 'ServicePrincipal' = nói rõ trước là identity đã tồn tại, tránh lỗi "principal chưa
// replicate xong" khi vừa tạo identity rồi gán role ngay trong cùng lần deploy.

// (1) AcrPull @ ACR 'techstoreacr': cho phép identity PULL image từ registry (chỉ kéo, không push được).
//     Container Apps dùng quyền này khi khởi động replica để tải image `techstoreacr.azurecr.io/<svc>:<tag>`.
//     Thiếu role này -> app báo lỗi pull image (unauthorized) khi tạo revision.
//     (ACR đã tắt adminUser nên đây là cách duy nhất để apps pull; CI push image dùng quyền khác.)
resource acrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: acr
  name: guid(acr.id, appsIdentity.id, acrPullRoleId)
  properties: {
    principalId: appsIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
  }
}

// (2) Key Vault Secrets User @ Key Vault 'techstore-kv-demo': cho phép identity ĐỌC giá trị secret
//     (connection string DB, JWT key, Stripe key...). Chỉ đọc, không tạo/sửa/xóa secret được.
//     Container Apps dùng nó để resolve secret kiểu keyVaultUrl + identity lúc app khởi động.
//     Thiếu role này -> app không lấy được secret (lỗi Forbidden/không resolve được secret).
//     Lưu ý: Key Vault dùng RBAC (không phải access policy) nên mới cần role assignment này.
//     Vì dùng chung 1 identity nên mọi service đọc được TOÀN BỘ secret trong vault (xem ghi chú đầu file).
resource kvSecretsUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: kv
  name: guid(kv.id, appsIdentity.id, kvSecretsUserRoleId)
  properties: {
    principalId: appsIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
  }
}

output acrLoginServer string = acr.properties.loginServer
output environmentDefaultDomain string = env.properties.defaultDomain
output identityClientId string = appsIdentity.properties.clientId
