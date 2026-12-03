# SPEC: Banana POS (Flutter, Android, offline)

Baseline for the AI coder and the code reviewer. If code contradicts this file, the code is wrong unless this file is updated first.

## 1. Scope

- Single-user / multi-device Android app (Flutter/Dart), portrait only, English UI.
- Offline-first. Local SQLite (Drift) handles 100% of reads and writes at the market stall. Network activity is strictly limited to:
  1. Checking for and downloading app updates from public GitHub Releases over unauthenticated HTTPS.
  2. Optional offline-first cloud sync (Step 9) to a **Laravel REST API backed by MySQL** over a **runtime-configurable API base URL** (changeable in Settings without reinstalling the APK), authenticated per user via Laravel Sanctum Bearer tokens. The backend server may be offline overnight (e.g., 10pm–8am) and may be wiped or replaced entirely without disrupting local POS operations.
- Security & Secrets: Zero DB credentials, DB passwords, Laravel `APP_KEY`, or admin/service keys anywhere in Flutter code, `--dart-define`, APK builds, or Git. Only the public/user-entered API base URL and the signed-in user's runtime Sanctum token (stored on-device in `flutter_secure_storage`) exist on the client. All authorization, record ownership (`user_id` derived exclusively from the verified token), input validation, and business invariants are enforced server-side.
- Products are sold BY THE KILO ONLY.
- Starter products: Cardava, Binanggay, Tundan, Sab-a, Mundo, Lube. User can add, edit, archive, and reorder later.
- Used one-handed at a market stall: large touch targets, high contrast, readable in sunlight.
- Out of scope for v1: utang (partial payment), digital scale, multi-currency.

## 2. Tech

- Flutter + Dart, Material 3.
- Local SQLite via `drift` (preferred) or `sqflite`.
- State: Riverpod (preferred) or Provider.
- Layers: `lib/data/` (DB, repositories), `lib/domain/` (money, weight, payout logic, pure Dart, no Flutter imports), `lib/presentation/` (screens, widgets, providers).
- All money and payout math lives in `domain/` and is unit tested.

## 3. Numeric rules (non-negotiable)

- Weight: INTEGER grams. Money: INTEGER centavos. Never `double` for either.
- Weight input: Scale-style single-stream input with large on-screen keypad (0-9, dot, backspace) and quick-addition chips (+0.5kg, +1.0kg, +2.0kg, Clear). Numbers stream directly into exact grams (e.g. `1.35` -> 1,350 g, `1350` -> 1,350 g, `0.5` -> 500 g, `2` -> 2,000 g). Reject 0 total grams or negative weights. Show the parsed value ("1.350 kg (1,350 g)") before confirming.
- Line value (centavos) = round_half_up(price_per_kg_centavos * grams / 1000), integer arithmetic only.
  - Example: 1300 g at P25.00/kg (2500 centavos) = 3250 = P32.50.
  - Rounding to the centavo happens ONCE per line. Sale exact total = sum of rounded line values.
- Line capital cost uses the same formula with the snapshotted capital per kg.
- NO auto-rounding to whole pesos. Exact values are shown with decimals (P32.50).
- User types the final "Amount to charge". It is prefilled with the exact total. Two buttons: "Round down" and "Round up" to whole pesos. User decides.
- Charged < exact total = discount. Record it and show it on the receipt.
- Discount allocation across lines: proportional to line value, using the largest-remainder method so the allocated pieces sum EXACTLY to the total discount (no lost centavos). Charged share of a line = line value - allocated discount.
- Format helper: centavos to "P1,234.50". One shared function, used everywhere.

## 4. Data model

All domain tables use **RFC-4122 UUID (`TEXT`) primary keys (`id`)** generated on-device so records created offline never collide across devices or on full re-upload to a new server. Mutable synced tables include UTC timestamps `updated_at` and `deleted_at` (soft-delete tombstone).

```
products(id, name, default_price_centavos, capital_centavos, sort_order, archived,
         image_path?, image_hash?, updated_at, deleted_at?)
capital_history(id, product_id, old_centavos, new_centavos, changed_at, updated_at)
stock_batches(id, product_id, date, initial_grams, remaining_grams,
              cost_per_kg_centavos, total_cost_centavos, supplier_note?,
              restock_purchase_id?, updated_at, deleted_at?)
sales(id, created_at, exact_total_centavos, charged_centavos, paid_centavos,
      change_centavos, voided, edited_at?, edit_count, updated_at, deleted_at?)
sale_items(id, sale_id, product_id, product_name_snapshot, grams,
           price_per_kg_centavos, capital_per_kg_centavos, updated_at, deleted_at?)
sale_edits(id, sale_id, edited_at, before_json, after_json, reason?)
expenses(id, date, type, amount_centavos, note, product_id?, grams?,
         capital_per_kg_centavos?, updated_at, deleted_at?)  -- type: transport | spoilage | other
restock_purchases(id, date, amount_centavos, note, updated_at, deleted_at?)
payouts(id, date, to_parents_centavos, salary_centavos, reserve_centavos, locked,
        updated_at, deleted_at?)
settings(id, salary_mode, salary_percent_basis_points, fixed_daily_salary_centavos,
         updated_at)

-- Local sync engine tables (device-only, never pushed verbatim as domain entities)
outbox_items(id, client_mutation_id, entity_type, entity_id, op, payload_json,
             base_updated_at?, status, attempt_count, last_error?, next_retry_at?,
             created_at)
sync_states(id, last_server_seq, server_instance_id?, last_synced_at?,
            last_sync_status, last_error_message?)
```

