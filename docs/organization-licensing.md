# NaeemSoft WMS organization licensing

## Decisions
- One signed annual license belongs to one organization, not to an individual phone.
- Every device belonging to the same organization enters the same signed token.
- The organization ID is generated during first-run setup and remains stable.
- First-run setup order: language, organization name, country, then the country's default currency.
- Only the system developer issues licenses using the separate owner-side generator.
- The Android app contains only the Ed25519 public key; the private seed is kept outside the repository and outside customer devices.
- Licenses are valid for 12 calendar months from the signed UTC start timestamp.

## Owner generator
The independent Dart CLI is in `tools/license_generator`.

1. Install Dart SDK on the owner's trusted computer.
2. Keep the private seed file outside this repository, preferably on encrypted offline storage.
3. From `tools/license_generator`, run `dart pub get`.
4. Run:

```bash
dart run bin/license_generator.dart \
  --organization-id "ORGANIZATION-UUID" \
  --organization-name "Organization name" \
  --start-date "YYYY-MM-DD" \
  --private-key-file "/secure/path/naeemsoft-ed25519-seed.txt"
```

5. On the first device, leave the existing-organization-ID field empty to create the organization ID. Send the ID, organization name, country, and currency to the developer with the license request.
6. On each additional device, enter the exact same organization ID during setup; do not generate a new one.
7. Send only the generated license token to the organization. The customer enters the same token on every device.

## Security notes and limitations
- The token is signed with Ed25519. Editing the organization, dates, or other payload data invalidates the signature.
- The private key is not included in the Android app or repository.
- The app checks the organization ID, organization name, country, currency, signed start/end dates, and local clock rollback against its last recorded UTC time.
- A fully offline app cannot obtain a trusted current time. Clock rollback checks are a deterrent, not an absolute guarantee: a factory reset/reinstall or a sufficiently altered device can defeat local-only time history. A future online trusted-time check or a hardware-backed secure clock would be needed for stronger enforcement.
- The same organization token is portable across its devices; device count is intentionally unlimited under the approved policy.
- Do not commit the private seed, generated customer tokens, or customer organization records.

## First-run country currency defaults
Country selection sets a default currency code. The currency remains an organization setting and can be changed later through organization settings if required.

## Private-key custody
The matching private seed file is delivered separately to the system owner. Keep at least two encrypted offline backups under the owner's control. Anyone who obtains this seed can issue valid licenses for this app version. If it is lost, this app's embedded public key cannot be changed without publishing a new app build.
