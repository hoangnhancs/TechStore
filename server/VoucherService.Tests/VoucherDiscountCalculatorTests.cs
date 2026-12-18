using VoucherService.Services;
using VoucherEntity = VoucherService.Entities.Voucher;

namespace VoucherService.Tests;

/// <summary>
/// Unit test thuần logic: VoucherDiscountCalculator là pure function (không DB, không side effect)
/// nên không cần mock gì — đưa input vào, kiểm tra số tiền giảm.
/// </summary>
public class VoucherDiscountCalculatorTests
{
    private static long Calc(
        VoucherEntity.DiscountScope scope,
        VoucherEntity.DiscountType type,
        decimal value,
        long subTotal = 0,
        long shippingCost = 0,
        long? maxDiscount = null,
        List<VoucherDiscountCalculator.CalcItem>? items = null,
        List<string>? applicableProductIds = null)
        => VoucherDiscountCalculator.Calculate(
            scope, type, value, maxDiscount, subTotal, shippingCost, items, applicableProductIds);

    [Fact]
    public void Percentage_on_order_total_is_a_percent_of_subtotal()
    {
        var discount = Calc(VoucherEntity.DiscountScope.OrderTotal, VoucherEntity.DiscountType.Percentage,
            value: 10, subTotal: 500_000);

        Assert.Equal(50_000, discount);
    }

    [Fact]
    public void Percentage_is_capped_by_max_discount_amount()
    {
        // 20% của 1.000.000 = 200.000, nhưng trần giảm là 100.000
        var discount = Calc(VoucherEntity.DiscountScope.OrderTotal, VoucherEntity.DiscountType.Percentage,
            value: 20, subTotal: 1_000_000, maxDiscount: 100_000);

        Assert.Equal(100_000, discount);
    }

    [Fact]
    public void Percentage_is_rounded_down()
    {
        // 15% của 999 = 149,85 -> làm tròn xuống 149 (không bao giờ giảm nhiều hơn tính toán)
        var discount = Calc(VoucherEntity.DiscountScope.OrderTotal, VoucherEntity.DiscountType.Percentage,
            value: 15, subTotal: 999);

        Assert.Equal(149, discount);
    }

    [Fact]
    public void Fixed_amount_never_exceeds_the_base_amount()
    {
        // Voucher giảm 50.000 cho đơn chỉ 30.000 -> chỉ giảm tối đa 30.000 (không âm tiền)
        var discount = Calc(VoucherEntity.DiscountScope.OrderTotal, VoucherEntity.DiscountType.FixedAmount,
            value: 50_000, subTotal: 30_000);

        Assert.Equal(30_000, discount);
    }

    [Fact]
    public void Shipping_scope_discounts_only_the_shipping_cost()
    {
        // Subtotal lớn nhưng voucher chỉ áp cho phí ship (20.000), giảm cố định 30.000 -> chỉ giảm 20.000
        var discount = Calc(VoucherEntity.DiscountScope.ShippingFee, VoucherEntity.DiscountType.FixedAmount,
            value: 30_000, subTotal: 900_000, shippingCost: 20_000);

        Assert.Equal(20_000, discount);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-5_000)]
    public void Zero_or_negative_base_amount_gives_no_discount(long subTotal)
    {
        var discount = Calc(VoucherEntity.DiscountScope.OrderTotal, VoucherEntity.DiscountType.FixedAmount,
            value: 10_000, subTotal: subTotal);

        Assert.Equal(0, discount);
    }

    [Fact]
    public void Product_scope_only_counts_applicable_products()
    {
        var items = new List<VoucherDiscountCalculator.CalcItem>
        {
            new("A", Quantity: 2, UnitPrice: 100_000), // 200.000 (được áp)
            new("B", Quantity: 1, UnitPrice: 50_000),  //  50.000 (không được áp)
        };

        var discount = Calc(VoucherEntity.DiscountScope.ProductPrice, VoucherEntity.DiscountType.Percentage,
            value: 10, items: items, applicableProductIds: ["A"]);

        Assert.Equal(20_000, discount); // 10% của 200.000
    }

    [Fact]
    public void Product_scope_without_product_list_applies_to_every_item()
    {
        var items = new List<VoucherDiscountCalculator.CalcItem>
        {
            new("A", 2, 100_000),
            new("B", 1, 50_000),
        };

        var discount = Calc(VoucherEntity.DiscountScope.ProductPrice, VoucherEntity.DiscountType.Percentage,
            value: 10, items: items, applicableProductIds: null);

        Assert.Equal(25_000, discount); // 10% của 250.000
    }

    [Fact]
    public void Product_scope_with_no_matching_item_gives_no_discount()
    {
        var items = new List<VoucherDiscountCalculator.CalcItem> { new("B", 1, 50_000) };

        var discount = Calc(VoucherEntity.DiscountScope.ProductPrice, VoucherEntity.DiscountType.FixedAmount,
            value: 10_000, items: items, applicableProductIds: ["A"]);

        Assert.Equal(0, discount);
    }
}
