# Known issues

Defects that are recorded but not yet fixed, each with the test that proves it.

## D5: Top products ex-VAT split with mixed included and added-on VAT

Top products ex-VAT split misallocates price-included VAT when one sale mixes included and added-on rates; total unaffected; fix with per-line included-tax column in schema v17 (with per-item refunds).

- Where: `OrdersDao.topSellingProductsForPeriod` (`lib/core/database/daos/orders_dao.dart`) shares the order's included VAT over every line by that line's share of all line tax, added-on tax included.
- Example: one sale of product A at 113 with only 13% included and product B at 100 with only 10% added on. Expected A 100.00 and B 100.00. Actual A 105.65 and B 94.35.
- Proof: `test/core/database/top_products_mixed_vat_test.dart`, skipped with `known issue D5, fixed in schema v17`. Remove the skip when the fix lands.
