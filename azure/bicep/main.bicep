@secure()
param jwtKey string
@secure()
param rabbitMqConnectionString string
@secure()
param productSvcDbConnectionString string
@secure()
param identitySvcDbConnectionString string
@secure()
param acrPassword string
@secure()
param ghnApiToken string
@secure()
param resendApiKey string
@secure()
param searchSvcDbConnectionString string
param productImageTag string
param identityImageTag string
param searchImageTag string
param gatewayImageTag string

resource kv 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: 'techstore-kv-demo'
  scope: resourceGroup('testRG')
}

resource env 'Microsoft.App/managedEnvironments@2026-07-01' existing = {
  name: 'techstore-env'
}

resource productSvc 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'product-svc'
  location: resourceGroup().location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    environmentId: env.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true
        targetPort: 5001
        additionalPortMappings: [
          {
            external: false
            targetPort: 7777
          }
        ]
      }
      registries: [
        {
          server: 'techstoreacr.azurecr.io'
          username: 'techstoreacr'
          passwordSecretRef: 'acr-password'
        }
      ]
      secrets: [
        {
          name: 'acr-password'
          value: acrPassword
        }
        {
          name: 'jwt-key'
          value: jwtKey
        }
        {
          name: 'rabbitmq-conn'
          value: rabbitMqConnectionString
        }
        {
          name: 'db-conn'
          value: productSvcDbConnectionString
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'product-svc'
          image: 'techstoreacr.azurecr.io/product-svc:${productImageTag}'
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: [
            {
              name: 'ASPNETCORE_ENVIRONMENT'
              value: 'Docker'
            }
            {
              name: 'ConnectionStrings__DefaultConnection'
              secretRef: 'db-conn'
            }
            {
              name: 'RabbitMq__ConnectionString'
              secretRef: 'rabbitmq-conn'
            }
            {
              name: 'Jwt__Key'
              secretRef: 'jwt-key'
            }
            {
              name: 'Jwt__Issuer'
              value: 'https://localhost:6001'
            }
            {
              name: 'Jwt__Audience'
              value: 'https://localhost:3000'
            }
            {
              name: 'Kestrel__Endpoints__WebApi__Protocols'
              value: 'Http1'
            }
            {
              name: 'Kestrel__Endpoints__WebApi__Url'
              value: 'http://+:5001'
            }
            {
              name: 'Kestrel__Endpoints__Grpc__Protocols'
              value: 'Http2'
            }
            {
              name: 'Kestrel__Endpoints__Grpc__Url'
              value: 'http://+:7777'
            }
            {
              name: 'KeyVaultUri'
              value: kv.properties.vaultUri
            }
            {
              name: 'DeployTest__Marker'
              value: 'bicep-revision-test-1'
            }
          ]
        }
      ]
    }
  }
}

resource identitySvc 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'identity-svc'
  location: resourceGroup().location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    environmentId: env.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true
        targetPort: 5001
        additionalPortMappings: [
          {
            external: false
            targetPort: 7778
          }
        ]
      }
      registries: [
        {
          server: 'techstoreacr.azurecr.io'
          username: 'techstoreacr'
          passwordSecretRef: 'acr-password'
        }
      ]
      secrets: [
        {
          name: 'acr-password'
          value: acrPassword
        }
        {
          name: 'jwt-key'
          value: jwtKey
        }
        {
          name: 'db-conn'
          value: identitySvcDbConnectionString
        }
        {
          name: 'ghn-token'
          value: ghnApiToken
        }
        {
          name: 'resend-api-key'
          value: resendApiKey
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'identity-svc'
          image: 'techstoreacr.azurecr.io/identity-svc:${identityImageTag}'
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: [
            {
              name: 'ASPNETCORE_ENVIRONMENT'
              value: 'Docker'
            }
            {
              name: 'ConnectionStrings__DefaultConnection'
              secretRef: 'db-conn'
            }
            {
              name: 'Jwt__Key'
              secretRef: 'jwt-key'
            }
            {
              name: 'Jwt__Issuer'
              value: 'https://localhost:6001'
            }
            {
              name: 'Jwt__Audience'
              value: 'https://localhost:3000'
            }
            {
              name: 'Kestrel__Endpoints__WebApi__Protocols'
              value: 'Http1'
            }
            {
              name: 'Kestrel__Endpoints__WebApi__Url'
              value: 'http://+:5001'
            }
            {
              name: 'Kestrel__Endpoints__Grpc__Protocols'
              value: 'Http2'
            }
            {
              name: 'Kestrel__Endpoints__Grpc__Url'
              value: 'http://+:7778'
            }
            {
              name: 'GHN__ApiToken'
              secretRef: 'ghn-token'
            }
            {
              name: 'EmailSettings__Provider'
              value: 'Resend'
            }
            {
              name: 'EmailSettings__Resend__From'
              value: 'noreply@ec.io.vn'
            }
            {
              name: 'EmailSettings__Resend__ApiKey'
              secretRef: 'resend-api-key'
            }
          ]
        }
      ]
    }
  }
}

