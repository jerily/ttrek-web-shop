# Stocked storefronts

Mount `ttrek-web-shop` with accounts, i18n, address book and payments. The generator's `shop` skeleton installs these at `/shop`, `/user`, `/i18n`, `/addresses` and `/billing`, respectively, plus mail. Use the mounted cart, checkout, orders and shipments from a shared layout, or embed the widgets on app pages. The shop uses the public payments command to create or close a checkout. Verified settlement creates one packing record for each fulfilling seller.

Set an explicit mount ID when configuring settings. Choose `single_seller` to buy one seller group at a time or `combined` for one charge across sellers. For a single retailer set a stable `merchant_id` so all authorized staff fulfill together. Independent sellers use their own account IDs.

```json
{"package":"ttrek-web-shop","id":"shop","prefix":"/shop","settings":{"checkout_mode":"single_seller","merchant_id":"studio"}}
```

The two example apps use this package with combined checkout. Example Shop publishes one variant per product and keeps category and file attachments in its app schema. Marketlane publishes each priced option as a variant and keeps search, photos and its seller directory in the app. Both store the public product and variant IDs on their app-owned records.

Use `free_delivery_countries` to explicitly offer free standard delivery for a space-separated list of two-letter country codes. A stored seller rate or shop-wide rate takes precedence. Other destinations need a matching stored rate. Enable `encrypt_delivery` to protect order address snapshots with the account store key. On the standalone host, enable `expire_reservations` to reconcile unpaid orders after 30 minutes. Processing payments keep their stock hold until billing returns a final result.

For open seller enrollment, set `seller_directory` to the app table that holds member policy. It needs a unique `member_id`, a `member_name`, a `shop_name` (empty until enrolled), and integer `buying_paused` and `selling_paused` flags defaulting to zero. The shop records a first-time buyer there and uses the seller’s shop name on purchases. The app manages enrollment and grants staff access to change the flags. Paused sellers can still dispatch paid orders.

## Configure delivery

With shop 0.1.2 or newer, open **Delivery settings** from the shipments page, visit `/shop/delivery/settings` under the shop mount, or embed `shop/delivery_settings`. Grant staff `shop.delivery`. The rules list opens on **Shop-wide** (owner `*`). Use **Change scope** to enter a seller ID, or find a product under **Variant package measurements** and follow **Seller rates**.

Choose **Add a delivery rule**, or select a method in the list to edit it. Enter the name customers will see, one destination country (or `*` for worldwide), and a fee in USD. Enter zero for free delivery. Optionally enter the merchandise subtotal at which delivery becomes free. Save the draft, try a destination and subtotal under **Preview draft rates**, then publish. A single retailer charges once per order. Combined checkout sums one chosen fee per fulfilling seller.

Expand **Zones, additional services and calculated rates** for service codes, regional filters, or calculated pricing. Selecting a pricing basis shows its inputs.

| Example | Rule |
| --- | --- |
| Domestic delivery | Standard, country `CY`, $4.00, free from $50.00 inclusive. |
| Local exception | Use the same service code and country. Enter a region, exact postal code, or a prefix such as `10*`, and the local fee. |
| Express upgrade | Add a rule with service code `express` and name Express. Eligible buyers can change service separately for each seller. |
| Parcels by size | Choose weight in grams or volume in cm³, inclusive minimum and maximum, and a fee. For successive weight bands use 0–500 g, then 501–1,000 g. |
| Local courier | Choose distance pricing, a country, dispatch latitude and longitude, radius, base fee and USD per km. Enter one destination postal centre per line as `postal code, latitude, longitude`. |

For parcel rules, find the variant by product, variant or seller name and save its packed weight in grams or all three packed dimensions in millimetres. Weight and volume sum across units in each seller group. Volume uses the sum of the individual packed volumes, rounded up once to a whole cm³. Missing measurements make only dependent services ineligible. A distance rule uses Haversine distance to the normalized postal-code centre, includes destinations on the radius and rounds the distance charge to the nearest cent. An unmapped postal code can still qualify for another service.

Within each service, an eligible seller rule wins over a shop-wide rule. Within a scope, exact postal codes win over prefixes, longer prefixes win over shorter ones, then region, country and worldwide follow. A region constraint breaks ties between identical postal matches. Postal matching ignores spaces, hyphens and case. A rule for another service adds a buyer choice. Staff can preview a seller draft against the published shop-wide rules, or a shop-wide draft with a selected seller's published overrides. Publication applies all draft changes for that owner together.

Existing country rates appear under **Existing country rates and mount defaults**. They supply the `standard` service and can be edited directly with their existing live revision. A published rule wins a tie with a legacy country rate. The explicit `free_delivery_countries` fallback applies when there are no eligible services. The buyer needs an eligible service for every selected seller before payment.

