using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Claims;
using System.Threading.Tasks;
using ReviewService.DTOs;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using ReviewService.SignalR;
using Shared.Web.Controller;
using ReviewService.Services.Review;

namespace ReviewService.Controllers
{
    [ApiController]
    [Route("api/[controller]")]
    public class ReviewController(IHubContext<ReviewHub> hubContext) : BaseApiController
    {
        [HttpPost("create")]
        // 5 ảnh x 5MB, cộng thêm phần text của form
        [RequestSizeLimit(26 * 1024 * 1024)]
        public async Task<IActionResult> Create([FromForm] CreateReviewDto reviewDto)
        {
            var userId = User.FindFirstValue(ClaimTypes.NameIdentifier);
            if (string.IsNullOrEmpty(userId))
            {
                return Unauthorized("User is not authenticated.");
            }
            var result = await Mediator.Send(new CreateReviewCommand
            {
                ProductId = reviewDto.ProductId,
                UserId = userId,
                UserName = User.FindFirstValue(ClaimTypes.Name),
                UserImageUrl = User.FindFirstValue("image_url"),
                Rating = reviewDto.Rating,
                Content = reviewDto.Content,
                Images = reviewDto.Images
            });

            // Đẩy review mới cho mọi người đang xem sản phẩm (kể cả người gửi)
            if (result.IsSuccess && result.Value != null)
            {
                await hubContext.Clients.Group(result.Value.ProductId).SendAsync("ReceiveReview", result.Value);
            }

            return HandleAppResult(result);
        }
        // [HttpGet("comments/{commentId}")]
        // public async Task<IActionResult> GetCommentById(string commentId)
        // {
        //     return HandleAppResult(await Mediator.Send(new GetCommentByIdQuery { CommentId = commentId }));
        // }
        // [HttpGet("comments")]
        // public async Task<IActionResult> GetCommentsByProductId([FromQuery]string productId)
        // {
        //     return HandleAppResult(await Mediator.Send(new GetListCommentsByProductIdQuery { ProductId = productId }));

        // }
    }
}