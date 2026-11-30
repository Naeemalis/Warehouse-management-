# Product barcode workflow

NaeemSoft WMS stores product barcodes in the local SQLite database.

- Every product receives a unique internal EAN-13 barcode when no supplier/manufacturer barcode is supplied.
- Internal codes use the restricted in-store `20` prefix and are for this installation's internal identification; they are not a GS1 company prefix and must not be represented as a manufacturer GTIN.
- Existing supplier/manufacturer barcodes can be entered when creating a product.
- Product import/export files include the primary barcode, so a catalog transfer preserves the product's main scan code.
- Additional barcodes can be assigned to the whole product or a specific unit from the product card's **Manage barcodes** action.
- Barcode values are unique across the local catalog.
- The camera scanner uses the bundled ML Kit implementation from `mobile_scanner`, so scanning does not require an internet connection after installation.
- USB and Bluetooth scanners that emulate a keyboard can be used by focusing the barcode/search field and scanning; the scanner's Enter suffix resolves the scanned value.
- In receiving, an unknown barcode opens the new-product form with the scanned value prefilled. After saving, the product is selected for the receipt.
- In sales and issue, an unknown barcode also opens product definition. The product cannot be added to the basket until stock has been received and approved.
- Scanning a unit-specific barcode selects that unit when it is available in the current transaction.

Database migration 14 creates `product_barcodes` and backfills existing products from their legacy `code` value, or generates an internal barcode when no code exists.

Automated barcode regression tests validate EAN-13 generation, external barcode lookup, unit-specific mappings, unknown-code lookup, and duplicate-code rejection.

The Android build sets `minSdk 23`, required by the selected camera-scanning plugin; the app continues to use bundled barcode recognition for offline scanning.