## Shop operations

The [package manifest](app.json) maps HTTP methods to request operations in [`api/`](api/).

Call `shop` in the current request. Prices, fees and thresholds are integer USD cents. Private reads use the signed-in actor. Use the public operations for package-owned records. Each form write verifies its CSRF token and runs in the request transaction. Seller operations require `shop.sell` or enrollment in the configured seller directory. Delivery configuration requires `shop.delivery`. A stale revision or price review returns 409. Invalid arguments return 422 and another buyer’s order returns 404.

| Operation | Result |
| --- | --- |
| `shop cart-summary` | Dictionary with `unit_count` and `cart_url`. Guests get a sign-in URL with a return destination. |
| `shop save-product $product $revision $title ?ship_from? $csrf` | Public product ID. Supply an empty ID and revision 0 to create. |
| `shop save-variant $product $variant $revision $label $unit_amount $stock $active $csrf` | Public variant ID. A plain product has one variant with an empty label. Set active to 0 to retire a variant. |
| `shop list-products ?page? ?limit?`, `shop get-product $product` | Browse products with active variants, or get all published options for one product. |
| `shop product-summaries $product_ids` | Minimum price, combined stock and number of active variants keyed by public product ID. Supply up to 100 IDs for your catalog page. |
| `shop order-counts` | Counts grouped by order state for staff with `shop.manage`. |
| `shop get-delivery-rate $seller $country` | Delivery administrators can read the current revision and terms before editing. |
| `shop get-variant $variant` | Published title, label, unit amount, currency, stock, owner, product ID and revision. |
| `shop add-item $variant $quantity $csrf`, `shop set-quantity $line $quantity $csrf` | Public cart line ID. A quantity of zero removes a line. |
| `shop cart` | Seller groups containing lines and subtotals, currency and checkout mode. |
| `shop set-delivery-rate $seller $country $method $fee $threshold $revision $csrf` | New revision. Use seller `*` for a shop-wide rate or a seller ID for an override. A threshold of -1 disables free delivery. Set a fee of 0 for explicitly free delivery. |
| `shop delivery-settings ?owner? ?page?` | Staff read the owner's revision, draft and published rule dictionaries keyed by rule ID, and a page of legacy country rates. |
| `shop save-delivery-rule $owner $id $revision $fields $csrf` | Create with an empty ID, or edit a draft rule. Returns `rule` and the new policy `revision`. |
| `shop remove-delivery-rule $owner $id $revision $csrf`, `shop discard-delivery-draft $owner $revision $csrf`, `shop publish-delivery-rules $owner $revision $csrf` | Edit or publish the whole owner's draft with an optimistic revision check. |
| `shop preview-delivery $owner $seller $address $parcel` | Staff preview the same eligible methods and fees as checkout. Supply `country`, optional `state` and `postal_code`, and sample `subtotal` in cents, `weight` in grams or `volume` in cm³. |
| `shop delivery-catalog ?search? ?page?`, `shop set-variant-package $variant $revision $package $csrf` | Find active variants as delivery staff. Staff or the variant's authorized seller can replace its `weight_g`, `length_mm`, `width_mm`, and `height_mm`. Omitted measurements are cleared. |
| `shop remove-delivery-rate $owner $country $revision $csrf` | Remove a live legacy country rate. |
| `shop review-checkout $selection ?destination? ?choices?` | Seller groups, subtotal, delivery fee, total, currency, state and review token. Select a seller ID or `*` in combined mode. Pass an address book form dictionary to quote delivery. Display the payable total only in the `ready` state. |
| `shop reserve-checkout $review_token $destination $csrf` | Dictionary with `order_id` and `checkout_url`. Retrying an accepted review reopens its order. |
| `shop list-orders ?page? ?limit?`, `shop get-order $id` | Paginated buyer history or an order with purchased lines, delivery groups and shipments. |
| `shop cancel-order $id $csrf` | Current order. Stock is released when the payments command confirms cancellation. |
| `shop list-shipments ?page? ?limit?`, `shop get-shipment $id` | Seller queue or that seller’s packing record and delivery details. |
| `shop dispatch-shipment $id $revision ?tracking? $csrf` | New revision after dispatch. |

A draft rule takes `method` and `fee` in cents. Optional fields include `service` (defaults to `standard`), `country` (defaults to `*`), `region`, `postal`, and `threshold` in cents. Set `basis` to `flat`, `weight`, `volume`, or `distance`. Weight and volume use `minimum` and `maximum`. Distance uses `latitude`, `longitude`, `radius_km`, `per_km` in cents and the multiline `postal_centres` field.

