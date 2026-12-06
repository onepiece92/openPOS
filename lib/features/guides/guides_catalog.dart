import 'package:pos_app/core/providers/feature_flags.dart';
import 'package:pos_app/features/guides/guide.dart';

/// The guides' route to the close-day screen (kCloseDayRoute; repeated so
/// this catalogue imports nothing of the screens).
const _closeDayRoute = '/close-day';

// ── Targets: the ids controls opt into with GuideTarget ──────────────────────

/// The first product on the sales screen (grid or list).
const kTargetFirstProduct = 'pos-first-product';

/// The cart button in the sales screen's bottom bar.
const kTargetOpenCart = 'pos-open-cart';

/// "Checkout • total" on the cart screen.
const kTargetCheckout = 'cart-checkout';

/// "Confirm & Charge" on the payment screen.
const kTargetConfirmCharge = 'payment-confirm';

/// "Add product" on the Products screen (its button, or the empty state's).
const kTargetAddProduct = 'products-add';

/// "Add Product" at the bottom of the new-product form.
const kTargetSaveProduct = 'product-save';

/// "Save" (hold as a ticket) in the sales screen's bottom bar.
const kTargetHoldTicket = 'pos-hold-ticket';

/// The held-tickets bar on the sales screen.
const kTargetHeldBar = 'pos-held-bar';

/// The newest active ticket in the held-tickets sheet.
const kTargetHeldTicket = 'held-ticket-first';

/// "Open" (open the till) on the close-day screen.
const kTargetOpenTill = 'close-day-open';

/// "Close day" on the close-day screen.
const kTargetCloseDay = 'close-day-close';

/// "Close day" in the confirm dialog.
const kTargetConfirmClose = 'close-day-confirm';

/// "Clear search" / "Clear filters" on the sales screen when the search or
/// a filter shows no product.
const kTargetClearFilter = 'pos-clear-filter';

/// The line while a search or filter hides every product the step needs.
const kGuideClearFilterLine = 'No products match. Tap Clear to show them all.';

/// A search or filter on the sales screen that shows no product.
const _clearFilter =
    GuideDetour(target: kTargetClearFilter, text: kGuideClearFilterLine);

// ── Make your first sale ─────────────────────────────────────────────────────

const kFirstSaleTitle = 'Make your first sale';
const kFirstSaleDescription =
    'Sell one item in the sample shop, from tap to receipt.';
const kFirstSaleStepProduct = 'Tap a product to add it to the sale.';
const kFirstSaleStepCart = 'Tap the cart button to see the sale.';
const kFirstSaleStepCheckout = 'Tap Checkout to take payment.';
const kFirstSaleStepConfirm = 'Cash is chosen for you. Tap Confirm & Charge.';
const kFirstSaleDone = 'Done. You made a sale and this is its receipt.';

bool _onReceipt(GuideWorld w, GuideWorld _) => w.under('/receipt/');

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
  isFinished: _onReceipt,
  steps: [
    GuideStep(
      route: '/pos',
      targets: const [kTargetFirstProduct],
      text: kFirstSaleStepProduct,
      detours: const [_clearFilter],
      // Payment only opens on a full cart; once paid, the cart is empty.
      isDone: (w, _) => w.cartItems > 0 || w.at('/payment'),
    ),
    GuideStep(
      route: '/pos',
      targets: const [kTargetOpenCart],
      text: kFirstSaleStepCart,
      isDone: (w, _) => w.at('/cart') || w.at('/payment'),
    ),
    GuideStep(
      route: '/cart',
      targets: const [kTargetCheckout],
      text: kFirstSaleStepCheckout,
      isDone: (w, _) => w.at('/payment'),
    ),
    const GuideStep(
      route: '/payment',
      targets: [kTargetConfirmCharge],
      text: kFirstSaleStepConfirm,
      isDone: _onReceipt,
    ),
  ],
);

// ── Add a product ────────────────────────────────────────────────────────────

const kAddProductTitle = 'Add a product';
const kAddProductDescription = 'Add a product of your own, ready to sell.';
const kAddProductStepOpen = 'Tap Add product.';
const kAddProductStepSave = 'Type a name and a price, then tap Add Product.';
const kAddProductDone = 'Done. Your product is saved and ready to sell.';

bool _productAdded(GuideWorld w, GuideWorld start) =>
    w.products > start.products;