- **Soft-delete & archive invariant**: Products with sales, stock batches, or expenses are soft-archived (`archived = true`). Deletions of any synced/syncable row (`expenses`, `restock_purchases`, `stock_batches`, `sale_items`, `products`) set `deleted_at` + `updated_at` rather than hard-deleting SQLite rows so tombstones sync cleanly to MySQL and sibling devices.
- **Sale edits & `sale_items` identity**: When editing a sale (`editSale`), unchanged/retained lines keep or deterministically track UUIDs, newly added lines get new UUIDs, and removed lines are soft-deleted (`deleted_at = nowUtc()`) rather than wiped by SQL `DELETE`. `sale_edits` (`before_json` and `after_json`) stores UUID `id` and `product_id` values (plus integer centavos/grams) and remains strictly **immutable and append-only** (no UI or API path can update or delete `sale_edits`).
- Every sale item SNAPSHOTS price and capital at sale time. Past profit is never recomputed from current capital.
- Line unchanged in product on edit KEEPS its original `capital_per_kg_centavos` snapshot. Lines with a changed product or newly added lines snapshot CURRENT catalog capital.
- Spoilage expense: amount_centavos = round_half_up(capital_per_kg * grams / 1000), with product_id, grams, and capital snapshot stored.
- Use DB transactions for multi-row writes (sale + items + outbox, sale update + items + `sale_edits` + outbox, payout + lock + outbox). Every local repository mutation MUST enqueue its corresponding `outbox_items` record(s) (with a unique `client_mutation_id` UUID) inside the **same SQLite transaction** as the domain write.
- Index on `sales.created_at`, `expenses.date`, `sale_edits.sale_id`, `outbox_items(status, next_retry_at, created_at)`, and `deleted_at` where queried.

## 5. Screens and behavior

### 5.1 Main (POS)
- Grid of uniform cards, one per active product (prominent product photo with eco fallback placeholder, variety name, current price/kg, and capital/kg), ordered by sort_order. Plain cards, not bento.
- Compact **Today's Gain vs Capital** summary strip above the grid (reactive to today's non-voided sales and expenses/spoilage): displays Today's Sales, Capital Sold, Net Gain, and Gain % vs Capital. Tapping navigates to Daily Summary.
- Tap card opens a bottom sheet: product photo and variety name header, scale-style weight input, price/kg field prefilled with product default and editable FOR THIS SALE ONLY (does not change the product), live line value, `"Add to Cart"` (adds item and stays on grid for multi-item sales) and `"That's It"` (adds item and jumps directly to checkout/payment).
- Persistent cart bar: item count + total. Tap opens the cart.
- Cart: lines (product, kg/g, price/kg, line value) with edit and remove; exact total; editable "Amount to charge" + Round down/up; "Amount paid" field; quick-cash buttons 50, 100, 200, 500, 1000 plus manual typing; live Change = paid - charged; optional `"Receipt (for big stores)"` toggle (default OFF).
- "Complete sale" disabled if paid < charged. Empty cart cannot be completed.
- On complete: save in one transaction, clear cart. If `"Receipt (for big stores)"` is OFF (default), return immediately to POS with a non-blocking confirmation SnackBar (showing change due and a `"Receipt"` button). If ON (or tapped via the SnackBar / Sales History), show receipt-style summary (exact total, discount, charged, paid, change) with `"Print"` (Android native `PrintManager` live print preview / thermal or system printer, offline) and `"Save Photo"` (captures receipt as a PNG photo saved to `Pictures/Banana POS`).
- Cart survives app backgrounding (persist draft cart locally).