```tcl
set policy [shop delivery-settings *]
set change [shop save-delivery-rule * {} [dict get $policy revision] \
    {method Standard country CY fee 400 threshold 5000} $csrf]
# Preview before staff publish the draft in their confirmation POST.
set methods [shop preview-delivery * * {country CY} {subtotal 5000}]
```

### Header and checkout

A shared layout provider can collect `{shop/cart_link {style icon_text icon lucide/shopping-bag badge auto} header_bag}`. Include `widgets.jinja` and place `{{ widget("header_bag") }}` in the header. A custom page handler can call `set summary [shop cart-summary]` and expose its `unit_count` and `cart_url` to the template. The count includes requested units, including a line whose stock changed.

Collect `shop/checkout` to display an address picker, delivery review and payment handoff. A custom review handler can use the same operations. After verifying the form token, call `shop review-checkout $selection $form` and show the name, destination, every seller's merchandise subtotal, delivery method and fee, and the combined total. The confirmation form returns the review token and destination. In the signed-in reservation POST use:

```tcl
set form [dict get $request input body]
set reservation [shop reserve-checkout [dict get $form review_token] $form [dict get $form csrf]]
return [redirect [dict get $reservation checkout_url]]
```

The mounted checkout initially quotes the buyer's default shipping address when available. Buyers can switch to another saved or one-time address. A custom review can pass a dictionary of seller IDs to service codes as the third argument. Each group returns its eligible `options` and selected `service`. Checkout initially selects the cheapest eligible method, using service code to break price ties. Return the review's `delivery_choices` dictionary as a field in the reservation form. A changed address, cart, rate or selected service requires a fresh review. Reopening a receipt reads its stored breakdown. Wire app settlement callbacks for any app-owned purchases alongside the mounted shop.

### Widget styling

Every widget loads the mount’s `/_assets/shop.css` in the `ttrek-shop` cascade layer. Normal rules in the app stylesheet override the defaults. The package page extends `layout-base.jinja` and fills its `content` block. For one master across shopping and billing pages, put the `content` block inside a `body` block. Load the app stylesheet in that master. Tune `--shop-width` for the page measure and `--shop-icon-size` for the header glyph. Target `.ttrek-shop-order[data-state="pending"] .shop-status` to distinguish a pending receipt.

| Placement | Properties and CSS hooks |
| --- | --- |
| `shop/cart_link` | `style` accepts `text`, `icon`, `icon_text`. `icon` names a catalog glyph. `badge` accepts `auto`, `always`, `hidden`. Scope header rules to `.ttrek-shop-cart-link` and `.shop-badge`. |
| `shop/add_to_cart` | Required `variant` public ID. Style quantity inputs and the primary button under `.ttrek-shop-add-to-cart`. |
| `shop/cart`, `shop/checkout` | Scope to `.ttrek-shop-cart` or `.ttrek-shop-checkout`. Use `.shop-panel`, `.shop-line`, `.shop-total`, `.shop-notice` and `.shop-actions` for seller groups, amounts, warnings and controls. Checkout accepts a `selection` seller ID. |
| `shop/delivery_settings` | Staff editor and preview. Optional `owner` selects a seller, default `*`. Scope styles to `.ttrek-shop-delivery-settings`. |
| `shop/orders`, `shop/shipments` | Optional `page`. Style `.shop-history` and `.shop-empty`. The two `shop/recent_orders` and `shop/recent_shipments` widgets show three records. |
| `shop/order`, `shop/shipment` | Required public `id`. Style purchase lines, `.shop-address`, payment state and dispatch controls inside the widget root. |

```css
.site-header .ttrek-shop-cart-link {
  --shop-badge-bg: var(--brand);
  --shop-badge-fg: var(--on-brand);
}
.ttrek-shop {
  --shop-text: var(--ink);
  --shop-muted: var(--muted);
  --shop-surface: var(--paper);
  --shop-border: var(--rule);
  --shop-action-bg: var(--brand);
  --shop-action-fg: var(--on-brand);
  --shop-link: var(--brand);
  --shop-focus: var(--focus-ring);
  --shop-panel-radius: .5rem;
  --shop-space: 1.25rem;
}
```

Style the address book form with `.ttrek-shop-checkout .address-book-picker` and `.address-choice`. A pending receipt loads the billing mount’s status watcher. It refreshes the page when settlement changes the order. Use the billing mount's layout and styling hooks for card entry. Check keyboard focus, a narrow cart, an unavailable destination, changed stock, a pending payment and a paid receipt. Translate package labels in the app's `shop_ui` catalog.

## Browser assets

The `cdn.files` list in [app.json](app.json) registers the browser files under `assets/`. The host supplies the package URLs in `ttrek_cdn`. Standalone templates retain the original local routes. Register new imports and stylesheets with their sibling files and release a new package version when the bytes change.
