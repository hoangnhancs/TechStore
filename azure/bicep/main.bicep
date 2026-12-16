// Toàn bộ Container Apps của TechStore (14 app). Chạy SAU infra.bicep và SAU khi image đã có trong ACR.
//
//   az deployment group create -g techstore-rg -f main.bicep -p main.bicepparam
//
// KHÔNG còn param secret nào: connection string, JWT key, RabbitMQ, Stripe... nằm hết trong Key Vault
// (secret đặt tên <service>--... / shared--..., xem azure/setup-keyvault-secrets.ps1). App chỉ cần biết
// KeyVaultUri + identity để đọc. Ở đây chỉ khai báo cấu hình KHÔNG bí mật (cổng, địa chỉ gRPC, URL).
//
// Thứ tự ưu tiên cấu hình trong app: appsettings < biến môi trường (file này) < Key Vault.

@description('Tag image mặc định cho service nào không được liệt kê trong imageTags.')
param defaultImageTag string = 'v1'

@description('Ghi đè tag theo từng app, vd { "product-svc": "<git-sha>" }. Dùng azure/bicep/check-imagetag.ps1 để lấy tag đang chạy thật.')
param imageTags object = {}

@description('URL frontend (CORS của gateway, link trong email).')
param clientAppUrl string = 'https://shop.ec.io.vn'

@description('Email nhận form liên hệ (ContactService). Không commit vào repo — đọc từ biến môi trường khi deploy.')
param contactRecipientEmail string = ''

param emailFrom string = 'noreply@ec.io.vn'

@description('Domain công khai của gateway. DNS (CNAME + TXT asuid) và managed certificate phải có sẵn trước.')
param gatewayCustomDomain string = 'api.ec.io.vn'

@description('Tên managed certificate trong environment: az containerapp env certificate list -g techstore-rg -n techstore-env')
param gatewayCertificateName string = 'mc-techstore-env-api-ec-io-vn-8560'

param keyVaultName string = 'techstore-kv-demo'
param environmentName string = 'techstore-env'
param acrName string = 'techstoreacr'
param identityName string = 'techstore-apps-id'

resource kv 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: keyVaultName
}

resource managedEnv 'Microsoft.App/managedEnvironments@2026-07-01' existing = {
  name: environmentName
}

resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: acrName
}

resource appsIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: identityName
}

// defaultDomain của environment chỉ biết LÚC deploy, mà Bicep không cho vòng `for` (bên dưới) dựa vào
// giá trị đó. Nên ở đây dùng token cố định __DOMAIN__; module containerapp.bicep sẽ thay bằng domain thật.
var domain = '__DOMAIN__'

// Địa chỉ nội bộ giữa các app trong cùng environment.
//  - HTTP đi qua ingress:  https://<app>.internal.<domain>      (443 -> targetPort)
//  - gRPC (HTTP/2 rõ):     http://<app>:<grpcPort>   (additionalPortMappings; tên ngắn của app, cùng environment)
//    Bản đầu dùng http://<app>.internal.<domain>:<port> nhưng bị DeadlineExceeded (request không tới được Kestrel).
var productHttp = 'https://product-svc.internal.${domain}'
var grpcProduct = 'http://product-svc:7777'
var grpcIdentity = 'http://identity-svc:7778'
var grpcRecommendation = 'http://recommendation-svc:7779'
var grpcVoucher = 'http://voucher-svc:7780'

// Cấu hình chung cho mọi service .NET.
// Jwt Issuer/Audience phải GIỐNG NHAU ở mọi service (gateway + service đều validate token).
var commonEnv = [
  { name: 'ASPNETCORE_ENVIRONMENT', value: 'Docker' }
  { name: 'KeyVaultUri', value: kv.properties.vaultUri }
  // DefaultAzureCredential cần biết dùng identity nào khi app có User-Assigned Identity.
  { name: 'AZURE_CLIENT_ID', value: appsIdentity.properties.clientId }
  { name: 'Jwt__Issuer', value: 'https://localhost:6001' }
  { name: 'Jwt__Audience', value: 'https://localhost:3000' }
]

var emailEnv = [
  { name: 'EmailSettings__Provider', value: 'Resend' }
  { name: 'EmailSettings__Resend__From', value: emailFrom }
]