### 5.2 Products (full CRUD)
- Add, edit, archive, restore, drag-reorder, and delete variety (prominent "Delete Variety" in edit dialog; permanent delete for unreferenced items in archived tab).
- Fields: name (unique among active), default price/kg, capital/kg, optional product photo (camera capture or gallery pick, compressed and saved to local app documents directory).
- Product photo thumbnail displayed in active catalog and archived lists.
- Multi-device photo sync: Product photos synchronize across devices via dedicated Laravel binary image upload/download endpoints (`POST/GET /api/v1/products/{uuid}/image`) keyed by `image_hash` (SHA-256) and cached into local app storage (`product_images/`), avoiding bloated inline base64 payloads in JSON sync while keeping photos 100% offline-available.
- Capital is shown prominently in the list: "Capital: P__/kg".
- **Supplier Stock Batches & Weighted-Average Capital**:
  - Users can log, edit, and delete supplier stock batches per variety (Weight in kg/g + either Cost/kg or Total Paid, plus optional supplier note), with locked-day protection on edits and deletes.
  - Editing a batch updates `initial_grams`, adjusts `remaining_grams` by the weight delta (clamped `>= 0`), updates the linked `restock_purchases` entry in the same transaction, and recomputes the variety's weighted-average `capital_centavos`.
  - Adding a batch automatically creates a linked `restock_purchases` entry in the same transaction so Restock Capital Recovery always reflects supplier purchases without double entry.
  - Active batches (`remaining_grams > 0`) pool into the variety's **Weighted-Average Capital/kg**, automatically updating `products.capital_centavos` and recording `capital_history`.
  - Sales and spoilage deduct grams proportionally across active batches; voiding sales, deleting spoilage, or editing sales restores/adjusts batch grams cleanly. If no active batch stock remains (`0 g`), sales continue uninterrupted using the variety's current `capital_centavos`.
- Capital edits write a capital_history row. Per-product history view. Latest = active.
- Confirm before archive.

### 5.3 Sales history
- Grouped by day, expandable to lines. Date filter.
- Summary banner displays **Sales**, **Capital** (snapshotted), and **Gain vs Capital** (`+P...` and `% vs capital`), with day headers and sale cards showing Capital alongside Gain/Profit.
- Per sale: exact total, charged, discount, paid, change, capital, profit/gain.
- In Sales History, every non-voided sale gets an "Edit" action (next to Void), and sale details include a "Receipt" action to view, live-print, or save the receipt as a photo.
- Edit opens the same cart/payment UI used for new sales, prefilled with the sale's lines, charged amount, and paid amount. REUSE existing bottom sheet, cart widgets, and domain functions. Do not write a second copy of any money math.
- Editable: add a line, remove a line, change product, kg/g, price per kg on a line, "Amount to charge" (with Round down/Round up), "Amount paid".
- Not editable: original `created_at`, sale id. A sale must keep at least one line (to remove everything, use Void; removing the last line is blocked).
- Cancel/back with unsaved changes prompts "Discard changes?".
- Save button is disabled until something actually changed, and until all validation passes (no 0 g, paid >= charged, charged > 0).
- "Edited" badge shown on edited sales (`edit_count > 0`). Tapping badge or viewing sale details shows edit history with before/after comparison: totals, lines, charged, paid, change, profit.
- Edits can never be deleted from the UI.
- Locked payout days: If the sale's day has a locked payout, Edit is blocked with "This day is paid out. Reopen it first." and a Reopen button (existing confirm flow).
- After a reopened day's sale is edited, Daily Summary shows a warning banner: "Sales changed since this day was paid out. Review the payout before marking it again." with previously saved payout amounts next to new suggested amounts.
- Daily Summary shows a small count: "N sales edited today".
- Voided sales cannot be edited. Void keeps the record, flags it, excludes it from all totals. Confirm first. Editing an edited sale is permitted; voiding an edited sale is permitted.

### 5.4 Expenses and Losses
- Quick add by type: transport, other (amount + note), spoilage (product + kg/g + optional note).
- List per day, edit/delete with confirmation. Reachable from Daily Summary and main navigation.
- **Daily Salary & Expense Tracking**:
  - The Expenses screen displays the day's financial health: target/earned daily salary, total expenses & losses deducted, and net remaining salary available for the day.
  - **Warning on Salary Impact**:
    - Low/Capped Salary Warning: If expenses and spoilage reduce net profit below the fixed daily salary target (or if remaining salary is capped), display an amber warning with the shortfall and remaining salary.
    - Zero Salary Alert: If expenses and losses exceed gross profit (remaining salary is ₱0), display a prominent red alert that no salary is left for the day.
  - **Live Impact Preview on Add Expense**: The Add Expense dialog calculates and previews the impact of the expense on remaining salary in real time, warning the user if the expense will reduce or exhaust their remaining salary for that day.

