# PrepTrack Pro — dealership blueprint (v1 candidate)

This folder is separate from the existing Seacroft application. **Do not deploy this branch over Seacroft's existing website or run either SQL bootstrap against the existing live database.** The legacy application, production importer, photos and audit data are unchanged.

## Try it
Serve this directory via HTTPS (or localhost for local development). The checked-in configuration is `mode: "demo"`; all records are fictional and saved in the browser. No email is sent and no database credentials are present. Run `node tests/core.test.cjs` for the demo logic checks. Run `python tests/smoke.py` for interactive Chromium tests when the local executable is installed.

## Dealer deployment checklist

For guarded automation, see [PROVISIONING.md](PROVISIONING.md) and [GOV.UK DVSA setup](vehicle/README.md).
1. Create a dedicated **new** Supabase project for this dealer in the appropriate region. Keep its database, storage, Auth, backups and credentials separate from all other dealers and owner billing. A separate project per customer is the initial isolation strategy; account/project pricing and limits must be budgeted.
2. Verify current Supabase Auth/Data API setup and apply `dealer-schema.sql` once in the new project. It creates the `pt_*` tables, private helper functions, staff RLS, protected audit, private photo bucket, work-item safeguards and default tasks. Review using security advisors; do not ignore findings.
3. Disable open signups; invite Auth users using the owner-controlled administration console. Add each corresponding UUID to `pt_staff` with `admin` or `staff`. A dealership admin can edit existing memberships; new Auth invites are currently handled in the Supabase console, not the frontend.
4. Copy this directory into a dealer-specific deployment. Set `config.js` mode to `dealer`, dealership name, project HTTPS URL and **publishable** key. Never place a service-role key, SMTP credentials, provider keys, live customer records or passwords in a public repo. Use a private deployment repository or controlled release process.
5. Set dealer name, locations, default jobs and package from Settings. Package is informational; subscription enforcement and limits aren't active in v1.
6. Import initial stock using CSV: `registration,make,model,mileage,purchase_price,sale_price,image_url,listing_url`. Existing registrations are skipped, never deleted. The government MOT history adapter has been ported as an admin-only integration; it needs approved credentials and acceptance tests. The old Seacroft website importer and existing gallery integration are site-specific and require per-dealer feed mapping. Recall and service fields remain editable.
7. Test two dealers separately: log in with A's user against B's project and confirm access is denied; verify non-staff and anonymous API access denied; verify staff cannot elevate themselves; verify private photos do not load anonymously, verify invoices unavailable from dealership deployment. Run the SQL-level and browser acceptance checks against a staging project.
8. Deploy the static frontend on a unique HTTPS hostname, with CSP, TLS, secure headers, tested auth/session expiration, monitoring, backups and an update/rollback plan. Confirm actual device performance. Don't share live access until the customer approves and the acceptance gates pass.

## Features
Dashboard, stock register, preparation board, job ownership/deadlines, due-date alerts on refresh, diary, cost/indicative margin, suppliers, parts, appraisals, damage and sales photo tagging, print/QR, key/location records, handover sign-off, customer update draft, CSV import/export, audit and configurable checklist. These are a separate first commercial version, not a replacement of the existing system. No live market-price/AI/stock-feed integration; no external staff notifications; no public customer portal. Browser sign-in uses in-memory access and refresh tokens, with refresh before expiry. Live session renewal, revocation and MFA still need production testing. Actual profit, margin and taxes require dealer-specific accounting rules. No automatic payment collection.

## Separate owner billing deployment
See [billing/README.md](billing/README.md). No commercial client or invoice data belongs in a dealer database. Owner billing uses a separate database and UI mode. In demo mode there is a fictional owner ledger for testing, visible alongside dealer pages; in dealer mode the owner pages do not appear.
