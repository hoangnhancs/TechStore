namespace ReviewService.Services.Review
{
    /// <summary>
    /// Container ảnh cho phép đọc public nên không được tin đuôi file / ContentType do client gửi:
    /// phải đọc vài byte đầu để chắc đó đúng là ảnh.
    /// </summary>
    public static class ReviewImageRules
    {
        public const int MaxImages = 5;
        public const long MaxImageBytes = 5 * 1024 * 1024;

        // Trả về null nếu hợp lệ, ngược lại là thông báo lỗi
        public static async Task<string?> ValidateAsync(IReadOnlyList<IFormFile> images, CancellationToken cancellationToken)
        {
            if (images.Count > MaxImages)
                return $"Chỉ được gửi tối đa {MaxImages} ảnh.";

            foreach (var image in images)
            {
                if (image.Length == 0 || image.Length > MaxImageBytes)
                    return $"Mỗi ảnh phải nhỏ hơn {MaxImageBytes / 1024 / 1024}MB và không được rỗng.";

                var header = new byte[12];
                await using var stream = image.OpenReadStream();
                var read = await stream.ReadAtLeastAsync(header, header.Length, throwOnEndOfStream: false, cancellationToken);

                var detected = Detect(header.AsSpan(0, read));
                var extension = Path.GetExtension(image.FileName).ToLowerInvariant();

                if (detected is null
                    || !detected.Value.Extensions.Contains(extension)
                    || !string.Equals(image.ContentType, detected.Value.ContentType, StringComparison.OrdinalIgnoreCase))
                {
                    return "Chỉ chấp nhận ảnh JPG, PNG hoặc WebP hợp lệ.";
                }
            }

            return null;
        }

        private static (string ContentType, string[] Extensions)? Detect(ReadOnlySpan<byte> header)
        {
            if (header.StartsWith(new byte[] { 0xFF, 0xD8, 0xFF }))
                return ("image/jpeg", [".jpg", ".jpeg"]);

            if (header.StartsWith(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A }))
                return ("image/png", [".png"]);

            if (header.Length >= 12 && header[..4].SequenceEqual("RIFF"u8) && header[8..12].SequenceEqual("WEBP"u8))
                return ("image/webp", [".webp"]);

            return null;
        }
    }
}
