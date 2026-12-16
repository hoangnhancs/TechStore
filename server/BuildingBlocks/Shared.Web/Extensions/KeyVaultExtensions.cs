using Azure.Extensions.AspNetCore.Configuration.Secrets;
using Azure.Identity;
using Azure.Security.KeyVault.Secrets;
using Microsoft.AspNetCore.Builder;
using Microsoft.Extensions.Configuration;

namespace Shared.Web.Extensions
{
    public static class KeyVaultExtensions
    {
        /// <summary>
        /// Nạp secret từ Key Vault dùng chung khi có cấu hình "KeyVaultUri" (không có thì bỏ qua).
        /// Service chỉ đọc secret "{serviceName}--*" và "shared--*", rồi bỏ tiền tố:
        /// "review--ConnectionStrings--DefaultConnection" => "ConnectionStrings:DefaultConnection".
        /// </summary>
        public static WebApplicationBuilder AddServiceKeyVault(this WebApplicationBuilder builder, string serviceName)
        {
            var keyVaultUri = builder.Configuration["KeyVaultUri"];
            if (!string.IsNullOrEmpty(keyVaultUri))
            {
                builder.Configuration.AddAzureKeyVault(
                    new Uri(keyVaultUri),
                    new DefaultAzureCredential(),
                    new PrefixKeyVaultSecretManager(serviceName));
            }

            return builder;
        }

        private sealed class PrefixKeyVaultSecretManager(string serviceName) : KeyVaultSecretManager
        {
            private const string Separator = "--";
            private readonly string[] _prefixes = [serviceName + Separator, "shared" + Separator];

            public override bool Load(SecretProperties secret) =>
                _prefixes.Any(p => secret.Name.StartsWith(p, StringComparison.OrdinalIgnoreCase));

            public override string GetKey(KeyVaultSecret secret) =>
                secret.Name[(secret.Name.IndexOf(Separator, StringComparison.Ordinal) + Separator.Length)..]
                    .Replace(Separator, ConfigurationPath.KeyDelimiter);
        }
    }
}
