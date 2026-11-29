import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// India: a kirana store that also serves chai. GST 5% (cafe food and
/// most packaged goods), one line; loose staples, plain bread and milk are
/// not taxed.
const kSampleShopIN = SampleShopData(
  code: 'IN',
  shopName: 'Corner Kirana',
  taxName: 'GST',
  taxRate: 5,
  products: [
    SampleProduct('Chai', 'Chai & Coffee', 15),
    SampleProduct('Masala Chai', 'Chai & Coffee', 20),
    SampleProduct('Coffee', 'Chai & Coffee', 25),
    SampleProduct('Cold Coffee', 'Chai & Coffee', 60),
    SampleProduct('Samosa', 'Snacks', 15),
    SampleProduct('Vada Pav', 'Snacks', 20),
    SampleProduct('Bun Maska', 'Bakery', 30),
    SampleProduct('Biscuit Packet', 'Snacks', 10),
    SampleProduct('Rusk Packet', 'Bakery', 30),
    SampleProduct('Chips Packet', 'Snacks', 20),
    SampleProduct('Bread Loaf', 'Bakery', 45, stock: 3, taxable: false),
    SampleProduct('Pav (6 pcs)', 'Bakery', 30, stock: 20, taxable: false),
    SampleProduct('Milk 500ml', 'Grocery', 33, stock: 15, taxable: false),
    SampleProduct('Eggs (6)', 'Grocery', 48, taxable: false),
    SampleProduct('Atta (loose) 1kg', 'Grocery', 50, taxable: false),
    SampleProduct('Rice (loose) 1kg', 'Grocery', 60, taxable: false),
    SampleProduct('Sugar 1kg', 'Grocery', 52),
    SampleProduct('Salt 1kg', 'Grocery', 28, taxable: false),
    SampleProduct('Tea Powder 250g', 'Grocery', 120),
    SampleProduct('Cooking Oil 1L', 'Grocery', 150),
    SampleProduct('Instant Noodles', 'Snacks', 14),
    SampleProduct('Dal (loose) 1kg', 'Grocery', 130, taxable: false),
    SampleProduct('Mixed Namkeen 200g', 'Snacks', 55),
  ],
  customers: ['Rajesh Sharma', 'Priya Patel', 'Amit Verma'],
);
