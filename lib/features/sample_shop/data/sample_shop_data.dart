import 'package:pos_app/features/sample_shop/data/sample_in.dart';
import 'package:pos_app/features/sample_shop/data/sample_ke.dart';
import 'package:pos_app/features/sample_shop/data/sample_np.dart';
import 'package:pos_app/features/sample_shop/data/sample_ph.dart';
import 'package:pos_app/features/sample_shop/data/sample_us.dart';
import 'package:pos_app/features/sample_shop/data/sample_zw.dart';

/// One product of a sample shop. [stock] null = not tracked; [stock] is
/// what is left on the shelf AFTER the sample sales (the loader stocks
/// the sold units on top, so the counts read as written here).
class SampleProduct {
  const SampleProduct(this.name, this.category, this.price,
      {this.stock, this.taxable = true});
  final String name;
  final String category;
  final double price;
  final int? stock;
  final bool taxable;
}

/// A sample shop: plain const data, read only when the sample shop is
/// loaded (nothing of it runs at start-up). Currency, timezone and the tax
/// name and rate come from the bundled country data
/// (assets/locales/country_defaults.json) unless [taxName] / [taxRate]
/// override them.
class SampleShopData {
  const SampleShopData({
    required this.code,
    required this.shopName,
    required this.products,
    required this.customers,
    this.taxName,
    this.taxRate,
  });

  /// ISO 3166 alpha-2, as in the country data.
  final String code;
  final String shopName;
  final List<SampleProduct> products;

  /// Invented names, no contact details.
  final List<String> customers;

  /// Overrides the country data's tax name and rate (percent).
  final String? taxName;
  final double? taxRate;

  /// The categories, in the order they first appear in [products].
  List<String> get categories => [
        for (final (i, p) in products.indexed)
          if (products.indexWhere((q) => q.category == p.category) == i)
            p.category,
      ];
}

/// The countries a sample shop exists for, in the order setup lists them.
const kSampleShopCountries = ['US', 'PH', 'IN', 'ZW', 'KE', 'NP'];

/// The sample shop of [code], or null when there is none.
SampleShopData? sampleShopFor(String code) => switch (code) {
      'US' => kSampleShopUS,
      'PH' => kSampleShopPH,
      'IN' => kSampleShopIN,
      'ZW' => kSampleShopZW,
      'KE' => kSampleShopKE,
      'NP' => kSampleShopNP,
      _ => null,
    };
