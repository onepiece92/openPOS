/// Every empty-screen title, sentence and button label in one place, so the
/// wording is cheap to change. Global wording, sentence case for buttons.
///
/// The Cloud backup strings live in `lib/features/cloud_backup` instead:
/// that module must stay compiled out of the offline build and nothing
/// outside it may import it.
library;

/// Route extra for Customers, Tables and Tax when a cart row opens them: the
/// screen then shows a back button (the cart is kept) instead of the menu.
const kBackToCartExtra = 'back-to-cart';

// ── Buttons ──────────────────────────────────────────────────────────────────
const kAddProduct = 'Add product';
const kAddCategory = 'Add category';
const kAddCustomer = 'Add customer';
const kAddExpense = 'Add expense';
const kAddTaxRate = 'Add tax rate';
const kAddTable = 'Add table';
const kStartSale = 'Start a sale';
const kBrowseProducts = 'Browse products';
const kCloseDayButton = 'Close day';
const kBackUpEverything = 'Back up everything';
const kTurnOn = 'Turn on';
const kClearSearch = 'Clear search';
const kClearFilter = 'Clear filter';
const kClearFilters = 'Clear filters';

// ── Sales ────────────────────────────────────────────────────────────────────
const kEmptySalesTitle = 'No products yet';
const kEmptySalesBody = 'Add a product to make your first sale.';

// ── Products ─────────────────────────────────────────────────────────────────
const kEmptyProductsTitle = 'No products yet';
const kEmptyProductsBody = 'Everything you sell is listed here.';

// ── Inventory ────────────────────────────────────────────────────────────────
const kEmptyInventoryTitle = 'No products yet';
const kEmptyInventoryBody = 'See how much of each product you have left.';
const kEmptyInventoryNoneTrackedTitle = 'No stock tracked yet';

// ── Categories ───────────────────────────────────────────────────────────────
const kEmptyCategoriesTitle = 'No categories yet';
const kEmptyCategoriesBody = 'Group your products so they are faster to find.';

// ── Customers ────────────────────────────────────────────────────────────────
const kEmptyCustomersTitle = 'No customers yet';
const kEmptyCustomersBody = "Keep your regular customers' details here.";

// ── Orders ───────────────────────────────────────────────────────────────────
const kEmptyOrdersTitle = 'No orders yet';
const kEmptyOrdersBody = 'Every sale you complete is saved here.';

// ── Expenses ─────────────────────────────────────────────────────────────────
const kEmptyExpensesTitle = 'No expenses yet';
const kEmptyExpensesBody = 'Record what you spend to run your business.';

// ── Tax ──────────────────────────────────────────────────────────────────────
const kEmptyTaxTitle = 'No tax rates yet';
const kEmptyTaxBody = 'Add the taxes you charge on sales.';

// ── Tables ───────────────────────────────────────────────────────────────────
const kEmptyTablesTitle = 'No tables yet';
const kEmptyTablesBody = 'Keep track of which table each order is for.';

// ── Cart ─────────────────────────────────────────────────────────────────────
const kEmptyCartTitle = 'Your cart is empty';
const kEmptyCartBody = 'Items you add to this sale appear here.';

// ── Reports ──────────────────────────────────────────────────────────────────
String emptyReportsTitle(String period) => 'No sales for $period';
const kEmptyReportsNeverSoldBody =
    'Your sales totals for this period appear here.';

// ── Past closes ──────────────────────────────────────────────────────────────
const kEmptyClosesTitle = 'No closed days yet';
const kEmptyClosesBody = 'Each day you close is saved here with its totals.';

// ── Held tickets ─────────────────────────────────────────────────────────────
const kEmptyHeldTitle = 'No held tickets';
const kEmptyHeldBody = 'Save a sale to finish it later.';
const kEmptyArchivedTitle = 'No archived tickets';
const kEmptyArchivedBody = 'Tickets you archive are kept here.';

// ── Audit log ────────────────────────────────────────────────────────────────
const kEmptyAuditTitle = 'No activity yet';
const kEmptyAuditBody = 'Important actions in your shop are recorded here.';

// ── Device backups ───────────────────────────────────────────────────────────
const kEmptyDeviceBackupsTitle = 'No automatic backups yet';
const kEmptyDeviceBackupsBody = 'Once your shop has data, a backup is made '
    'when you open the app, at most once a day.';
const kEmptyDeviceBackupsOffTitle = 'Automatic backups are off';
const kEmptyDeviceBackupsOffBody =
    'Turn them on to keep a copy of your shop on this device.';
const kEmptyDeviceBackupsSampleTitle = 'Automatic backups are paused';
const kEmptyDeviceBackupsSampleBody =
    'They resume when you leave the sample shop.';

// ── Bundle components ────────────────────────────────────────────────────────
const kEmptyComponentsTitle = 'No components added yet';
const kEmptyComponentsBody = 'Add the products that make up this bundle.';
const kPickerNoProducts = 'No products yet';
const kPickerNoMatch = 'No products match your search';

// ── No search or filter results (no teaching sentence) ───────────────────────
// Says "search" only when a search is all that is set.
const kNoFavoritesHint = 'No favorites yet — tap the star on any product';
const kNoResults = 'No results';
const kNoProductsMatchSearch = 'No products match your search';
const kNoProductsMatchFilter = 'No products match this filter';
const kNoCustomersMatch = 'No customers match your search';
const kNoExpensesInCategory = 'No expenses in this category';
String noOrdersMatch(String query) => 'No orders match "$query"';

// ── Dead-end rows and pickers on the cart ────────────────────────────────────
const kNoTablesDefined = 'No tables defined';
const kNoTaxRatesConfigured = 'No tax rates configured';
