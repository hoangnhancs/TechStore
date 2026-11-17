@secure()
param jwtKey string
@secure()
param rabbitMqConnectionString string
@secure()
param dbConnectionString string
@secure()
param acrPassword string
param imageTag string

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
    configuration: {
      ingress: {
        external: true
        targetPort: 5001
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
          value: dbConnectionString
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'product-svc'
          image: 'techstoreacr.azurecr.io/product-svc:${imageTag}'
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
