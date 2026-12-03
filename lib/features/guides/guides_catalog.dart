import 'package:pos_app/features/guides/guide.dart';

// ── Targets: the ids controls opt into with GuideTarget ──────────────────────

/// The first product on the sales screen (grid or list).
const kTargetFirstProduct = 'pos-first-product';

/// The cart button in the sales screen's bottom bar.
const kTargetOpenCart = 'pos-open-cart';

/// "Checkout • total" on the cart screen.
const kTargetCheckout = 'cart-checkout';

/// "Confirm & Charge" on the payment screen.
const kTargetConfirmCharge = 'payment-confirm';

// ── Make your first sale ─────────────────────────────────────────────────────

const kFirstSaleTitle = 'Make your first sale';
const kFirstSaleDescription =
    'Sell one item in the sample shop, from tap to receipt.';
const kFirstSaleStepProduct = 'Tap a product to add it to the sale.';
const kFirstSaleStepCart = 'Tap the cart button to see the sale.';
const kFirstSaleStepCheckout = 'Tap Checkout to take payment.';
const kFirstSaleStepConfirm = 'Cash is chosen for you. Tap Confirm & Charge.';
const kFirstSaleDone = 'Done. You made a sale and this is its receipt.';

bool _onReceipt(GuideWorld w) => w.under('/receipt/');

/// Tap a product, open the cart, check out, confirm: a real order in the
/// sample shop, ending on its receipt. Cash is already the payment
/// method, so there is no step for it.
final kFirstSaleGuide = Guide(
  id: 'first-sale',
  title: kFirstSaleTitle,
  description: kFirstSaleDescription,
  startRoute: '/pos',
  sampleShopOnly: true,
  doneText: kFirstSaleDone,
  steps: [
    GuideStep(
      target: kTargetFirstProduct,
      text: kFirstSaleStepProduct,
      // Payment only opens on a full cart; once paid, the cart is empty.
      isDone: (w) => w.cartItems > 0 || w.at('/payment') || _onReceipt(w),
    ),
    GuideStep(
      target: kTargetOpenCart,
      text: kFirstSaleStepCart,
      isDone: (w) => w.at('/cart') || w.at('/payment') || _onReceipt(w),
    ),
    GuideStep(
      target: kTargetCheckout,
      text: kFirstSaleStepCheckout,
      isDone: (w) => w.at('/payment') || _onReceipt(w),
    ),
    const GuideStep(
      target: kTargetConfirmCharge,
      text: kFirstSaleStepConfirm,
      isDone: _onReceipt,
    ),
  ],
);

/// Every guide, in the order Help > Learn lists them.
final kGuides = [kFirstSaleGuide];

/// The guide offered once after setup.
Guide get kFirstRunGuide => kFirstSaleGuide;