### 5.5 Daily & Weekly Summary
- **Daily View (selected day)**:
  - Segmented toggle switches cleanly between **Daily** and **Weekly**.
  - Top hero **Gains vs Capital** card: Sales (Charged), Sold Capital, Gross Gain (`% vs capital`), Spoilage & Expenses, and **Net Gain** (`% vs capital`, red if negative), with a visual Capital vs Gain comparison bar.
  - **Restock Capital Recovery** summary card: shows all-time Restock Capital spent vs Cash Collected after operational expenses (`Sales - Other Expenses`), recovery progress (`% recovered`, amount left to recover or surplus above restock), and cumulative Net Gain, with a shortcut to Parents' Balance / Capital Ledger.
  - Total discounts, total kg sold per product, expenses & spoilage bar.
  - **Parents' Payout & Salary Settlement** (see section 6) is kept **collapsed by default** at the bottom inside an expandable card, showing a concise 1-line summary in its collapsed header (`To Parents: P... · Salary: P...` + `LOCKED`/`Open` status) and expanding to the full 8-step settlement, override fields, and Lock/Reopen controls.
- **Weekly View (selected 7-day Monday–Sunday week)**:
  - Toggle between Daily and Weekly views seamlessly.
  - Week navigation: Previous week, Current week, Next week, with calendar week picker.
  - Top Weekly KPI summary:
    - **Net Gain vs Capital**: weekly net gain (`Sales - Capital Sold - Spoilage - Other Expenses`), capital sold, and `% vs capital` badge.
    - **Weekly Sales & Gross Gain**: total charged sales, gross gain, and locked days count.
  - **Restock Capital vs Sales** card: compares this week's Restock Purchases against this week's Sales & Net Gain, plus all-time Capital Recovery progress.
  - Weekly Financial Consolidation card: Total Sales Charged, Produce Capital Sold, Gross Gain, Spoilage Losses, Operational Expenses, Net Gain.
  - Day-by-Day 7-Day Breakdown Table (Monday through Sunday):
    - Displays each day's date, status badge, Sales, **Capital**, and **Net Gain** (`+P...` / `-P...`).
    - Tapping any day row navigates directly to that day's Daily Summary for inspection or payout locking.
  - **Parents' Payout & Salary Summary** (`TOTAL TO PARENTS`, `MY TOTAL SALARY`, and `Reserve Cash`) is kept **collapsed by default** at the bottom inside an expandable section.

### 5.6 Parents' Balance (Capital Recovery & Ledger)
- Top **Restock Capital vs Gain & Recovery** card: shows Total Restock Capital Spent, Total Sales Collected (and Cash After Operational Expenses), Capital Recovery % progress bar (remaining to break even or surplus above restock), and Cumulative Net Gain (`Sales - Sold Capital - Spoilage - Other Expenses`).
- Running ledger view: total restock spend (`restock_purchases`), total returned to parents (locked payouts), outstanding balance = restock spend - returned.
- Weekly overview card: highlights this week's **Capital Sold** & **Net Gain** alongside a secondary line for Amount to Parents & Salary, with a quick shortcut to Weekly Summary.
- Manual entry, edit, and delete for restock purchases (locked-day protected; editing a batch-linked restock entry opens the linked batch editor so stock and ledger stay synchronized).

### 5.7 Settings
- Salary mode (percent | fixed), percent (default 30%, editable, stored as basis points), fixed daily salary.
- Backup export/import entry points.
- **Cloud Sync (Laravel + MySQL)**:
  - Editable API Base URL (persisted on-device, validated + tested via `/api/v1/health` without reinstalling the APK).
  - Account Sign-In / Register / Sign-Out (per-user Sanctum token stored in `flutter_secure_storage`).
  - Live pending outbox count, last sync status, manual `"Sync Now"`, and `"Re-upload All Local Data"` recovery action when connecting to an empty or replaced server.

## 6. Payout logic (per selected day, all integer centavos, voided sales excluded)

```
1. sales          = sum(charged_centavos)
2. capital_sold   = sum(line capital cost of sold items)
3. gross_profit   = sales - capital_sold
4. spoilage       = sum(expenses where type = spoilage)
   other_expenses = sum(expenses where type != spoilage)
5. net_profit     = gross_profit - spoilage - other_expenses     (may be negative; show red)
6. to_parents     = capital_sold + spoilage                       (suggested)
7. salary:
     percent mode: max(0, net_profit) * salary_percent
     fixed mode:   min(fixed_daily_salary, max(0, net_profit)); warn if capped
8. reserve        = sales - to_parents - salary - other_expenses
                    if < 0 show "Shortfall" in red, never hide it
```

- Spoilage is subtracted once (inside to_parents), not twice. Tests must cover this.
- Salary percent math: integer with basis points; round_half_up to the centavo.
- Editable override fields for to_parents and salary. Show difference from the suggestion.
- "Mark as paid out" saves ACTUAL amounts to `payouts` and locks the day. "Reopen" unlocks it.
- The default 30% is a placeholder, not advice. The user tunes it after real data.

