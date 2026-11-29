import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// United States: a cafe-and-convenience corner shop. The tax is an
/// EXAMPLE rate (US sales tax varies by state and city); the country data
/// has none, so it is set here and named as an example.
const kSampleShopUS = SampleShopData(
  code: 'US',
  shopName: 'Corner Shop',
  taxName: 'Sales tax (example rate)',
  taxRate: 8,
  products: [
    SampleProduct('Coffee', 'Drinks', 4.50),
    SampleProduct('Drip Coffee', 'Drinks', 3.00),
    SampleProduct('Latte', 'Drinks', 5.00),
    SampleProduct('Cappuccino', 'Drinks', 4.75),
    SampleProduct('Iced Tea', 'Drinks', 3.50),
    SampleProduct('Hot Chocolate', 'Drinks', 4.00),
    SampleProduct('Muffin', 'Bakery', 3.25, stock: 24),
    SampleProduct('Croissant', 'Bakery', 4.00, stock: 3),
    SampleProduct('Bread', 'Bakery', 6.50, stock: 12, taxable: false),
    SampleProduct('Cookie', 'Bakery', 2.75),
    SampleProduct('Bagel', 'Bakery', 2.50),
    SampleProduct('Cinnamon Roll', 'Bakery', 4.25),
    SampleProduct('Honey jar', 'Market', 9.00, taxable: false),
    SampleProduct('Jam jar', 'Market', 7.50, taxable: false),
    SampleProduct('Coffee beans bag', 'Market', 14.00, taxable: false),
    SampleProduct('Tote bag', 'Market', 18.00),
    SampleProduct('Sticker', 'Market', 2.50),
    SampleProduct('Bottled Water', 'Convenience', 1.75, taxable: false),
    SampleProduct('Soda Can', 'Convenience', 2.49),
    SampleProduct('Chips', 'Convenience', 2.99),
    SampleProduct('Candy Bar', 'Convenience', 1.99),
    SampleProduct('Granola Bar', 'Convenience', 1.79, taxable: false),
    SampleProduct('Gum', 'Convenience', 2.29),
  ],
  customers: ['Emily Johnson', 'Marcus Williams', 'Sarah Thompson'],
);
