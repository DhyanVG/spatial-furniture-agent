/**
 * Agentforce action: searches the live published Google Sheet fast food menu.
 * The sheet is the single source of truth for restaurants, items, prices,
 * calories, and ingredients, so the agent never has to guess them.
 */
public with sharing class GoogleSheetMenuAction {

    public static final String GOOGLE_SHEET_CSV_URL =
        'https://docs.google.com/spreadsheets/d/e/2PACX-1vTCmZaw8aGgLOR-6eshV23FaXk_PqmLJ1S_1Fct6eiBxyvzS1C0TT3Bzjcir1cRMfgXPyQYfxA1dV7t/pub?gid=0&single=true&output=csv';

    @TestVisible static final Integer DEFAULT_MAX_RESULTS = 10;
    @TestVisible static final Integer MAX_RESULTS_CAP = 20;
    static final Integer MAX_REDIRECTS = 5;
    static final Integer TIMEOUT_MS = 20000;

    public class MenuRequest {
        @InvocableVariable(label='Restaurant' description='Optional restaurant name filter, case-insensitive partial match, for example McDonald\'s or Taco Bell.')
        public String restaurant;

        @InvocableVariable(label='Search Query' description='Optional keywords matched against the item name and key ingredients, for example Big Mac or bacon.')
        public String searchQuery;

        @InvocableVariable(label='Category' description='Optional category filter, case-insensitive partial match, for example Burger, Chicken, Pizza, Beverage, Dessert, Sides, Breakfast.')
        public String category;

        @InvocableVariable(label='Max Results' description='Maximum number of menu items to return. Defaults to 10, capped at 20.')
        public Integer maxResults;
    }

    public class MenuResponse {
        @InvocableVariable(label='Success' description='True when the live menu was fetched and searched.')
        public Boolean success;

        @InvocableVariable(label='Total Matches' description='Total number of menu items that matched the filters, before applying Max Results.')
        public Integer totalMatches;

        @InvocableVariable(label='Formatted Menu' description='Matching items, one per line: Restaurant | Item | Category | $Price | Calories | Ingredients.')
        public String formattedMenu;

        @InvocableVariable(label='Error Message' description='Reason the search failed, when Success is false.')
        public String errorMessage;
    }

    public class MenuItem {
        public String restaurant;
        public String item;
        public String category;
        public Decimal price;
        public Integer calories;
        public String keyIngredients;
    }

    @InvocableMethod(label='Search Fast Food Menu' description='Searches the live Google Sheet fast food menu by restaurant, item keyword, or category and returns exact prices, calories, and ingredients.')
    public static List<MenuResponse> searchMenu(List<MenuRequest> requests) {
        List<MenuResponse> responses = new List<MenuResponse>();
        List<MenuItem> menu;
        String fetchError;
        try {
            menu = loadMenu();
        } catch (Exception e) {
            fetchError = 'Unable to load the live menu: ' + e.getMessage();
        }
        for (MenuRequest req : requests) {
            responses.add(fetchError == null ? search(menu, req) : failure(fetchError));
        }
        return responses;
    }

    /** Fetches and parses the live menu. Shared with FastFoodCartAction for price verification. */
    public static List<MenuItem> loadMenu() {
        return parseMenu(fetchCsv());
    }

    /** Returns the live menu row whose restaurant and exact item name match, or null. */
    public static MenuItem findItem(List<MenuItem> menu, String restaurant, String itemName) {
        String restaurantFilter = normalize(restaurant);
        String itemFilter = normalize(itemName);
        if (itemFilter == null) return null;
        for (MenuItem mi : menu) {
            if (restaurantFilter != null && !matchesRestaurant(mi.restaurant, restaurantFilter)) continue;
            if (normalize(mi.item) == itemFilter) return mi;
        }
        return null;
    }

    // ---------- Search ----------

    @TestVisible
    static MenuResponse search(List<MenuItem> menu, MenuRequest req) {
        String restaurantFilter = normalize(req == null ? null : req.restaurant);
        String categoryFilter = normalize(req == null ? null : req.category);
        List<String> queryTokens = tokenize(req == null ? null : req.searchQuery);
        Integer limitCount = (req == null || req.maxResults == null || req.maxResults < 1)
            ? DEFAULT_MAX_RESULTS
            : Math.min(req.maxResults, MAX_RESULTS_CAP);

        Integer matches = 0;
        List<String> lines = new List<String>();
        for (MenuItem mi : menu) {
            if (restaurantFilter != null && !matchesRestaurant(mi.restaurant, restaurantFilter)) continue;
            if (categoryFilter != null && !normalize(mi.category).contains(categoryFilter)) continue;
            if (!queryTokens.isEmpty()) {
                String haystack = normalize(mi.item + ' ' + mi.keyIngredients);
                Boolean all = true;
                for (String t : queryTokens) {
                    if (!haystack.contains(t)) { all = false; break; }
                }
                if (!all) continue;
            }
            matches++;
            if (lines.size() < limitCount) lines.add(formatLine(mi));
        }

        MenuResponse res = new MenuResponse();
        res.success = true;
        res.totalMatches = matches;
        if (matches == 0) {
            res.formattedMenu = 'No menu items matched the search.';
        } else {
            String header = 'Showing ' + lines.size() + ' of ' + matches + ' matching items.\n'
                + 'Restaurant | Item | Category | Price | Calories | Ingredients\n';
            res.formattedMenu = header + String.join(lines, '\n');
        }
        return res;
    }

    // Restaurant names vary in punctuation ("McDonald's" vs "McDonalds"), so compare
    // both the normalized text and an alphanumeric-only form.
    static Boolean matchesRestaurant(String value, String filter) {
        String v = normalize(value);
        if (v.contains(filter)) return true;
        String vCompact = v.replaceAll('[^a-z0-9]', '');
        String fCompact = filter.replaceAll('[^a-z0-9]', '');
        return String.isNotBlank(fCompact) && vCompact.contains(fCompact);
    }

    static String formatLine(MenuItem mi) {
        return mi.restaurant + ' | ' + mi.item + ' | ' + mi.category + ' | '
            + (mi.price == null ? 'Price unavailable' : '$' + mi.price.setScale(2).toPlainString()) + ' | '
            + (mi.calories == null ? 'Calories unavailable' : mi.calories + ' cal') + ' | '
            + mi.keyIngredients;
    }

    static String normalize(String s) {
        if (s == null) return null;
        String n = s.trim().toLowerCase().replace('’', '\'');
        return String.isBlank(n) ? null : n;
    }

    static List<String> tokenize(String s) {
        List<String> tokens = new List<String>();
        String n = normalize(s);
        if (n == null) return tokens;
        for (String t : n.split('\\s+')) {
            if (String.isNotBlank(t)) tokens.add(t);
        }
        return tokens;
    }

    static MenuResponse failure(String message) {
        MenuResponse res = new MenuResponse();
        res.success = false;
        res.totalMatches = 0;
        res.errorMessage = message;
        return res;
    }

    // ---------- HTTP ----------

    @TestVisible
    static String fetchCsv() {
        String url = GOOGLE_SHEET_CSV_URL;
        Http http = new Http();
        for (Integer hop = 0; hop <= MAX_REDIRECTS; hop++) {
            HttpRequest req = new HttpRequest();
            req.setEndpoint(url);
            req.setMethod('GET');
            req.setTimeout(TIMEOUT_MS);
            HttpResponse res = http.send(req);
            Integer code = res.getStatusCode();
            if (code >= 300 && code < 400) {
                String location = res.getHeader('Location');
                if (String.isBlank(location)) {
                    throw new MenuException('Redirect ' + code + ' without a Location header.');
                }
                url = location;
                continue;
            }
            if (code != 200) {
                throw new MenuException('Google Sheet returned HTTP ' + code + '.');
            }
            return res.getBody();
        }
        throw new MenuException('Too many redirects while fetching the Google Sheet.');
    }

    // ---------- CSV ----------

    @TestVisible
    static List<MenuItem> parseMenu(String csv) {
        List<List<String>> rows = parseCsv(csv);
        List<MenuItem> items = new List<MenuItem>();
        if (rows.isEmpty()) return items;

        List<String> header = rows[0];
        Integer colRestaurant = findColumn(header, 'restaurant', 0);
        Integer colItem = findColumn(header, 'item', 1);
        Integer colCategory = findColumn(header, 'category', 2);
        Integer colPrice = findColumn(header, 'price', 4);
        Integer colCalories = findColumn(header, 'calor', 5);
        Integer colIngredients = findColumn(header, 'ingredient', 6);

        for (Integer i = 1; i < rows.size(); i++) {
            List<String> r = rows[i];
            String itemName = cell(r, colItem);
            if (String.isBlank(itemName)) continue;
            MenuItem mi = new MenuItem();
            mi.restaurant = cell(r, colRestaurant);
            mi.item = itemName;
            mi.category = cell(r, colCategory);
            mi.price = parsePrice(cell(r, colPrice));
            mi.calories = parseCalories(cell(r, colCalories));
            mi.keyIngredients = cell(r, colIngredients);
            items.add(mi);
        }
        return items;
    }

    static Integer findColumn(List<String> header, String keyword, Integer fallback) {
        for (Integer i = 0; i < header.size(); i++) {
            if (header[i] != null && header[i].toLowerCase().contains(keyword)) return i;
        }
        return fallback;
    }

    static String cell(List<String> row, Integer idx) {
        return (idx != null && idx < row.size() && row[idx] != null) ? row[idx].trim() : '';
    }

    @TestVisible
    static Decimal parsePrice(String raw) {
        if (String.isBlank(raw)) return null;
        String cleaned = raw.replaceAll('[^0-9.]', '');
        if (String.isBlank(cleaned)) return null;
        try {
            return Decimal.valueOf(cleaned).setScale(2, RoundingMode.HALF_UP);
        } catch (Exception e) {
            return null;
        }
    }

    @TestVisible
    static Integer parseCalories(String raw) {
        if (String.isBlank(raw)) return null;
        String digits = raw.replaceAll('[^0-9]', '');
        return String.isBlank(digits) ? null : Integer.valueOf(digits);
    }

    /**
     * State-machine CSV parser: supports quoted fields containing commas and
     * line breaks, "" escaped quotes, and \r\n or \n line endings.
     * Unquoted runs are sliced with substring to keep CPU time low on large sheets.
     */
    @TestVisible
    static List<List<String>> parseCsv(String csv) {
        List<List<String>> rows = new List<List<String>>();
        if (String.isEmpty(csv)) return rows;

        final Integer QUOTE = 34, COMMA = 44, CR = 13, LF = 10;
        Integer n = csv.length();
        List<String> row = new List<String>();
        String field = '';
        Boolean inQuotes = false;
        Integer runStart = 0;
        Integer i = 0;

        while (i < n) {
            Integer c = csv.charAt(i);
            if (inQuotes) {
                if (c == QUOTE) {
                    field += csv.substring(runStart, i);
                    if (i + 1 < n && csv.charAt(i + 1) == QUOTE) {
                        field += '"';
                        i += 2;
                    } else {
                        inQuotes = false;
                        i++;
                    }
                    runStart = i;
                    continue;
                }
                i++;
                continue;
            }
            if (c == QUOTE) {
                field += csv.substring(runStart, i);
                inQuotes = true;
                i++;
                runStart = i;
            } else if (c == COMMA) {
                row.add(field + csv.substring(runStart, i));
                field = '';
                i++;
                runStart = i;
            } else if (c == CR || c == LF) {
                row.add(field + csv.substring(runStart, i));
                rows.add(row);
                row = new List<String>();
                field = '';
                i += (c == CR && i + 1 < n && csv.charAt(i + 1) == LF) ? 2 : 1;
                runStart = i;
            } else {
                i++;
            }
        }
        if (runStart < n || !row.isEmpty() || field != '') {
            row.add(field + csv.substring(runStart, n));
            rows.add(row);
        }
        return rows;
    }

    public class MenuException extends Exception {}
}