/// Products, Add product, a name and a price, save: a real product. It
/// runs in the real shop too: the product is the user's own and wanted,
/// and no sale or cash record is written.
final kAddProductGuide = Guide(
  id: 'add-product',
  title: kAddProductTitle,
  description: kAddProductDescription,
  startRoute: '/products',
  doneText: kAddProductDone,
  signals: const {GuideSignal.products},
  isFinished: _productAdded,
  steps: [
    GuideStep(
      route: '/products',
      targets: const [kTargetAddProduct],
      text: kAddProductStepOpen,
      isDone: (w, _) => w.at('/products/add'),
    ),
    const GuideStep(
      route: '/products/add',
      targets: [kTargetSaveProduct],
      text: kAddProductStepSave,
      isDone: _productAdded,
    ),
  ],
);

// ── Hold and reopen a ticket ─────────────────────────────────────────────────

const kHoldTicketTitle = 'Hold and reopen a ticket';
const kHoldTicketDescription =
    'Park a sale as a ticket, then bring it back, in the sample shop.';
const kHoldTicketStepProduct = 'Tap a product to start a sale.';
const kHoldTicketStepSave = 'Tap Save to hold this sale as a ticket.';
const kHoldTicketStepResume =
    'Tap the held tickets bar, then your ticket, to bring it back.';
const kHoldTicketDone = 'Done. Your ticket is back in the cart.';

bool _ticketHeld(GuideWorld w, GuideWorld start) =>
    w.heldTickets.difference(start.heldTickets).isNotEmpty ||
    _ticketResumed(w, start);

/// A ticket made during the guide is back in the cart.
bool _ticketResumed(GuideWorld w, GuideWorld start) {
  final id = w.resumedTicket;
  return id != null &&
      id != start.resumedTicket &&
      !start.heldTickets.contains(id) &&
      w.cartItems > 0;
}

/// A product, Save, the bar, the ticket: a ticket held and resumed. In the
/// sample shop: a practice ticket stays in the held list until it is sold
/// or deleted, and a real shop's tickets are real work.
final kHoldTicketGuide = Guide(
  id: 'hold-ticket',
  title: kHoldTicketTitle,
  description: kHoldTicketDescription,
  startRoute: '/pos',
  sampleShopOnly: true,
  needs: Feature.heldTickets,
  doneText: kHoldTicketDone,
  signals: const {GuideSignal.heldTickets},
  isFinished: _ticketResumed,
  steps: [
    GuideStep(
      route: '/pos',
      targets: const [kTargetFirstProduct],
      text: kHoldTicketStepProduct,
      detours: const [_clearFilter],
      isDone: (w, s) => w.cartItems > 0 || _ticketHeld(w, s),
    ),
    const GuideStep(
      route: '/pos',
      targets: [kTargetHoldTicket],
      text: kHoldTicketStepSave,
      isDone: _ticketHeld,
    ),
    const GuideStep(
      route: '/pos',
      targets: [kTargetHeldBar, kTargetHeldTicket],
      text: kHoldTicketStepResume,
      isDone: _ticketResumed,
    ),
  ],
);

// ── Close the day ────────────────────────────────────────────────────────────

const kCloseDayTitle = 'Close the day';
const kCloseDayDescription =
    'Open the till, count the cash and close the day, in the sample shop.';
const kCloseDayStepOpen = 'Enter the opening cash, then tap Open.';
const kCloseDayStepClose =
    'Enter the cash you counted, tap Close day, then confirm.';
const kCloseDayDone = 'Done. The day is closed and its summary is saved.';

bool _dayClosed(GuideWorld w, GuideWorld start) =>
    w.daysClosed > start.daysClosed;

/// Open the till, count, close, confirm: a closed day. In the sample shop:
/// a close is a cash record of the real books.
final kCloseDayGuide = Guide(
  id: 'close-day',
  title: kCloseDayTitle,
  description: kCloseDayDescription,
  startRoute: _closeDayRoute,
  sampleShopOnly: true,
  needs: Feature.endOfDay,
  doneText: kCloseDayDone,
  signals: const {GuideSignal.days},
  isFinished: _dayClosed,
  steps: [
    GuideStep(
      route: _closeDayRoute,
      targets: const [kTargetOpenTill],
      text: kCloseDayStepOpen,
      isDone: (w, s) => w.dayOpen || _dayClosed(w, s),
    ),
    const GuideStep(
      route: _closeDayRoute,
      targets: [kTargetCloseDay, kTargetConfirmClose],
      text: kCloseDayStepClose,
      isDone: _dayClosed,
    ),
  ],
);

/// Every guide, in the order Help > Learn lists them.
final kGuides = [
  kFirstSaleGuide,
  kAddProductGuide,
  kHoldTicketGuide,
  kCloseDayGuide,
];

/// The guide offered once after setup, by where the user is: the sample
/// shop's user makes a practice sale; a real shop's user adds a product
/// in their own shop (an offer to a real shop never leads into the sample
/// shop).
Guide firstRunGuideFor({required bool inSampleShop}) =>
    inSampleShop ? kFirstSaleGuide : kAddProductGuide;
