using IdentityService.Grpc;
using MassTransit;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using OrderService.Consumers;
using OrderService.Data;
using OrderService.Persistence;
using OrderService.RequestHelpers;
using OrderService.Saga;
using OrderService.Services;
using OrderService.SettingConfig;
using OrderService.SignalR;
using OrderService.Workers;
using ProductService.Grpc;
using Quartz;
using Shared.Web.Extensions;
using VoucherService.Grpc;


DotNetEnv.Env.Load();

var builder = WebApplication.CreateBuilder(args);
builder.AddServiceKeyVault("order");

builder.Services.AddOpenApi();
builder.Services.AddSharedControllers();

builder.Services.AddDbContext<OrderSvcDbContext>(opt =>
    opt.UseNpgsql(builder.Configuration.GetConnectionString("DefaultConnection")));

builder.Services.AddJwtFromCookieAuthentication(builder.Configuration);
builder.Services.AddHttpContextAccessor();

builder.Services.AddMediatR(cfg =>
    cfg.RegisterServicesFromAssembly(typeof(Program).Assembly));

builder.Services.AddAutoMapper(typeof(MappingProfiles).Assembly);

builder.Services.AddMassTransit(x =>
{
    x.AddEntityFrameworkOutbox<OrderSvcDbContext>(o =>
    {
        o.QueryDelay = TimeSpan.FromHours(24);
        o.UsePostgres();
        o.UseBusOutbox();
    }); // Configure outbox to use the existing DbContext and Postgres

    x.AddSagaStateMachine<OrderSagaStateMachine, OrderSagaState>()
        .EntityFrameworkRepository(r =>
        {
            r.ExistingDbContext<OrderSvcDbContext>();
            r.UsePostgres();
            r.ConcurrencyMode = ConcurrencyMode.Pessimistic;
        });

    x.AddConsumer<ConfirmOrderConsumer>();
    x.AddConsumer<CancelOrderConsumer>();
    x.AddConsumer<SetOrderWaitingForConfirmationConsumer>();
    x.AddConsumer<ConfirmCodOrderConsumer>();
    x.AddConsumer<RetryPaymentConsumer>();
    x.AddConsumer<OrderNotificationConsumer>();

    x.SetEndpointNameFormatter(new KebabCaseEndpointNameFormatter("order", false)); // Use kebab-case for endpoint names, with "order" as the prefix

    x.AddQuartzConsumers(); // Add Quartz consumers for scheduled tasks

    x.UsingRabbitMq((context, cfg) =>
    {
        // cfg.Host(builder.Configuration["RabbitMQ:Host"] ?? "localhost", "/", h =>
        // {
        //     h.Username(builder.Configuration["RabbitMQ:Username"] ?? "guest");
        //     h.Password(builder.Configuration["RabbitMQ:Password"] ?? "guest");
        // });
        cfg.Host(builder.Configuration["RabbitMq:ConnectionString"]);

        // Retry on PostgreSQL serialization failures (40001) caused by concurrent saga updates
        cfg.UseMessageRetry(r =>
        {
            r.Handle<PostgresException>(ex => ex.SqlState == "40001");
            r.Intervals(50, 150, 500, 1000, 3000);
        });

        // Option 1: RabbitMQ Delayed Plugin
        // Ưu: delay message trực tiếp trong RabbitMQ → survive app restart
        // Nhược: cần cài plugin, phụ thuộc cấu hình persistence của RabbitMQ
        // cfg.UseDelayedMessageScheduler();


        // Option 2: MassTransit transport-based scheduler
        // Ưu: đơn giản, không cần Quartz
        // Nhược: phụ thuộc transport (RabbitMQ không có delayed plugin → không delay đúng),
        // không persistent như Quartz
        // cfg.UsePublishMessageScheduler();


        // Option 3: Quartz + persistent store
        // Ưu: job lưu DB → survive cả app restart lẫn RabbitMQ restart
        // Nhược: setup phức tạp hơn, cần tạo bảng QRTZ_*
        cfg.UseMessageScheduler(new Uri("queue:quartz"));

        cfg.ConfigureEndpoints(context);
    });
});

builder.Services.AddQuartz(q =>
{
    // q.UseMicrosoftDependencyInjectionJobFactory();

    // Option A: In-memory (dev/test)
    // q.UseInMemoryStore();

    // Option B: Persistent store (production)
    q.UseDefaultThreadPool(tp => tp.MaxConcurrency = 10);
    q.UsePersistentStore(s =>
    {
        s.UseProperties = true;
        s.UsePostgres(builder.Configuration["ConnectionStrings:DefaultConnection"] ?? throw new InvalidOperationException("'ConnectionStrings:DefaultConnection' is not configured."));
        s.UseNewtonsoftJsonSerializer(); // Removed: Not a Quartz method
    });
});
// Set Quartz serializer type to 'json' for persistent store
// builder.Services.Configure<QuartzOptions>(options =>
// {
//     options["quartz.serializer.type"] = "json";
// });

