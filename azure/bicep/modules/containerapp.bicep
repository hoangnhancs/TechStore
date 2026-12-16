// Module dùng chung cho mọi Container App của TechStore (khuôn giống nhau, chỉ khác tham số).

param name string
param location string = resourceGroup().location
param environmentId string

@description('Image đầy đủ, vd techstoreacr.azurecr.io/product-svc:v1')
param image string
param acrServer string

@description('Resource id của User-Assigned Identity dùng chung (pull ACR + đọc Key Vault).')
param identityId string

@description('Cổng HTTP của app (cổng ingress chính).')
param targetPort int

@description('true = có URL công khai trên internet. Chỉ gateway/contact cần true.')
param external bool = false

@description('Cổng gRPC (HTTP/2) mở thêm trong nội bộ environment. 0 = không có gRPC.')
param grpcPort int = 0

@description('0 = scale-to-zero (rẻ, nhưng có cold start và KHÔNG tự thức dậy vì tin RabbitMQ). Service có consumer phải >= 1.')
@minValue(0)
param minReplicas int = 0

@minValue(1)
param maxReplicas int = 1

@description('Consumption chỉ nhận tổ hợp: 0.25/0.5Gi, 0.5/1Gi, 0.75/1.5Gi, 1/2Gi ...')
param cpu string = '0.25'
param memory string = '0.5Gi'

@description('defaultDomain của Container Apps Environment. Thay token __DOMAIN__ trong giá trị env.')
param domain string = ''

@description('Domain tùy chỉnh (vd api.ec.io.vn). Rỗng = không gắn. PHẢI khai báo ở đây: deploy Bicep ghi đè cả ingress nên domain gắn tay bằng CLI sẽ bị gỡ.')
param customDomainName string = ''

@description('Tên managed certificate đã có trong Container Apps Environment (xem: az containerapp env certificate list).')
param certificateName string = ''

@description('Mảng { name, value }. Giá trị có thể chứa __DOMAIN__ (vd https://product-svc.internal.__DOMAIN__).')
param env array = []

var resolvedEnv = map(env, e => {
  name: e.name
  value: replace(string(e.value), '__DOMAIN__', domain)
})

resource app 'Microsoft.App/containerApps@2026-07-01' = {
  name: name
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    environmentId: environmentId
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: external
        targetPort: targetPort
        transport: 'auto'
        customDomains: !empty(customDomainName)
          ? [
              {
                name: customDomainName
                bindingType: 'SniEnabled'
                certificateId: '${environmentId}/managedCertificates/${certificateName}'
              }
            ]
          : []
        additionalPortMappings: grpcPort > 0
          ? [
              {
                external: false
                targetPort: grpcPort
                exposedPort: grpcPort // khai báo rõ; phải duy nhất trong cả environment (7777-7780 đang khác nhau)
              }
            ]
          : []
      }
      registries: [
        {
          server: acrServer
          identity: identityId
        }
      ]
    }
    template: {
      containers: [
        {
          name: name
          image: image
          resources: {
            cpu: json(cpu)
            memory: memory
          }
          env: resolvedEnv
        }
      ]
      scale: {
        minReplicas: minReplicas
        maxReplicas: maxReplicas
      }
    }
  }
}

output fqdn string = app.properties.configuration.ingress.fqdn
