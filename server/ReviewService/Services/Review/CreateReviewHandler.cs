using System.Security.Claims;
using AutoMapper;
using Contract.Review;
using MassTransit;
using MediatR;
using PhotoService;
using PhotoService.DTOs;
using ReviewService.DTOs;
using ReviewService.Entities;
using ReviewService.Persistence;
using Shared.Core.EF.Application;

namespace ReviewService.Services.Review
{
    public class CreateReviewHandler : IRequestHandler<CreateReviewCommand, AppResult<ReviewDto>>
    {

        private readonly IReviewUnitOfWork _unitOfWork;
        private readonly IMapper _mapper;
        private readonly IPublishEndpoint _publishEndpoint;
        private readonly IHttpContextAccessor _httpContextAccessor;
        private readonly IPhotoService _photoService;
        private readonly ILogger<CreateReviewHandler> _logger;

        public CreateReviewHandler(IReviewUnitOfWork unitOfWork,
            IMapper mapper,
            IPublishEndpoint publishEndpoint,
            IHttpContextAccessor httpContextAccessor,
            IPhotoService photoService,
            ILogger<CreateReviewHandler> logger)
        {
            _unitOfWork = unitOfWork;
            _mapper = mapper;
            _publishEndpoint = publishEndpoint;
            _httpContextAccessor = httpContextAccessor;
            _photoService = photoService;
            _logger = logger;
        }

        public async Task<AppResult<ReviewDto>> Handle(CreateReviewCommand request, CancellationToken cancellationToken)
        {
            if (request.Rating is < 1 or > 5)
                return AppResult<ReviewDto>.Failure("Rating phải từ 1 đến 5.", 400);

            var imageError = await ReviewImageRules.ValidateAsync(request.Images, cancellationToken);
            if (imageError != null)
                return AppResult<ReviewDto>.Failure(imageError, 400);

            var review = new Entities.Review
            {
                ProductId = request.ProductId,
                UserId = request.UserId,
                Content = request.Content,
                Rating = request.Rating
            };

            // Upload trước, lưu DB sau. Nếu lưu hỏng thì xoá file đã upload để không bị rác trên storage.
            var uploaded = new List<PhotoUploadResultDto>();
            try
            {
                foreach (var image in request.Images)
                {
                    var photo = await _photoService.UploadAsync(image, $"reviews/{review.Id}");
                    uploaded.Add(photo);
                    review.Images.Add(new ReviewImage
                    {
                        ReviewId = review.Id,
                        Url = photo.Url,
                        PublicId = photo.PublicId,
                        SortOrder = uploaded.Count - 1
                    });
                }

                await _unitOfWork.ReviewRepository.AddAsync(review, cancellationToken);
                await _publishEndpoint.Publish(new ReviewCreated
                {
                    ReviewId = review.Id,
                    ProductId = review.ProductId,
                    UserId = review.UserId,
                    Content = review.Content,
                    Rating = review.Rating
                }, cancellationToken);

                if (!await _unitOfWork.CommitAsync(cancellationToken))
                {
                    await DeleteUploadedAsync(uploaded);
                    return AppResult<ReviewDto>.Failure("Failed to create review", 400);
                }
            }
            catch
            {
                await DeleteUploadedAsync(uploaded);
                throw;
            }

            var user = _httpContextAccessor.HttpContext?.User;
            var dto = _mapper.Map<ReviewDto>(review);

            dto.UserName = user?.FindFirst(ClaimTypes.Name)?.Value ?? request.UserName;
            dto.UserDisplayName = user?.FindFirst("display_name")?.Value ?? request.UserName;
            dto.UserImageUrl = user?.FindFirst("image_url")?.Value ?? request.UserImageUrl;
            return AppResult<ReviewDto>.Success(dto);
        }

        private async Task DeleteUploadedAsync(List<PhotoUploadResultDto> uploaded)
        {
            foreach (var photo in uploaded)
            {
                try
                {
                    await _photoService.DeleteAsync(photo.PublicId);
                }
                catch (Exception ex)
                {
                    // Dọn dẹp thất bại không được che mất lỗi gốc
                    _logger.LogWarning(ex, "Could not delete orphaned review image {PublicId}", photo.PublicId);
                }
            }
        }
    }
}