### 6.1 Weekly Payout Aggregation Logic
- Standard week runs Monday 00:00:00 to Sunday 23:59:59 (7 days).
- For each day $d \in \{1 \dots 7\}$:
  - If day payout is locked: `to_parents` = locked `to_parents_centavos`, `salary` = locked `salary_centavos`, `reserve` = locked `reserve_centavos`.
  - If day payout is unlocked: compute live via `PayoutCalculator.calculate` from that day's sales, spoilage, and other expenses.
- Aggregated weekly totals:
  - $\text{weekly\_to\_parents} = \sum_{d=1}^7 \text{to\_parents}_d$
  - $\text{weekly\_salary} = \sum_{d=1}^7 \text{salary}_d$
  - $\text{weekly\_sales} = \sum_{d=1}^7 \text{sales}_d$
  - $\text{weekly\_capital\_sold} = \sum_{d=1}^7 \text{capital\_sold}_d$
  - $\text{weekly\_spoilage} = \sum_{d=1}^7 \text{spoilage}_d$
  - $\text{weekly\_other\_expenses} = \sum_{d=1}^7 \text{other\_expenses}_d$
  - $\text{weekly\_gross\_profit} = \text{weekly\_sales} - \text{weekly\_capital\_sold}$
  - $\text{weekly\_net\_profit} = \text{weekly\_gross\_profit} - \text{weekly\_spoilage} - \text{weekly\_other\_expenses}$
  - $\text{weekly\_reserve} = \sum_{d=1}^7 \text{reserve}_d$
- All math in integer centavos. No floating point. Zero Flutter imports in domain logic. Fully unit tested.

### 6.2 Gains vs Capital & Restock Recovery Logic
- All percentages and ratios are computed in integer basis points (`100% = 10,000 bps`) using integer round-half-up arithmetic (zero `double`/`float`).
- `computeGainBasisPoints(gainCentavos, capitalCentavos)`:
  - Returns `0` when `capitalCentavos <= 0`.
  - Otherwise rounds half-up: `sign * ((|gainCentavos| * 10000 + capitalCentavos ~/ 2) ~/ capitalCentavos)`.
- **Sold Capital vs Gain** (`CapitalVsGainSummary`):
  - `gross_gain = sales - capital_sold`
  - `net_gain = gross_gain - spoilage - other_expenses`
  - `gross_gain_bps = computeGainBasisPoints(gross_gain, capital_sold)`
  - `net_gain_bps = computeGainBasisPoints(net_gain, capital_sold)`
- **Restock Capital Recovery** (`RestockRecoverySummary`):
  - `cash_after_expenses = sales - other_expenses`
  - `recovery_delta = cash_after_expenses - restock_capital` (negative = remaining to break even; >= 0 = surplus above restock capital)
  - `recovery_bps = computeGainBasisPoints(cash_after_expenses, restock_capital)` (clamped/displayed in integer tenths of a percent via `formatBasisPointsPercent`)
  - `net_gain = sales - capital_sold - spoilage - other_expenses`
- Formatted via single shared helper `formatBasisPointsPercent` in `lib/domain/utils/formatters.dart`.

### 6.3 Supplier Batch Weighted-Average & Depletion Logic (Pure Dart, Integer Only)
- **Weighted-Average Capital/kg** across active batches (`remaining_grams > 0`):
  - $\text{batch\_value}_i = \text{round\_half\_up}(\text{cost\_per\_kg}_i \times \text{remaining\_grams}_i / 1000)$
  - $\text{weighted\_avg\_per\_kg} = \text{round\_half\_up}\left(\frac{\sum \text{batch\_value}_i \times 1000}{\sum \text{remaining\_grams}_i}\right)$
  - Returns `null` when $\sum \text{remaining\_grams}_i = 0$ (variety keeps its existing `capital_centavos`).
- **Total Paid ↔ Cost/kg**:
  - From Cost/kg + grams: `total_cost = round_half_up(cost_per_kg * grams / 1000)`
  - From Total Paid + grams: `cost_per_kg = round_half_up(total_cost * 1000 / grams)`
- **Proportional Batch Depletion & Restoration**:
  - Deducting `grams` across active batches uses Largest-Remainder allocation proportional to `remaining_grams` (clamped at `0`, preserving the active mix ratio until depleted).
  - Restoring `grams` (void/delete spoilage) uses Largest-Remainder allocation proportional to headroom (`initial_grams - remaining_grams`).

## 7. Backup & In-App Updates

### 7.1 Offline Backup (required)
- Export ALL tables to one JSON file through the Android share sheet. Include a `schema_version` (`schema_version = 5` uses UUID primary keys and includes `updated_at` and `deleted_at`; v4 includes `stock_batches`; v3 includes `image_path`; restore remains backward-compatible with v1–v4 backups).
- Import/restore from that file with validation. Warn that it replaces current data. Confirm first.
- Reminder nudge to export weekly (in-app banner, no network).
- Local data loss on phone loss or reset is the main risk of this app. Do not remove backup.

