/**
 * Agentforce action: manages the customer's order cart in Fast_Food_Cart_Item__c.
 * All price, tax, and total math happens here with exact Decimal arithmetic so
 * the agent never has to calculate totals. Prices for added items are taken
 * from the live menu, not from the caller.
 */
public with sharing class FastFoodCartAction {

    public static final String DEFAULT_SESSION = 'DEFAULT_SESSION';
    public static final Decimal TAX_RATE = 0.0825;
    static final Set<String> ACTIONS = new Set<String>{ 'add', 'remove', 'update', 'clear', 'summary' };

    public class CartRequest {
        @InvocableVariable(label='Action' description='Cart operation: add, remove, update, clear, or summary.' required=true)
        public String action;

        @InvocableVariable(label='Session Key' description='Chat session identifier that owns the cart. Defaults to DEFAULT_SESSION.')
        public String sessionKey;

        @InvocableVariable(label='Restaurant' description='Restaurant of the item, exactly as returned by the menu search, for example McDonald\'s.')
        public String restaurant;

        @InvocableVariable(label='Item Name' description='Menu item name exactly as returned by the menu search, for example Big Mac.')
        public String itemName;

        @InvocableVariable(label='Unit Price' description='Menu price of one unit. The live menu price is always used when the item is found.')
        public Decimal unitPrice;

        @InvocableVariable(label='Quantity' description='Units to add or remove, or the new quantity for update. Defaults to 1.')
        public Integer quantity;

        @InvocableVariable(label='Customizations' description='Ingredient customizations exactly as the customer stated, for example no Dill Pickles, no onions.')
        public String customizations;
    }

    public class CartResponse {
        @InvocableVariable(label='Success' description='True when the cart operation succeeded.')
        public Boolean success;

        @InvocableVariable(label='Subtotal' description='Exact cart subtotal before tax.')
        public Decimal subtotal;

        @InvocableVariable(label='Tax' description='Sales tax at 8.25%, rounded half up to 2 decimals.')
        public Decimal tax;

        @InvocableVariable(label='Grand Total' description='Subtotal plus tax.')
        public Decimal grandTotal;

        @InvocableVariable(label='Item Count' description='Total number of units in the cart.')
        public Integer itemCount;

        @InvocableVariable(label='Cart Summary' description='Itemized receipt with customizations, subtotal, tax, and total.')
        public String cartSummary;

        @InvocableVariable(label='Error Message' description='Reason the operation failed, when Success is false.')
        public String errorMessage;
    }

    @InvocableMethod(label='Manage Fast Food Cart' description='Adds, removes, updates, clears, or summarizes items in the customer order cart with exact price and tax calculations.')
    public static List<CartResponse> manageCart(List<CartRequest> requests) {
        // Callouts are not allowed after DML in the same transaction, so load the menu up front.
        List<GoogleSheetMenuAction.MenuItem> menu;
        String menuError;
        for (CartRequest req : requests) {
            if (req != null && normalizeAction(req.action) == 'add') {
                try {
                    menu = GoogleSheetMenuAction.loadMenu();
                } catch (Exception e) {
                    menuError = 'Unable to verify the item against the live menu: ' + e.getMessage();
                }
                break;
            }
        }

        List<CartResponse> responses = new List<CartResponse>();
        for (CartRequest req : requests) {
            try {
                responses.add(process(req, menu, menuError));
            } catch (Exception e) {
                CartResponse res = new CartResponse();
                res.success = false;
                res.errorMessage = e.getMessage();
                responses.add(res);
            }
        }
        return responses;
    }

    static CartResponse process(CartRequest req, List<GoogleSheetMenuAction.MenuItem> menu, String menuError) {
        String action = normalizeAction(req == null ? null : req.action);
        if (!ACTIONS.contains(action)) {
            return failure('Unknown cart action. Use add, remove, update, clear, or summary.', null);
        }
        String sessionKey = String.isBlank(req.sessionKey) ? DEFAULT_SESSION : req.sessionKey.trim();
        String customizations = cleanCustomizations(req.customizations);
        Integer quantity = req.quantity == null ? 1 : req.quantity;

        if (action == 'clear') {
            delete as user [SELECT Id FROM Fast_Food_Cart_Item__c WHERE Session_Key__c = :sessionKey WITH USER_MODE];
            return summarize(sessionKey, null);
        }
        if (action == 'summary') {
            return summarize(sessionKey, null);
        }
        if (String.isBlank(req.itemName)) {
            return failure('Item Name is required for ' + action + '.', sessionKey);
        }

        if (action == 'add') {
            if (menuError != null) return failure(menuError, sessionKey);
            if (quantity < 1) return failure('Quantity to add must be at least 1.', sessionKey);
            GoogleSheetMenuAction.MenuItem mi = GoogleSheetMenuAction.findItem(menu, req.restaurant, req.itemName);
            if (mi == null || mi.price == null) {
                return failure('"' + req.itemName.trim() + '"' + (String.isBlank(req.restaurant) ? '' : ' from ' + req.restaurant.trim())
                    + ' was not found on the live menu. Search the menu and use the exact item name.', sessionKey);
            }
            String note = (req.unitPrice != null && req.unitPrice.setScale(2) != mi.price)
                ? 'Note: the live menu price for ' + mi.item + ' is $' + money(mi.price) + ', not $' + money(req.unitPrice) + '.'
                : null;
            Fast_Food_Cart_Item__c line = findLine(sessionKey, mi.restaurant, mi.item, customizations);
            if (line == null) {
                insert as user new Fast_Food_Cart_Item__c(
                    Session_Key__c = sessionKey,
                    Restaurant__c = mi.restaurant,
                    Item_Name__c = mi.item,
                    Unit_Price__c = mi.price,
                    Quantity__c = quantity,
                    Customizations__c = customizations
                );
            } else {
                line.Quantity__c = line.Quantity__c + quantity;
                line.Unit_Price__c = mi.price;
                update as user line;
            }
            return summarize(sessionKey, note);
        }

        Fast_Food_Cart_Item__c line = findLineForChange(sessionKey, req.restaurant, req.itemName, customizations);
        if (line == null) {
            return failure('"' + req.itemName.trim() + '" is not in the cart.', sessionKey);
        }
        Integer newQuantity = action == 'remove'
            ? Integer.valueOf(line.Quantity__c) - Math.max(quantity, 1)
            : quantity;
        if (newQuantity <= 0) {
            delete as user line;
        } else {
            line.Quantity__c = newQuantity;
            update as user line;
        }
        return summarize(sessionKey, null);
    }

    // ---------- Lookup ----------

    static Fast_Food_Cart_Item__c findLine(String sessionKey, String restaurant, String itemName, String customizations) {
        List<Fast_Food_Cart_Item__c> lines = [
            SELECT Id, Quantity__c, Unit_Price__c
            FROM Fast_Food_Cart_Item__c
            WHERE Session_Key__c = :sessionKey AND Restaurant__c = :restaurant
                AND Item_Name__c = :itemName AND Customizations__c = :customizations
            WITH USER_MODE
            LIMIT 1
        ];
        return lines.isEmpty() ? null : lines[0];
    }

    // Exact match first. If the caller gave no customizations and exactly one line
    // for that item exists, use it so "remove the Big Mac" works without restating them.
    static Fast_Food_Cart_Item__c findLineForChange(String sessionKey, String restaurant, String itemName, String customizations) {
        List<Fast_Food_Cart_Item__c> candidates = [
            SELECT Id, Restaurant__c, Quantity__c, Customizations__c
            FROM Fast_Food_Cart_Item__c
            WHERE Session_Key__c = :sessionKey AND Item_Name__c = :itemName.trim()
            WITH USER_MODE
        ];
        String restaurantFilter = String.isBlank(restaurant) ? null : restaurant.trim();
        List<Fast_Food_Cart_Item__c> sameItem = new List<Fast_Food_Cart_Item__c>();
        for (Fast_Food_Cart_Item__c c : candidates) {
            if (restaurantFilter != null && c.Restaurant__c != restaurantFilter) continue;
            if (c.Customizations__c == customizations) return c;
            sameItem.add(c);
        }
        return (customizations == null && sameItem.size() == 1) ? sameItem[0] : null;
    }

    // ---------- Totals ----------

    @TestVisible
    static CartResponse summarize(String sessionKey, String note) {
        List<Fast_Food_Cart_Item__c> lines = [
            SELECT Restaurant__c, Item_Name__c, Unit_Price__c, Quantity__c, Customizations__c
            FROM Fast_Food_Cart_Item__c
            WHERE Session_Key__c = :sessionKey
            WITH USER_MODE
            ORDER BY CreatedDate, Name
        ];
        Decimal subtotal = 0;
        Integer count = 0;
        List<String> receipt = new List<String>();
        for (Fast_Food_Cart_Item__c l : lines) {
            Integer qty = Integer.valueOf(l.Quantity__c);
            Decimal lineTotal = l.Unit_Price__c * qty;
            subtotal += lineTotal;
            count += qty;
            receipt.add((receipt.size() + 1) + '. ' + qty + ' x ' + l.Item_Name__c + ' (' + l.Restaurant__c + ')'
                + (String.isBlank(l.Customizations__c) ? '' : ' [' + l.Customizations__c + ']')
                + ' @ $' + money(l.Unit_Price__c) + ' = $' + money(lineTotal));
        }
        subtotal = subtotal.setScale(2, RoundingMode.HALF_UP);
        Decimal tax = (subtotal * TAX_RATE).setScale(2, RoundingMode.HALF_UP);

        CartResponse res = new CartResponse();
        res.success = true;
        res.subtotal = subtotal;
        res.tax = tax;
        res.grandTotal = subtotal + tax;
        res.itemCount = count;
        String body = lines.isEmpty()
            ? 'The cart is empty.'
            : String.join(receipt, '\n')
                + '\nSubtotal: $' + money(subtotal)
                + '\nTax (8.25%): $' + money(tax)
                + '\nTotal: $' + money(res.grandTotal);
        res.cartSummary = note == null ? body : note + '\n' + body;
        return res;
    }

    // ---------- Helpers ----------

    static CartResponse failure(String message, String sessionKey) {
        CartResponse res = sessionKey == null ? new CartResponse() : summarize(sessionKey, null);
        res.success = false;
        res.errorMessage = message;
        return res;
    }

    static String normalizeAction(String action) {
        return action == null ? null : action.trim().toLowerCase();
    }

    static String cleanCustomizations(String raw) {
        if (String.isBlank(raw)) return null;
        String c = raw.trim();
        // Strip wrapping parentheses pasted from the configurator, e.g. "(no Dill Pickles)".
        if (c.startsWith('(') && c.endsWith(')')) c = c.substring(1, c.length() - 1).trim();
        if (String.isBlank(c) || c.equalsIgnoreCase('none')) return null;
        return c.abbreviate(255);
    }

    static String money(Decimal d) {
        return d.setScale(2, RoundingMode.HALF_UP).toPlainString();
    }
}