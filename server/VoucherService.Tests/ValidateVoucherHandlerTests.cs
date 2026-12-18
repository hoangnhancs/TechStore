using NSubstitute;
using VoucherService.DTOs;
using VoucherService.Persistence;
using VoucherService.Repositories.Interface;
using VoucherService.Services.Voucher;
using VoucherEntity = VoucherService.Entities.Voucher;

namespace VoucherService.Tests;

/// <summary>
/// Unit test handler: không chạm DB thật. Repository/UnitOfWork được thay bằng bản giả (NSubstitute)
/// để chỉ kiểm tra logic của handler: voucher không tồn tại, bị tắt, hoặc hợp lệ.
/// </summary>
public class ValidateVoucherHandlerTests
{
    private readonly IVoucherRepository _voucherRepository = Substitute.For<IVoucherRepository>();
    private readonly ValidateVoucherHandler _handler;

    public ValidateVoucherHandlerTests()
    {
        var unitOfWork = Substitute.For<IVoucherUnitOfWork>();
        unitOfWork.VoucherRepository.Returns(_voucherRepository);
        _handler = new ValidateVoucherHandler(unitOfWork);
    }

    private static ValidateVoucherQuery Query(string code, long subTotal) => new()
    {
        Dto = new ValidateVoucherDto { Code = code, SubTotal = subTotal }
    };

    private static VoucherEntity NewVoucher(bool isActive) => new()
    {
        Code = "SALE10",
        Name = "Giảm 10%",
        Scope = VoucherEntity.DiscountScope.OrderTotal,
        Type = VoucherEntity.DiscountType.Percentage,
        Value = 10,
        IsActive = isActive
    };

    [Fact]
    public async Task Returns_404_when_voucher_does_not_exist()
    {
        _voucherRepository.GetByCodeAsync("NOPE", Arg.Any<CancellationToken>())
            .Returns((VoucherEntity?)null);

        var result = await _handler.Handle(Query("NOPE", 500_000), CancellationToken.None);

        Assert.False(result.IsSuccess);
        Assert.Equal(404, result.Code);
    }

    [Fact]
    public async Task Returns_404_when_voucher_is_inactive()
    {
        _voucherRepository.GetByCodeAsync("SALE10", Arg.Any<CancellationToken>())
            .Returns(NewVoucher(isActive: false));

        var result = await _handler.Handle(Query("SALE10", 500_000), CancellationToken.None);

        Assert.False(result.IsSuccess);
        Assert.Equal(404, result.Code);
    }

    [Fact]
    public async Task Returns_the_calculated_discount_for_an_active_voucher()
    {
        _voucherRepository.GetByCodeAsync("SALE10", Arg.Any<CancellationToken>())
            .Returns(NewVoucher(isActive: true));

        var result = await _handler.Handle(Query("SALE10", 500_000), CancellationToken.None);

        Assert.True(result.IsSuccess);
        Assert.NotNull(result.Value);
        Assert.Equal("SALE10", result.Value!.Code);
        Assert.Equal(50_000, result.Value.DiscountAmount); // 10% của 500.000
    }
}