### 7.2 In-App Updates & Releases
- **Scope & Transport**: App update checks use unauthenticated HTTPS to public GitHub Releases (`api.github.com/repos/{owner}/{repo}/releases/latest`). No API keys, tokens, or credentials anywhere. (Cloud sync traffic is strictly governed by Section 7.3.)
- **Trigger & Cadence**: Auto-check runs on app start throttled to at most once per 24 hours (persisted metadata). Manual "Check for updates" in Settings runs immediately on demand.
- **Version Evaluation**: Compares release tag (`vX.Y.Z`) against installed version using strict semver (`1.0.10 > 1.0.9`). Drafts, pre-releases, malformed tags, and older versions are strictly ignored (no downgrades).
- **Presentation Rule**: Never interrupt an ongoing sale. If the POS cart has items, display a non-blocking dismissible top banner. If the cart is empty, display an update modal dialog showing version comparison and release notes.
- **User Actions**:
  - "Update now": Prompts optional backup export, downloads APK with progress bar, verifies checksum, and launches system installer.
  - "Later": Dismisses the prompt until next check.
  - "Skip this version": Persists the skipped version tag and suppresses auto-check prompts for it.
- **Security & Integrity**:
  - Host allowlist: Only `github.com`, `api.github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com` over HTTPS. Redirects must be re-checked against the allowlist.
  - Download filename sanitization: Paths must not escape the update cache directory (`p.basename` + `.apk` extension required).
  - Checksum: Every update requires a corresponding `.apk.sha256` asset matching the exact APK filename (`$apkName.sha256`). The SHA-256 hash of the downloaded APK is computed and verified against this checksum. If missing or mismatched, the APK is immediately deleted and install is aborted.
- **Installer & Permission Flow**:
  - Uses Android `FileProvider` (`<cache-path name="updates" path="updates/" />`) and `REQUEST_INSTALL_PACKAGES`.
  - Android 8.0+ checks `canRequestPackageInstalls()`. If missing, deep-links to Android "Install unknown apps" settings; upon returning (`AppLifecycleState.resumed`), re-checks permission before launching install intent.
  - Inform the user that Android will show its own system confirmation dialog.
  - Cached update APKs are cleaned up on app launch.

### 7.3 Cloud Sync (Laravel API + MySQL, Offline-First)
- **Transport & Runtime Configuration**:
  - Sync communicates over HTTPS (`{api_base_url}/api/v1/...`) with a self-hosted **Laravel REST API backed by MySQL**.
  - `api_base_url` is configured at runtime in **Settings -> Cloud Sync** (persisted locally via `shared_preferences`), never hardcoded as an immutable compile-time constant, and never requires reinstalling the APK to switch servers.
  - Changing the base URL pings `GET /api/v1/health` (`{ status, server_instance_id, api_version, has_users }`) before saving.
- **Authentication, Ownership & Server Validation**:
  - Per-user authentication via `POST /api/v1/auth/register`, `POST /api/v1/auth/login`, and `POST /api/v1/auth/logout` issuing Laravel Sanctum personal access Bearer tokens (`device_id` scoped).
  - Client stores only the signed-in user's Sanctum token in `flutter_secure_storage` plus non-secret local metadata (`user_uuid`, `user_email`, `device_id`, `server_instance_id`). Zero DB passwords, DB hosts, `APP_KEY`, or admin keys exist in Flutter code, APK builds, or Git.
  - Server assigns `user_id = $request->user()->id` strictly from the verified Sanctum token (never trusting client-supplied `user_id`), scopes all reads/writes per user, validates UUIDs, positive prices/capitals, integer-only centavos/grams, append-only `sale_edits`, and locked-day constraints.
- **Pending-Sync Outbox & Safe Idempotent Retries**:
  - All repository writes commit domain changes and enqueue `outbox_items` (with a unique `client_mutation_id` UUID) inside the **same SQLite transaction** in topological FK order (`products` -> `restock_purchases` -> `stock_batches` -> `capital_history` -> `sales` -> `sale_items` -> `sale_edits` -> `expenses` -> `payouts` -> `settings`).
  - `POST /api/v1/sync/push` sends pending outbox batches idempotently. Laravel records `(user_id, client_mutation_id)` in a `sync_mutations` idempotency table and upserts by client-generated UUID PKs so retries after network drops (including 10pm–8am server downtime or mid-response timeouts) never duplicate sales, `sale_edits`, or stock deductions.
  - Local `outbox_items` entries are deleted only after explicit server acknowledgment (`applied` | `duplicate_ignored`). During server downtime (10pm–8am), failed pushes back off exponentially with jitter without interrupting offline stall sales.
