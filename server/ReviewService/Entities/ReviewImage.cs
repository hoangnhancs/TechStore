using Shared.Core.EF.Domain.Entities;

namespace ReviewService.Entities
{
    public class ReviewImage : BaseEntity<string>
    {
        public required string ReviewId { get; set; }
        public required string Url { get; set; }
        // Tên blob (hoặc public id), cần để xoá file trên storage
        public required string PublicId { get; set; }
        public int SortOrder { get; set; }

        public ReviewImage() : base(Guid.NewGuid().ToString())
        {
        }
    }
}
