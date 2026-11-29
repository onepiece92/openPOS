import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// Philippines: a neighbourhood sari-sari store.
const kSampleShopPH = SampleShopData(
  code: 'PH',
  shopName: 'Sari-Sari Store',
  products: [
    SampleProduct('Hot Coffee', 'Drinks', 35),
    SampleProduct('Iced Coffee', 'Drinks', 45),
    SampleProduct('Coffee Sachet 3-in-1', 'Drinks', 8),
    SampleProduct('Bottled Water 500ml', 'Drinks', 15),
    SampleProduct('Juice Pack', 'Drinks', 15),
    SampleProduct('Softdrink 200ml', 'Drinks', 20),
    SampleProduct('Pandesal (10 pcs)', 'Bread', 50, stock: 40),
    SampleProduct('Ensaymada', 'Bread', 25),
    SampleProduct('Pan de Coco', 'Bread', 12),
    SampleProduct('Loaf Bread', 'Bread', 75, stock: 3),
    SampleProduct('Chicharon', 'Snacks', 20),
    SampleProduct('Potato Chips Small', 'Snacks', 20),
    SampleProduct('Biscuit Pack', 'Snacks', 10),
    SampleProduct('Chocolate Bar', 'Snacks', 25),
    SampleProduct('Candy (piece)', 'Snacks', 1),
    SampleProduct('Egg (piece)', 'Pantry', 10, stock: 60, taxable: false),
    SampleProduct('Rice (1 kilo)', 'Pantry', 58, taxable: false),
    SampleProduct('Instant Noodles (cup)', 'Pantry', 28),
    SampleProduct('Canned Sardines', 'Pantry', 28),
    SampleProduct('Cooking Oil Sachet', 'Pantry', 15),
    SampleProduct('Sugar (1/4 kilo)', 'Pantry', 22),
    SampleProduct('Soy Sauce Sachet', 'Pantry', 5),
    SampleProduct('Shopping Bag', 'Household', 5, taxable: false),
    SampleProduct('Dishwashing Liquid sachet', 'Household', 10),
  ],
  customers: ['Maria Santos', 'Ramon Villanueva', 'Rosalie Reyes'],
);
