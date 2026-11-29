import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// Zimbabwe: a corner tuck shop, priced in US dollars (as tuck shops
/// sell), with VAT 15.5% (the standard rate from 1 January 2026; the
/// bundled country data has ZWG and no tax). Basic foods are not taxed.
/// The items whose tax treatment was still under review (eggs, mahewu,
/// maputi, peanuts) are left out.
const kSampleShopZW = SampleShopData(
  code: 'ZW',
  shopName: 'Corner Tuck Shop',
  currency: 'USD',
  symbol: r'$',
  taxName: 'VAT',
  taxRate: 15.5,
  products: [
    SampleProduct('Bread, white loaf', 'Bakery', 1.00,
        stock: 12, taxable: false),
    SampleProduct('Brown bread loaf', 'Bakery', 1.20, taxable: false),
    SampleProduct('Scone', 'Bakery', 0.50),
    SampleProduct('Doughnut', 'Bakery', 0.50),
    SampleProduct('Meat pie', 'Hot snacks', 1.50),
    SampleProduct('Sausage roll', 'Hot snacks', 1.00),
    SampleProduct('Chips, small portion', 'Hot snacks', 1.00),
    SampleProduct('Chips, large portion', 'Hot snacks', 2.00),
    SampleProduct('Sadza with beef stew', 'Hot snacks', 3.00),
    SampleProduct('Sadza with beans', 'Hot snacks', 2.00),
    SampleProduct('Tea, cup', 'Drinks', 0.50),
    SampleProduct('Coffee, cup', 'Drinks', 0.75),
    SampleProduct('Soft drink, 300ml bottle', 'Drinks', 0.75, stock: 24),
    SampleProduct('Soft drink, 2L bottle', 'Drinks', 2.50, stock: 6),
    SampleProduct('Orange cordial, 2L', 'Drinks', 3.50),
    SampleProduct('Bottled water, 500ml', 'Drinks', 0.50, stock: 30),
    SampleProduct('Potato crisps, small pack', 'Snacks', 0.50),
    SampleProduct('Biscuits, pack', 'Snacks', 1.00),
    SampleProduct('Sweets, 5 pieces', 'Snacks', 0.25),
    SampleProduct('Maize meal, 2kg', 'Groceries', 2.50,
        stock: 3, taxable: false),
    SampleProduct('Cooking oil, 750ml', 'Groceries', 2.00, taxable: false),
    SampleProduct('Sugar, 1kg', 'Groceries', 2.00, taxable: false),
    SampleProduct('Fresh milk, 500ml', 'Groceries', 1.00, taxable: false),
  ],
  customers: ['Tendai Moyo', 'Rudo Chikwanha', 'Blessing Ndlovu'],
);
