# Receipt and cashier layout adjustments

## Scope
These UI density changes are limited to the receipt product picker and the shared issue/sales cashier. They do not alter inventory calculations, document types, approval rules, pricing, or stock movements.

## Receipt product picker
File: `lib/main.dart`, method `_openReceiptTransaction`.

- Product grid changed from 4 to 5 columns.
- Tile main-axis extent reduced from 58 to 50 logical pixels.
- Product icon reduced from 12 to 9 logical pixels.
- Product name typography reduced from 8 to 7; base-unit label from 7 to 6.
- The product name and base unit remain visible in each tile, with existing ellipsis behavior.

## Issue and sales cashier keypad
File: `lib/main.dart`, shared method `_openIssueCashier`.

- The quantity display is set to 18 logical pixels.
- Keypad digit/shortcut labels are set to 12 logical pixels.
- Both standard issue and sales use this shared cashier method, so the same typography adjustment applies to both.
- The keypad layout, quantity shortcuts, unit selection, and Add-to-cart behavior are unchanged.

## Multi-device cashier compatibility
These visual changes do not implement device synchronization. Future multi-device sales must preserve a stable device identifier and unique transaction identifier, and the sync layer must be idempotent so retrying an upload cannot create duplicate sales documents. Sales, standard issues, and receipts remain separate document classifications and analytics streams.
