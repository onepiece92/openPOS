import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// Nepal: a kirana pasal with chiya and khaja (owner-reviewed prices for
/// Milk Chiya, Samosa and Instant Noodles; sugar taxable at the standard
/// VAT rate).
const kSampleShopNP = SampleShopData(
  code: 'NP',
  shopName: 'Kirana Pasal',
  products: [
    SampleProduct('Chiya', 'Chiya & Coffee', 30),
    SampleProduct('Milk Chiya', 'Chiya & Coffee', 35),
    SampleProduct('Black Chiya', 'Chiya & Coffee', 25),
    SampleProduct('Coffee', 'Chiya & Coffee', 90),
    SampleProduct('Cold Coffee', 'Chiya & Coffee', 180),
    SampleProduct('Veg Momo', 'Khaja', 180),
    SampleProduct('Buff Momo', 'Khaja', 200),
    SampleProduct('Samosa', 'Khaja', 25),
    SampleProduct('Chatpate', 'Khaja', 60),
    SampleProduct('Sel Roti', 'Khaja', 25, stock: 20),
    SampleProduct('Puri Tarkari', 'Khaja', 120),
    SampleProduct('Bread Loaf', 'Bakery', 80, stock: 3),
    SampleProduct('Biscuit Packet', 'Snacks', 20),
    SampleProduct('Instant Noodles', 'Snacks', 25),
    SampleProduct('Chips Packet', 'Snacks', 30),
    SampleProduct('Mix Namkeen', 'Snacks', 50),
    SampleProduct('Bottled Water 1L', 'Drinks', 25),
    SampleProduct('Soft Drink 500ml', 'Drinks', 60),
    SampleProduct('Egg (1)', 'Kirana', 20, stock: 30, taxable: false),
    SampleProduct('Rice 1kg', 'Kirana', 110, taxable: false),
    SampleProduct('Dal 1kg', 'Kirana', 200, taxable: false),
    SampleProduct('Sugar 1kg', 'Kirana', 115),
    SampleProduct('Cooking Oil 1L', 'Kirana', 260, taxable: false),
    SampleProduct('Salt 1kg', 'Kirana', 30, taxable: false),
  ],
  customers: ['Sunita Shrestha', 'Ramesh Thapa', 'Anita Gurung'],
);