- **Incremental Pull, Conflict Rules & Deletions**:
  - `GET /api/v1/sync/pull?since_seq={last_server_seq}&limit=200` uses a **server-assigned monotonic `server_seq` cursor** stored in `sync_states` (never client `DateTime.now()`).
  - **Deletions**: Mutable domain rows (`products`, `sale_items`, `expenses`, `restock_purchases`, `stock_batches`, `sales`, `payouts`) use soft-delete `deleted_at` tombstones instead of hard deletes so deletions replicate across devices.
  - **Conflict rules**:
    - `sale_edits` and `capital_history` are **immutable and append-only** (union merge by UUID; concurrent edits across devices preserve every audit row).
    - Mutable tables resolve conflicts by **Last-Write-Wins (LWW)** on UTC `updated_at` (with `device_id` tie-breaker). Pulls must not blindly overwrite a local row that has newer unpushed `outbox_items` (`local.updated_at > remote.updated_at`).
    - Locked payout day guard remains enforced locally (`SaleRepository.isDayLocked` blocks edit/void until Reopen even for synced sales/payouts).
- **Empty / Replaced Server Recovery (Full Re-Upload)**:
  - If the server is wiped or replaced (`server_instance_id` mismatch or wiped-server `401`), **no local SQLite data is deleted** and POS continues functioning offline.
  - Settings prompts the user to update the Server URL (if needed) and re-create/sign into their account (`/auth/register` or `/auth/login`).
  - Once authenticated, the user can run **Upload All Local Data to Server** (`reuploadAllLocalData()`), which resets `last_server_seq = 0`, updates `server_instance_id`, enqueues every local row (including soft-delete tombstones and product photos) in FK dependency order, and pushes all batches so Laravel attaches the recreated account's `user_id` server-side and restores full server state cleanly.

## 8. Validation rules & Recalculation on Save

- No negative or empty numeric inputs. No 0 g lines. g in 0-999.
- Price and capital must be > 0.
- Paid and charged are integer centavos. Charged must be > 0. `paid >= charged`.
- Confirm before any delete, void, import, or reopen.
- Number inputs use numeric keyboards.
- **Sale Edit Validation**:
  - A sale must retain at least 1 line (removing the last remaining line is blocked; user must use Void instead).
  - Save button is disabled until at least one field/line has changed from the original, and all validation passes.
  - Cancel/back with unsaved changes prompts "Discard changes?".
  - Multi-row write (updating `sales`, preserving/updating/soft-deleting `sale_items`, inserting `sale_edits`, and enqueuing `outbox_items`) executes strictly in ONE database transaction. If any part fails, nothing changes.
- **Recalculation on Save (Pure Dart Domain Layer, Integer Centavos Only)**:
  - Line value: `round_half_up(price_per_kg * grams / 1000)`.
  - Exact total: sum of all line values.
  - Discount: `exact_total - charged`. Allocated across lines via largest-remainder algorithm (`PricingCalculator.allocateDiscount`).
  - Change: `paid - charged`.
  - Capital snapshots:
    - Line unchanged in product: KEEP its original `capital_per_kg_centavos` snapshot, even if grams or price changed.
    - Line with a changed product, or newly added line: snapshot that product's CURRENT `capital_centavos` from the database.
    - Never recompute old profit from live capital for untouched product lines.
  - Profit: recomputed from the line snapshots after the edit.

## 9. Tests (must exist and pass)

- 1300 g @ P25.00 = 3250 centavos. 0 g rejected. 999 g. Large kg values.
- Rounding at fractional centavos (e.g. 1301 g @ P25.99, half-up).
- Round down / round up whole-peso buttons.
- Discount allocation sums exactly to the total discount across 1, 2, 3, and 7 lines.
- Capital snapshot: change capital after a sale, old profit unchanged.
- Payout: normal day, loss day (negative net), spoilage-only day, discount day, fixed salary above net profit, manual override difference, voided sale excluded, locked day edit blocked.
- Backup: export then import round-trips to identical data.
- **Sale Edit Tests**:
  - Change grams on a line: line value, exact total, discount, change, and profit recompute correctly; capital snapshot unchanged.
  - Change a line's product: new line uses current catalog capital. Add a line: uses current catalog capital.
  - Remove a line: remaining lines recalculate; removing the last line is blocked.
  - Edit with discount: largest-remainder allocation still sums exactly to the discount (1, 2, 3, 7 lines).
  - Capital changed after original sale, then sale edited without touching that line: profit for that untouched line remains unchanged.
  - Edit that makes paid < charged is rejected.
  - Edit blocked on locked day; allowed after Reopen; warning banner shows in Daily Summary with previously saved vs new suggested amounts.
  - Edit then edit again: two `sale_edits` rows chained correctly with chronological `edited_at`.
  - Transaction rollback: simulate a failure mid-save, verify nothing changes.
  - Voided sale cannot be edited. Edited sale can still be voided.
