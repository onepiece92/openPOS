import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';

/// Germany: a corner café with a small kiosk counter. MwSt. 19% is the
/// shop's rate (drinks, non-food); food, sweets, milk and the newspaper
/// carry their own reduced 7%. All coffee drinks are kept at 19% (the
/// milk-drink rule is unclear; see the sample-shop notes).
const kSampleShopDE = SampleShopData(
  code: 'DE',
  shopName: 'Eck-Café',
  taxName: 'MwSt.',
  taxRate: 19,
  products: [
    SampleProduct('Espresso', 'Heißgetränke', 2.60),
    SampleProduct('Cappuccino', 'Heißgetränke', 3.80),
    SampleProduct('Latte Macchiato', 'Heißgetränke', 4.30),
    SampleProduct('Filterkaffee, Tasse', 'Heißgetränke', 2.80),
    SampleProduct('Tee, Kännchen', 'Heißgetränke', 3.50),
    SampleProduct('Heiße Schokolade', 'Heißgetränke', 3.90),
    SampleProduct('Mineralwasser, 0,5 l', 'Kaltgetränke', 1.90, stock: 24),
    SampleProduct('Limonade, 0,33 l', 'Kaltgetränke', 2.50, stock: 18),
    SampleProduct('Apfelschorle, 0,5 l', 'Kaltgetränke', 2.90),
    SampleProduct('Brötchen', 'Backwaren', 0.60, rate: 7),
    SampleProduct('Butterbrezel', 'Backwaren', 1.80, rate: 7),
    SampleProduct('Croissant', 'Backwaren', 1.90, rate: 7),
    SampleProduct('Käsebrötchen', 'Backwaren', 2.40, rate: 7),
    SampleProduct('Belegtes Brötchen mit Käse', 'Backwaren', 3.90, rate: 7),
    SampleProduct('Belegtes Brötchen mit Schinken', 'Backwaren', 4.20, rate: 7),
    SampleProduct('Stück Kuchen', 'Backwaren', 3.50, rate: 7),
    SampleProduct('Bratwurst im Brötchen', 'Snacks', 3.50, rate: 7),
    SampleProduct('Schokoriegel', 'Kiosk', 1.19, stock: 40, rate: 7),
    SampleProduct('Kaugummi', 'Kiosk', 1.29, rate: 7),
    SampleProduct('Chips, 150 g', 'Kiosk', 2.49, rate: 7),
    SampleProduct('Gummibärchen, 200 g', 'Kiosk', 1.99, rate: 7),
    SampleProduct('Schokolade, 100 g', 'Kiosk', 1.49, rate: 7),
    SampleProduct('Milch, 1 l', 'Kiosk', 1.29, rate: 7),
    SampleProduct('Zeitung', 'Kiosk', 2.90, stock: 3, rate: 7),
    SampleProduct('Feuerzeug', 'Kiosk', 1.50),
    SampleProduct('Taschentücher', 'Kiosk', 0.99),
  ],
  customers: ['Lukas Schneider', 'Annika Becker', 'Mehmet Yilmaz'],
);
