# NaeemSoft WMS organization licensing

## Approved decisions
- One signed annual license belongs to one organization, not to an individual phone.
- Every device belonging to the same organization uses the same organization ID and signed license token.
- First-run setup order: language, country, the country's default currency, then organization name.
- The first device generates the organization ID. Additional devices enter that same ID during setup.
- Only the system developer issues licenses using the separate owner-side generator.
- The Android app contains only the Ed25519 public key. The private seed is never included in the app or repository.
- Each license lasts 12 calendar months from the signed UTC start timestamp.
- The activation serial is shared across all organizations for each renewal cycle: `NaeemSoft-WMS 000` for first activation, `001` for the first renewal after 12 months, then `002`, continuing through `999`. The serial is included in the signed license payload; each organization's token remains individually bound to its organization ID and details.
- The owner selects the next serial when issuing each renewal. The generator enforces the `000`–`999` range but does not maintain a central issuance ledger, so the owner must keep a secure issuance register to prevent accidental reuse or skipping.

## Owner generator
The independent Dart CLI is in `tools/license_generator`.

1. Install the Dart SDK on the owner's trusted computer.
2. Keep the private seed file outside this repository, preferably on encrypted offline storage.
3. From `tools/license_generator`, run `dart pub get`.
4. Generate a license. If `--start-at` is omitted, the generator captures the current UTC date and time automatically. For a scheduled start, supply a full ISO-8601 timestamp:

```bash
dart run bin/license_generator.dart \
  --organization-id "ORGANIZATION-UUID" \
  --organization-name "Organization name" \
  --country "Djibouti" \
  --currency "DJF" \
  --activation-number 000 \
  --start-at "2026-12-01T18:00:00Z" \
  --private-key-file "/secure/path/naeemsoft-ed25519-seed.txt"
```

5. On the first device, leave the existing-organization-ID field empty to create the organization ID. Send the ID, organization name, country, and currency to the developer.
6. On every additional device, enter the exact same organization ID and select the same country/currency.
7. Send only the generated license token to the organization. The customer enters the same token on every device.

## Security notes and limitations
- The token is signed with Ed25519. Editing the organization identity, country, currency, activation serial, or dates invalidates the signature.
- The private key is not included in the Android app or repository.
- The app checks the organization ID, organization name, country, currency, signed start/end dates, and local clock rollback against its last recorded UTC time.
- A fully offline app cannot obtain a trusted current time. Clock rollback checks are a deterrent, not an absolute guarantee: a factory reset/reinstall or a sufficiently altered device can defeat local-only time history. A future online trusted-time check or a hardware-backed secure clock would be needed for stronger enforcement.
- The same organization token is portable across all its devices; device count is intentionally unlimited under the approved policy.
- Do not commit the private seed, generated customer tokens, or customer organization records.

## Private-key custody
The matching private seed file is delivered separately to the system owner. Keep at least two encrypted offline backups under the owner's control. Anyone who obtains this seed can issue valid licenses for this app version. If it is lost, this app's embedded public key cannot be changed without publishing a new app build.