- Backup round-trip retains `sale_edits` and schema version 2; backward compatibility verified for version 1 backups.
- **Quick Checkout & Receipt Export Tests**:
  - Picking a product shows both `"Add to Cart"` and `"That's It"`; tapping `"That's It"` adds the item and opens `CartSheet` directly, while `"Add to Cart"` keeps the user on the product grid.
  - Editing an existing line only shows `"Update Line"` (no `"That's It"`).
  - `ReceiptDialog` renders `"Print"` and `"Save Photo"` actions, captures valid PNG bytes from the receipt boundary, and invokes the `ReceiptExportService` platform channel / shows inline status feedback.
  - Default checkout (receipt toggle OFF) completes without blocking modal, shows confirmation SnackBar with change and `"Receipt"` button; toggling `"Receipt (for big stores)"` ON opens `ReceiptDialog` automatically on completion.
- **Gains vs Capital & Restock Recovery Tests**:
  - `GainsCalculator` pure Dart tests: zero capital edge cases, positive gain %, negative loss %, half-up basis point rounding, restock recovery below/at/above 100%, and `formatBasisPointsPercent`.
  - `PosScreen`: renders Today's Gain vs Capital quick strip and updates after a sale.
  - `SalesHistoryScreen`: summary banner, day headers, and sale cards display Sales, Capital, and Gain vs Capital (`%`).
  - `DailySummaryScreen` & `WeeklySummaryView`: Gains vs Capital & Restock Capital Recovery appear at the top; Parents' Payout & Salary sections start collapsed at the bottom and expand on tap to expose lock/reopen & payout controls.
  - `ParentsBalanceScreen`: displays Restock Capital vs Sales/Gain Recovery card and Capital-first Weekly Overview card.

## 10. Reviewer checklist

- [ ] No `double`/`float` for money or weight anywhere.
- [ ] No DB credentials, DB passwords, `APP_KEY`, or admin keys in Flutter code, `--dart-define`, APK, or Git; GitHub update checks stay unauthenticated HTTPS, and Cloud Sync uses only a runtime API base URL + per-user Sanctum token in `flutter_secure_storage`.
- [ ] Single money formatter and single rounding function.
- [ ] Snapshots stored on sale items and spoilage; no profit recomputed from live capital.
- [ ] Voided sales excluded from every total.
- [ ] DB writes that touch multiple rows (including transactional `outbox_items` enqueues) use transactions.
- [ ] All domain tables use UUID (`TEXT`) primary keys; synced deletions use `deleted_at` tombstones (no hard deletes).
- [ ] Sync retries are idempotent (`client_mutation_id` + UUID PKs); pull uses monotonic `server_seq` cursor and enforces LWW + append-only `sale_edits`/`capital_history`.
- [ ] Domain layer has no Flutter imports and has tests.
- [ ] Destructive actions have confirmation.
- [ ] Locked payout days cannot be silently modified.
- [ ] Backup includes every table (UUIDs, `updated_at`, `deleted_at`) and a schema version.
- [ ] In-app updates verify SHA-256 checksum and host allowlist before installing.
- [ ] Edit reuses existing domain money functions, no duplicated math.
- [ ] Every edit writes a sale_edits row in the same transaction.
- [ ] No UI path deletes a sale_edits row.
- [ ] Locked days cannot be edited without Reopen.

## 11. Delivery order

1. Project setup, DB, domain money/weight logic + tests.
2. Products screen + capital history.
3. POS + cart + receipt.
4. Sales history + void/edit.
5. Expenses, Daily Summary, Payout, Parents' Balance, Settings.
6. Backup/restore.
7. Update checker, in-app update install, release workflow, and AGENTS.md.
8. Edit sale from Sales History with audit trail (`sale_edits`), capital snapshot preservation, locked day guard/banner, backup v2, and tests.
9. Multi-device offline-first cloud sync via Laravel API + MySQL (UUID PKs, transactional outbox, Sanctum auth, LWW + append-only conflict handling, runtime API URL, and empty-server re-upload).

Stop after each step for manual testing. Do not start a step before the previous one passes tests.

## 12. Open assumptions (change here if wrong)

- Cash only. Utang is blocked in v1. [assumption]
- Parents are repaid capital of sold items plus spoilage before salary. [assumption]
- Salary default is 30% of net profit. [placeholder]
- Multi-device sync: offline-first Laravel REST API backed by MySQL, resilient to 10pm–8am server downtime and full server replacement (Step 9).
