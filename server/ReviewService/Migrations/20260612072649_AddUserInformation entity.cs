using System;
using Microsoft.EntityFrameworkCore.Migrations;
using Npgsql.EntityFrameworkCore.PostgreSQL.Metadata;

#nullable disable

namespace ReviewService.Migrations
{
    /// <inheritdoc />
    public partial class AddUserInformationentity : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            // Cố ý để trống: bảng "UserInformations" đã được tạo bởi migration
            // 20260609141410_add userinformation (định nghĩa giống hệt). Trước đây migration
            // này tạo lại lần nữa nên DB trống (vd. Azure Postgres mới) báo "relation already
            // exists" và cả chuỗi migration dừng, kéo theo thiếu OutboxState/ReviewImages.
            // DB cũ (Neon) đã ghi migration này vào __EFMigrationsHistory nên không bị ảnh hưởng.
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            // Để trống: bảng thuộc về migration 20260609141410 (Down của nó sẽ xóa bảng).
        }
    }
}
