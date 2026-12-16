using Shared.Web.Extensions;
using System.Text;
using GatewayService.Middleware;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;

DotNetEnv.Env.Load();

var builder = WebApplication.CreateBuilder(args);
builder.AddServiceKeyVault("gateway");

builder.Services.AddOpenApi();

builder.Services.AddReverseProxy()
    .LoadFromConfig(builder.Configuration.GetSection("ReverseProxy"));

// builder.Services.AddMemoryCache();
// builder.Services.AddHttpClient("IdentityService", client =>
// {
//     var identityServerUrl = builder.Configuration["IdentityServerUrl"]
//         ?? throw new InvalidOperationException("'IdentityServerUrl' configuration is missing.");
//     client.BaseAddress = new Uri(identityServerUrl);
// });

var jwtKey = builder.Configuration["Jwt:Key"]
    ?? throw new InvalidOperationException("'Jwt:Key' configuration is missing.");

builder.Services.AddAuthentication(options =>
{
    options.DefaultAuthenticateScheme = JwtBearerDefaults.AuthenticationScheme;
    options.DefaultChallengeScheme    = JwtBearerDefaults.AuthenticationScheme;
    options.DefaultScheme             = JwtBearerDefaults.AuthenticationScheme;
})
.AddJwtBearer(options =>
{
    options.TokenValidationParameters = new TokenValidationParameters
    {
        ValidateIssuer           = true,
        ValidateAudience         = true,
        ValidateLifetime         = true,
        ValidateIssuerSigningKey = true,
        ValidIssuer              = builder.Configuration["Jwt:Issuer"],
        ValidAudience            = builder.Configuration["Jwt:Audience"],
        IssuerSigningKey         = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwtKey))
    };
    options.Events = new JwtBearerEvents
    {
        OnMessageReceived = context =>
        {
            if (context.Request.Cookies.TryGetValue("access_token", out var token)
                && !string.IsNullOrEmpty(token))
            {
                context.Token = token;
            }
            return Task.CompletedTask;
        }
    };
});

builder.Services.AddCors(options =>
{
    options.AddPolicy("customPolicy", policy =>
    {
        var clientApp = builder.Configuration["ClientApp"]
            ?? throw new InvalidOperationException("'ClientApp' configuration is missing.");

        policy.AllowAnyHeader()
              .AllowAnyMethod()
              .AllowCredentials()
              .SetIsOriginAllowed(origin =>
              {
                  var uri = new Uri(origin);
                  var host = uri.Host;

                  // Root domain: bỏ "www." nếu có, để ClientApp=https://ec.io.vn hay https://www.ec.io.vn đều ra cùng root
                  var clientUri = new Uri(clientApp);
                  var clientHost = clientUri.Host;
                  var rootDomain = clientHost.StartsWith("www.", StringComparison.OrdinalIgnoreCase)
                      ? clientHost[4..]
                      : clientHost;

                  // Allow đúng root domain và mọi subdomain của nó (vd ec.io.vn, www.ec.io.vn, shop.ec.io.vn, ...)
                  if (host.Equals(rootDomain, StringComparison.OrdinalIgnoreCase))
                      return true;
                  if (host.EndsWith("." + rootDomain, StringComparison.OrdinalIgnoreCase))
                      return true;

                  // Allow all Vercel preview deployments (*.vercel.app)
                  return host.EndsWith(".vercel.app", StringComparison.OrdinalIgnoreCase);
              });
    });
});

var app = builder.Build();

if (app.Environment.IsDevelopment())
    app.MapOpenApi();

app.UseCors("customPolicy");
app.UseWebSockets();
// app.UseMiddleware<TokenRefreshMiddleware>();
app.UseAuthentication();
app.UseAuthorization();

app.MapReverseProxy();

app.Run();