// Cổng lấy theo docker-compose.yml / launchSettings (khớp luôn địa chỉ trong gateway).
// min: 1 cho service có RabbitMQ consumer (Order, Payment, Product, Notification, Recommendation,
//      Search, Voucher) vì scale-to-zero không tự thức dậy khi có tin nhắn trong queue.
//      Muốn rẻ hơn khi demo: hạ min xuống 0 rồi chấp nhận consumer chỉ chạy khi có HTTP request.
// max: 1 để tránh nhiều bản chạy trùng consumer/Quartz job; tăng lên khi cần chịu tải.
var services = [
  {
    name: 'gateway-svc'
    port: 6001
    external: true
    customDomain: gatewayCustomDomain
    min: 0
    cpu: '0.5'
    memory: '1Gi'
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:6001' }
      { name: 'ClientApp', value: clientAppUrl }
      { name: 'ReverseProxy__Clusters__product__Destinations__productApi__Address', value: 'https://product-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__search__Destinations__searchApi__Address', value: 'https://search-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__identity__Destinations__identityApi__Address', value: 'https://identity-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__cart__Destinations__cartApi__Address', value: 'https://cart-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__order__Destinations__orderApi__Address', value: 'https://order-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__payment__Destinations__paymentApi__Address', value: 'https://payment-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__comment__Destinations__commentApi__Address', value: 'https://comment-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__review__Destinations__reviewApi__Address', value: 'https://review-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__notification__Destinations__notificationApi__Address', value: 'https://notification-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__recommendation__Destinations__recommendationApi__Address', value: 'https://recommendation-svc.internal.${domain}/' }
      { name: 'ReverseProxy__Clusters__voucher__Destinations__voucherApi__Address', value: 'https://voucher-svc.internal.${domain}/' }
    ]
  }
  {
    name: 'identity-svc'
    port: 5003
    grpc: 7778
    min: 0
    env: concat(
      [
        { name: 'Kestrel__Endpoints__WebApi__Protocols', value: 'Http1' }
        { name: 'Kestrel__Endpoints__WebApi__Url', value: 'http://+:5003' }
        { name: 'Kestrel__Endpoints__Grpc__Protocols', value: 'Http2' }
        { name: 'Kestrel__Endpoints__Grpc__Url', value: 'http://+:7778' }
      ],
      emailEnv
    )
  }
  {
    name: 'product-svc'
    port: 5001
    grpc: 7777
    min: 1
    cpu: '0.5'
    memory: '1Gi'
    env: [
      { name: 'Kestrel__Endpoints__WebApi__Protocols', value: 'Http1' }
      { name: 'Kestrel__Endpoints__WebApi__Url', value: 'http://+:5001' }
      { name: 'Kestrel__Endpoints__Grpc__Protocols', value: 'Http2' }
      { name: 'Kestrel__Endpoints__Grpc__Url', value: 'http://+:7777' }
    ]
  }
  {
    name: 'search-svc'
    port: 5002
    min: 1
    cpu: '0.5'
    memory: '1Gi'
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5002' }
      { name: 'GrpcProduct', value: grpcProduct }
      { name: 'GrpcRecommendation', value: grpcRecommendation }
      { name: 'ProductServiceUrl', value: productHttp }
    ]
  }
  {
    name: 'cart-svc'
    port: 5004
    min: 1
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5004' }
      { name: 'GrpcProduct', value: grpcProduct }
    ]
  }
  {
    name: 'order-svc'
    port: 5005
    min: 1
    cpu: '0.5'
    memory: '1Gi'
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5005' }
      { name: 'GrpcProduct', value: grpcProduct }
      { name: 'GrpcIdentity', value: grpcIdentity }
      { name: 'GrpcVoucher', value: grpcVoucher }
    ]
  }
  {
    name: 'payment-svc'
    port: 5006
    min: 1
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5006' }
    ]
  }
  {
    name: 'comment-svc'
    port: 5007
    min: 0
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5007' }
      { name: 'GrpcIdentity', value: grpcIdentity }
    ]
  }
  {
    name: 'review-svc'
    port: 5008
    min: 0
    env: [
      { name: 'ASPNETCORE_URLS', value: 'http://+:5008' }
      { name: 'GrpcIdentity', value: grpcIdentity }
      // Chuỗi kết nối Blob nằm trong Key Vault (review--AzureBlobSettings--ConnectionString).
      { name: 'PhotoStorage__Provider', value: 'AzureBlob' }
      { name: 'AzureBlobSettings__ContainerName', value: 'review-images' }
    ]
  }
  {
    name: 'notification-svc'
    port: 5009
    min: 1
    env: concat(
      [
        { name: 'ASPNETCORE_URLS', value: 'http://+:5009' }
        { name: 'GrpcIdentity', value: grpcIdentity }
        { name: 'ClientUrl', value: clientAppUrl }
      ],
      emailEnv
    )
  }
  {
    name: 'recommendation-svc'
    port: 5010
    grpc: 7779
    min: 1
    cpu: '0.5'
    memory: '1Gi'
    env: [
      { name: 'Kestrel__Endpoints__WebApi__Protocols', value: 'Http1' }
      { name: 'Kestrel__Endpoints__WebApi__Url', value: 'http://+:5010' }
      { name: 'Kestrel__Endpoints__Grpc__Protocols', value: 'Http2' }
      { name: 'Kestrel__Endpoints__Grpc__Url', value: 'http://+:7779' }
      { name: 'GrpcProduct', value: grpcProduct }
      { name: 'ProductServiceUrl', value: productHttp }
      { name: 'VectorServiceUrl', value: 'https://vector-svc.internal.${domain}' }
    ]
  }
  {
    name: 'voucher-svc'
    port: 5011
    grpc: 7780
    min: 1
    env: [
      { name: 'Kestrel__Endpoints__WebApi__Protocols', value: 'Http1' }
      { name: 'Kestrel__Endpoints__WebApi__Url', value: 'http://+:5011' }
      { name: 'Kestrel__Endpoints__Grpc__Protocols', value: 'Http2' }
      { name: 'Kestrel__Endpoints__Grpc__Url', value: 'http://+:7780' }
    ]
  }
  {
    // Frontend gọi THẲNG ContactService (không qua gateway) nên cần ingress công khai + CORS.
    name: 'contact-svc'
    port: 8080 // Dockerfile EXPOSE 8080 (cổng mặc định của aspnet 9)
    external: true
    min: 0
    env: [
      { name: 'AllowedOrigin', value: clientAppUrl }
      { name: 'Contact__RecipientEmail', value: contactRecipientEmail }
    ]
  }
]