// Reduce how often Quartz polls Postgres for due triggers so Neon can auto-suspend
builder.Services.Configure<QuartzOptions>(options =>
{
    options["quartz.scheduler.idleWaitTime"] = TimeSpan.FromHours(24).TotalMilliseconds.ToString("F0");
    // MisfireHandler runs on its own thread and defaults to MisfireThreshold (60s) if not set separately
    options["quartz.jobStore.misfireHandlerFrequency"] = TimeSpan.FromHours(24).TotalMilliseconds.ToString("F0");
});

builder.Services.AddQuartzHostedService(q => q.WaitForJobsToComplete = true);


builder.Services.AddGrpcClient<GrpcProduct.GrpcProductClient>(o =>
    o.Address = new Uri(builder.Configuration["GrpcProduct"]
        ?? throw new InvalidOperationException("'GrpcProduct' address is not configured.")))
    .ConfigureChannel(o => o.HttpHandler = new SocketsHttpHandler
    {
        PooledConnectionIdleTimeout = TimeSpan.FromMinutes(5),
        KeepAlivePingDelay = TimeSpan.FromSeconds(60),
        KeepAlivePingTimeout = TimeSpan.FromSeconds(30),
        EnableMultipleHttp2Connections = true
    });
builder.Services.AddGrpcClient<GrpcIdentity.GrpcIdentityClient>(o =>
    o.Address = new Uri(builder.Configuration["GrpcIdentity"]
        ?? throw new InvalidOperationException("'GrpcIdentity' address is not configured.")))
    .ConfigureChannel(o => o.HttpHandler = new SocketsHttpHandler
    {
        PooledConnectionIdleTimeout = TimeSpan.FromMinutes(5),
        KeepAlivePingDelay = TimeSpan.FromSeconds(60),
        KeepAlivePingTimeout = TimeSpan.FromSeconds(30),
        EnableMultipleHttp2Connections = true
    });
builder.Services.AddGrpcClient<GrpcVoucher.GrpcVoucherClient>(o =>
    o.Address = new Uri(builder.Configuration["GrpcVoucher"]
        ?? throw new InvalidOperationException("'GrpcVoucher' address is not configured.")))
    .ConfigureChannel(o => o.HttpHandler = new SocketsHttpHandler
    {
        PooledConnectionIdleTimeout = TimeSpan.FromMinutes(5),
        KeepAlivePingDelay = TimeSpan.FromSeconds(60),
        KeepAlivePingTimeout = TimeSpan.FromSeconds(30),
        EnableMultipleHttp2Connections = true
    });

builder.Services.Configure<PaymentOptions>(
    builder.Configuration.GetSection("PaymentOptions"));

builder.Services.AddScoped<GrpcProductClient>();
builder.Services.AddScoped<GrpcIdentityClient>();
builder.Services.AddScoped<IOrderUnitOfWork, OrderUnitOfWork>();
// builder.Services.AddHostedService<UserInforSyncWorker>();
builder.Services.AddSignalR();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddHttpContextAccessor();

var app = builder.Build();

try
{
    using var scope = app.Services.CreateScope();
    var context = scope.ServiceProvider.GetRequiredService<OrderSvcDbContext>();
    await context.Database.MigrateAsync();

    // Quartz's persistent store needs its own QRTZ_* schema — not managed by EF Core migrations.
    // Only bootstrap when missing: the script DROPs+recreates its tables, so running it on every
    // startup would wipe any in-flight scheduled triggers (payment/COD expiry) on a normal restart.
    var connectionString = builder.Configuration["ConnectionStrings:DefaultConnection"]
        ?? throw new InvalidOperationException("'ConnectionStrings:DefaultConnection' is not configured.");
    await using var conn = new NpgsqlConnection(connectionString);
    await conn.OpenAsync();
    // Cast to ::text — reading the raw 'regclass' OID type through ExecuteScalarAsync's object
    // return throws InvalidCastException in Npgsql; text has an unambiguous CLR mapping (string).
    var quartzTableExists = await new NpgsqlCommand("SELECT to_regclass('public.qrtz_job_details')::text", conn).ExecuteScalarAsync();
    if (quartzTableExists is null or DBNull)
    {
        var assembly = typeof(Program).Assembly;
        await using var resourceStream = assembly.GetManifestResourceStream("OrderService.Data.tables_postgres.sql")
            ?? throw new InvalidOperationException("Embedded resource 'tables_postgres.sql' not found.");
        using var reader = new StreamReader(resourceStream);
        var script = await reader.ReadToEndAsync();
        await using var cmd = new NpgsqlCommand(script, conn);
        await cmd.ExecuteNonQueryAsync();
    }
}
catch (Exception ex)
{
    var logger = app.Services.GetRequiredService<ILogger<Program>>();
    logger.LogError(ex, "An error occurred while migrating the database.");
}

if (app.Environment.IsDevelopment())
    app.MapOpenApi();

app.UseSharedMiddleware();
app.UseAuthentication();
app.UseAuthorization();

app.MapControllers();
app.MapHub<OrderHub>("/hubs/order");

app.Run();