resource searchSvc 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'search-svc'
  location: resourceGroup().location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    environmentId: env.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true
        targetPort: 5002
      }
      registries: [
        {
          server: 'techstoreacr.azurecr.io'
          username: 'techstoreacr'
          passwordSecretRef: 'acr-password'
        }
      ]
      secrets: [
        {
          name: 'acr-password'
          value: acrPassword
        }
        {
          name: 'jwt-key'
          value: jwtKey
        }
        {
          name: 'rabbitmq-conn'
          value: rabbitMqConnectionString
        }
        {
          name: 'mongo-conn'
          value: searchSvcDbConnectionString
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'search-svc'
          image: 'techstoreacr.azurecr.io/search-svc:${searchImageTag}'
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: [
            {
              name: 'ASPNETCORE_ENVIRONMENT'
              value: 'Docker'
            }
            {
              name: 'ASPNETCORE_URLS'
              value: 'http://+:5002'
            }
            {
              name: 'ConnectionStrings__MongoDbConnection'
              secretRef: 'mongo-conn'
            }
            {
              name: 'RabbitMq__ConnectionString'
              secretRef: 'rabbitmq-conn'
            }
            {
              name: 'Jwt__Key'
              secretRef: 'jwt-key'
            }
            {
              name: 'Jwt__Issuer'
              value: 'https://localhost:6001'
            }
            {
              name: 'Jwt__Audience'
              value: 'https://localhost:3000'
            }
            {
              name: 'GrpcProduct'
              value: 'http://product-svc.internal.${env.properties.defaultDomain}:7777'
            }
            {
              name: 'ProductServiceUrl'
              value: 'https://product-svc.internal.${env.properties.defaultDomain}'
            }
            {
              name: 'GrpcRecommendation'
              value: 'http://recommendation-svc-not-deployed-yet:7779'
            }
          ]
        }
      ]
    }
  }
}

resource gatewaySvc 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'gateway-svc'
  location: resourceGroup().location
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    environmentId: env.id
    workloadProfileName: 'Consumption'
    configuration: {
      ingress: {
        external: true
        targetPort: 6001
      }
      registries: [
        {
          server: 'techstoreacr.azurecr.io'
          username: 'techstoreacr'
          passwordSecretRef: 'acr-password'
        }
      ]
      secrets: [
        {
          name: 'acr-password'
          value: acrPassword
        }
        {
          name: 'jwt-key'
          value: jwtKey
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'gateway-svc'
          image: 'techstoreacr.azurecr.io/gateway-svc:${gatewayImageTag}'
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: [
            {
              name: 'ASPNETCORE_ENVIRONMENT'
              value: 'Docker'
            }
            {
              name: 'ASPNETCORE_URLS'
              value: 'http://+:6001'
            }
            {
              name: 'ClientApp'
              value: 'https://shop.ec.io.vn'
            }
            {
              name: 'Jwt__Key'
              secretRef: 'jwt-key'
            }
            {
              name: 'Jwt__Issuer'
              value: 'https://localhost:6001'
            }
            {
              name: 'Jwt__Audience'
              value: 'https://localhost:3000'
            }
            {
              name: 'ReverseProxy__Clusters__product__Destinations__productApi__Address'
              value: 'https://product-svc.internal.${env.properties.defaultDomain}/'
            }
            {
              name: 'ReverseProxy__Clusters__search__Destinations__searchApi__Address'
              value: 'https://search-svc.internal.${env.properties.defaultDomain}/'
            }
            {
              name: 'ReverseProxy__Clusters__identity__Destinations__identityApi__Address'
              value: 'https://identity-svc.internal.${env.properties.defaultDomain}/'
            }
            {
              name: 'ReverseProxy__Clusters__cart__Destinations__cartApi__Address'
              value: 'http://cart-svc-not-deployed-yet:5004/'
            }
            {
              name: 'ReverseProxy__Clusters__order__Destinations__orderApi__Address'
              value: 'http://order-svc-not-deployed-yet:5005/'
            }
            {
              name: 'ReverseProxy__Clusters__payment__Destinations__paymentApi__Address'
              value: 'http://payment-svc-not-deployed-yet:5006/'
            }
            {
              name: 'ReverseProxy__Clusters__comment__Destinations__commentApi__Address'
              value: 'http://comment-svc-not-deployed-yet:5007/'
            }
            {
              name: 'ReverseProxy__Clusters__review__Destinations__reviewApi__Address'
              value: 'http://review-svc-not-deployed-yet:5008/'
            }
            {
              name: 'ReverseProxy__Clusters__notification__Destinations__notificationApi__Address'
              value: 'http://notification-svc-not-deployed-yet:5009/'
            }
            {
              name: 'ReverseProxy__Clusters__recommendation__Destinations__recommendationApi__Address'
              value: 'http://recommendation-svc-not-deployed-yet:5010/'
            }
            {
              name: 'ReverseProxy__Clusters__voucher__Destinations__voucherApi__Address'
              value: 'http://voucher-svc-not-deployed-yet:5011/'
            }
          ]
        }
      ]
    }
  }
}