module apps 'modules/containerapp.bicep' = [
  for s in services: {
    name: 'app-${s.name}'
    params: {
      name: s.name
      environmentId: managedEnv.id
      image: '${acr.properties.loginServer}/${s.name}:${imageTags[?s.name] ?? defaultImageTag}'
      acrServer: acr.properties.loginServer
      identityId: appsIdentity.id
      domain: managedEnv.properties.defaultDomain
      targetPort: s.port
      external: s.?external ?? false
      customDomainName: s.?customDomain ?? ''
      certificateName: gatewayCertificateName
      grpcPort: s.?grpc ?? 0
      minReplicas: s.min
      cpu: s.?cpu ?? '0.25'
      memory: s.?memory ?? '0.5Gi'
      env: concat(commonEnv, s.env)
    }
  }
]

// VectorService (Python, embedding) — không dùng Key Vault, không có JWT; chỉ RecommendationService gọi vào.
// Model embedding nặng RAM nên cấp 1 vCPU/2Gi; min 0 => lần gọi đầu sau khi ngủ sẽ chậm (load model).
module vector 'modules/containerapp.bicep' = {
  name: 'app-vector-svc'
  params: {
    name: 'vector-svc'
    environmentId: managedEnv.id
    image: '${acr.properties.loginServer}/vector-svc:${imageTags[?'vector-svc'] ?? defaultImageTag}'
    acrServer: acr.properties.loginServer
    identityId: appsIdentity.id
    domain: managedEnv.properties.defaultDomain
    targetPort: 8000
    minReplicas: 0
    cpu: '1'
    memory: '2Gi'
  }
}

// apps[0] = gateway-svc, apps[12] = contact-svc (thứ tự trong `services` ở trên).
output gatewayUrl string = 'https://${apps[0].outputs.fqdn}'
output contactUrl string = 'https://${apps[12].outputs.fqdn}'
