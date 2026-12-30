@IsTest
private class FastFoodActionsTest {

    // Mirrors the live sheet: blank restaurant header, quoted commas, "" escapes, CRLF.
    static final String SAMPLE_CSV =
        ',Item,Category,Sizes/Options,Price,Estimated Calories,Key Ingredients\r\n'
        + 'McDonald\'s,Big Mac,Burger,"Sandwich Only ($5.49, 590 cal), Meal ($9.49, 1080 cal)",$5.49,590,"Two beef patties, sesame seed bun, Big Mac sauce, American cheese, lettuce, pickles, onions"\r\n'
        + 'McDonald\'s,McChicken,Chicken,"Sandwich Only",$3.29,400,"Crispy chicken patty, mayo, shredded lettuce"\r\n'
        + 'Taco Bell,Crunchwrap Supreme,Taco / Burrito / Bowl,"Single",$5.79,530,"Beef, nacho cheese, ""crunchy"" tostada shell, sour cream"\n'
        + 'Domino\'s,Pepperoni Pizza,Pizza,"Medium, Large",$13.99,"2,080","Pepperoni, mozzarella, tomato sauce"\n'
        + ',,,,,,\n';

    class SheetMock implements HttpCalloutMock {
        Boolean redirectFirst;
        Integer finalStatus;
        SheetMock(Boolean redirectFirst, Integer finalStatus) {
            this.redirectFirst = redirectFirst;
            this.finalStatus = finalStatus;
        }
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            if (redirectFirst && req.getEndpoint().startsWith('https://docs.google.com')) {
                res.setStatusCode(307);
                res.setHeader('Location', 'https://doc-0s-bs-sheets.googleusercontent.com/pub/test?output=csv');
                return res;
            }
            res.setStatusCode(finalStatus);
            res.setBody(finalStatus == 200 ? SAMPLE_CSV : '');
            return res;
        }
    }

    static GoogleSheetMenuAction.MenuResponse run(String restaurant, String query, String category, Integer maxResults) {
        GoogleSheetMenuAction.MenuRequest req = new GoogleSheetMenuAction.MenuRequest();
        req.restaurant = restaurant;
        req.searchQuery = query;
        req.category = category;
        req.maxResults = maxResults;
        return GoogleSheetMenuAction.searchMenu(new List<GoogleSheetMenuAction.MenuRequest>{ req })[0];
    }

    @IsTest
    static void parsesQuotedCsv() {
        List<List<String>> rows = GoogleSheetMenuAction.parseCsv(SAMPLE_CSV);
        Assert.areEqual(6, rows.size(), 'Header + 5 rows, trailing newline adds no row');
        Assert.areEqual('Sandwich Only ($5.49, 590 cal), Meal ($9.49, 1080 cal)', rows[1][3]);
        Assert.areEqual('Beef, nacho cheese, "crunchy" tostada shell, sour cream', rows[3][6]);
        Assert.areEqual(7, rows[1].size());

        List<List<String>> multiline = GoogleSheetMenuAction.parseCsv('a,"line1\nline2"\nb,c');
        Assert.areEqual(2, multiline.size());
        Assert.areEqual('line1\nline2', multiline[0][1]);
        Assert.areEqual('c', multiline[1][1]);
        Assert.areEqual(0, GoogleSheetMenuAction.parseCsv('').size());
    }

    @IsTest
    static void mapsColumnsAndValues() {
        List<GoogleSheetMenuAction.MenuItem> items = GoogleSheetMenuAction.parseMenu(SAMPLE_CSV);
        Assert.areEqual(4, items.size(), 'Blank item row is skipped');
        Assert.areEqual('McDonald\'s', items[0].restaurant, 'Blank restaurant header falls back to column 0');
        Assert.areEqual(5.49, items[0].price);
        Assert.areEqual(590, items[0].calories);
        Assert.areEqual(2080, items[3].calories);
        Assert.areEqual(null, GoogleSheetMenuAction.parsePrice('n/a'));
        Assert.areEqual(null, GoogleSheetMenuAction.parseCalories(''));
    }

    @IsTest
    static void followsRedirectAndFiltersByRestaurant() {
        Test.setMock(HttpCalloutMock.class, new SheetMock(true, 200));
        Test.startTest();
        GoogleSheetMenuAction.MenuResponse res = run('mcdonalds', null, null, null);
        Test.stopTest();
        Assert.isTrue(res.success, 'Unexpected error: ' + res.errorMessage);
        Assert.areEqual(2, res.totalMatches);
        Assert.isTrue(res.formattedMenu.contains('McDonald\'s | Big Mac | Burger | $5.49 | 590 cal | Two beef patties'), res.formattedMenu);
    }

    @IsTest
    static void filtersByQueryIngredientAndCategory() {
        Test.setMock(HttpCalloutMock.class, new SheetMock(false, 200));
        Test.startTest();
        GoogleSheetMenuAction.MenuResponse byName = run(null, 'big mac', null, null);
        GoogleSheetMenuAction.MenuResponse byIngredient = run(null, 'MOZZARELLA', null, null);
        GoogleSheetMenuAction.MenuResponse byCategory = run(null, null, 'taco', null);
        GoogleSheetMenuAction.MenuResponse none = run('Wendy\'s', null, null, null);
        Test.stopTest();
        Assert.areEqual(1, byName.totalMatches);
        Assert.isTrue(byIngredient.formattedMenu.contains('Pepperoni Pizza'));
        Assert.areEqual(1, byCategory.totalMatches);
        Assert.isTrue(byCategory.formattedMenu.contains('Crunchwrap Supreme'));
        Assert.areEqual(0, none.totalMatches);
        Assert.areEqual('No menu items matched the search.', none.formattedMenu);
    }

    @IsTest
    static void appliesMaxResultsLimits() {
        Test.setMock(HttpCalloutMock.class, new SheetMock(false, 200));
        Test.startTest();
        GoogleSheetMenuAction.MenuResponse one = run(null, null, null, 1);
        GoogleSheetMenuAction.MenuResponse capped = run(null, null, null, 500);
        Test.stopTest();
        Assert.areEqual(4, one.totalMatches);
        Assert.isTrue(one.formattedMenu.startsWith('Showing 1 of 4'), one.formattedMenu);
        Assert.isTrue(capped.formattedMenu.startsWith('Showing 4 of 4'), capped.formattedMenu);
    }

    @IsTest
    static void reportsHttpFailure() {
        Test.setMock(HttpCalloutMock.class, new SheetMock(false, 500));
        Test.startTest();
        GoogleSheetMenuAction.MenuResponse res = run(null, 'big mac', null, null);
        Test.stopTest();
        Assert.isFalse(res.success);
        Assert.isTrue(res.errorMessage.contains('HTTP 500'), res.errorMessage);
    }

    // ---------- Cart ----------

    // Cart access is enforced in user mode, so cart tests run as a user with the agent permission set.
    // Created in @TestSetup so the setup DML does not block the menu callout in each test.
    @TestSetup
    static void createAgentUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String uniq = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            Alias = 'ffagent', Email = 'ffagent' + uniq + '@example.com', Username = 'ffagent' + uniq + '@example.com.test',
            LastName = 'FastFoodAgentTest', ProfileId = p.Id, TimeZoneSidKey = 'America/Los_Angeles',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
        );
        insert u;
        PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'FastFood_Agent_Access'];
        insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
    }

    static User agentUser() {
        return [SELECT Id FROM User WHERE LastName = 'FastFoodAgentTest' LIMIT 1];
    }

    static FastFoodCartAction.CartRequest cartReq(String action, String restaurant, String item, Decimal price, Integer qty, String customizations) {
        FastFoodCartAction.CartRequest req = new FastFoodCartAction.CartRequest();
        req.action = action;
        req.sessionKey = 'TEST_SESSION';
        req.restaurant = restaurant;
        req.itemName = item;
        req.unitPrice = price;
        req.quantity = qty;
        req.customizations = customizations;
        return req;
    }

    static FastFoodCartAction.CartResponse cart(String action, String restaurant, String item, Decimal price, Integer qty, String customizations) {
        return FastFoodCartAction.manageCart(new List<FastFoodCartAction.CartRequest>{
            cartReq(action, restaurant, item, price, qty, customizations)
        })[0];
    }

    @IsTest
    static void addsIncrementsAndComputesExactTotals() {
        System.runAs(agentUser()) {
            Test.setMock(HttpCalloutMock.class, new SheetMock(true, 200));
            Test.startTest();
            // One invocation with several adds: the menu is loaded once before any DML.
            List<FastFoodCartAction.CartResponse> all = FastFoodCartAction.manageCart(new List<FastFoodCartAction.CartRequest>{
                cartReq('add', 'McDonald\'s', 'Big Mac', 5.49, 1, '(no Dill Pickles)'),
                cartReq('add', 'McDonald\'s', 'big mac', 5.49, 1, 'no Dill Pickles'),
                cartReq('add', 'McDonalds', 'McChicken', null, null, null)
            });
            FastFoodCartAction.CartResponse res = all[2];
            Test.stopTest();

            Assert.isTrue(res.success, 'Unexpected error: ' + res.errorMessage);
            Assert.areEqual(2, [SELECT COUNT() FROM Fast_Food_Cart_Item__c], 'Same item + customization increments one line');
            Assert.areEqual(3, res.itemCount);
            Assert.areEqual(14.27, res.subtotal);
            Assert.areEqual(1.18, res.tax, '14.27 x 8.25% = 1.177275 rounds half up');
            Assert.areEqual(15.45, res.grandTotal);
            Assert.isTrue(res.cartSummary.contains('2 x Big Mac (McDonald\'s) [no Dill Pickles] @ $5.49 = $10.98'), res.cartSummary);
            Assert.isTrue(res.cartSummary.contains('Total: $15.45'), res.cartSummary);
        }
    }

    @IsTest
    static void usesLiveMenuPriceAndRejectsUnknownItems() {
        System.runAs(agentUser()) {
            Test.setMock(HttpCalloutMock.class, new SheetMock(false, 200));
            Test.startTest();
            List<FastFoodCartAction.CartResponse> all = FastFoodCartAction.manageCart(new List<FastFoodCartAction.CartRequest>{
                cartReq('add', 'McDonald\'s', 'Big Mac', 3.00, 1, null),
                cartReq('add', 'Wendy\'s', 'Zorblax Burger', 1.00, 1, null)
            });
            FastFoodCartAction.CartResponse wrongPrice = all[0];
            FastFoodCartAction.CartResponse unknown = all[1];
            Test.stopTest();

            Assert.isTrue(wrongPrice.success);
            Assert.areEqual(5.49, wrongPrice.subtotal);
            Assert.isTrue(wrongPrice.cartSummary.startsWith('Note: the live menu price for Big Mac is $5.49, not $3.00.'), wrongPrice.cartSummary);
            Assert.isFalse(unknown.success);
            Assert.isTrue(unknown.errorMessage.contains('not found on the live menu'), unknown.errorMessage);
            Assert.areEqual(1, unknown.itemCount, 'Failed add still reports the current cart');
        }
    }

    @IsTest
    static void reportsMenuUnavailableOnAdd() {
        System.runAs(agentUser()) {
            Test.setMock(HttpCalloutMock.class, new SheetMock(false, 503));
            Test.startTest();
            FastFoodCartAction.CartResponse res = cart('add', 'McDonald\'s', 'Big Mac', 5.49, 1, null);
            Test.stopTest();
            Assert.isFalse(res.success);
            Assert.isTrue(res.errorMessage.contains('Unable to verify'), res.errorMessage);
            Assert.areEqual(0, [SELECT COUNT() FROM Fast_Food_Cart_Item__c]);
        }
    }

    static void seedCart() {
        insert new List<Fast_Food_Cart_Item__c>{
            new Fast_Food_Cart_Item__c(Session_Key__c = 'TEST_SESSION', Restaurant__c = 'McDonald\'s', Item_Name__c = 'Big Mac',
                Unit_Price__c = 5.49, Quantity__c = 3, Customizations__c = 'no onions'),
            new Fast_Food_Cart_Item__c(Session_Key__c = 'TEST_SESSION', Restaurant__c = 'McDonald\'s', Item_Name__c = 'McChicken',
                Unit_Price__c = 3.29, Quantity__c = 1),
            new Fast_Food_Cart_Item__c(Session_Key__c = 'OTHER_SESSION', Restaurant__c = 'McDonald\'s', Item_Name__c = 'McChicken',
                Unit_Price__c = 3.29, Quantity__c = 5)
        };
    }

    @IsTest
    static void removesUpdatesAndIsolatesSessions() {
        System.runAs(agentUser()) {
            seedCart();
            Test.startTest();
            FastFoodCartAction.CartResponse afterRemove = cart('remove', 'McDonald\'s', 'Big Mac', null, null, null);
            FastFoodCartAction.CartResponse afterUpdate = cart('update', null, 'Big Mac', null, 5, 'no onions');
            FastFoodCartAction.CartResponse afterDelete = cart('remove', null, 'McChicken', null, 1, null);
            FastFoodCartAction.CartResponse missing = cart('remove', null, 'Whopper', null, 1, null);
            FastFoodCartAction.CartResponse zeroUpdate = cart('update', null, 'Big Mac', null, 0, null);
            Test.stopTest();

            Assert.areEqual(3, afterRemove.itemCount, 'Big Mac 3 -> 2, plus 1 McChicken');
            Assert.areEqual(14.27, afterRemove.subtotal);
            Assert.areEqual(6, afterUpdate.itemCount);
            Assert.areEqual(5, afterDelete.itemCount);
            Assert.areEqual(0, [SELECT COUNT() FROM Fast_Food_Cart_Item__c WHERE Session_Key__c = 'TEST_SESSION' AND Item_Name__c = 'McChicken']);
            Assert.isFalse(missing.success);
            Assert.areEqual(0, zeroUpdate.itemCount, 'Update to 0 deletes the line');
            Assert.areEqual(5, [SELECT Quantity__c FROM Fast_Food_Cart_Item__c WHERE Session_Key__c = 'OTHER_SESSION'].Quantity__c);
        }
    }

    @IsTest
    static void summarizesClearsAndValidates() {
        System.runAs(agentUser()) {
            seedCart();
            Test.startTest();
            FastFoodCartAction.CartResponse summary = cart('summary', null, null, null, null, null);
            FastFoodCartAction.CartResponse cleared = cart('CLEAR', null, null, null, null, null);
            FastFoodCartAction.CartResponse bad = cart('checkout', null, null, null, null, null);
            FastFoodCartAction.CartResponse noItem = cart('remove', null, null, null, null, null);

            FastFoodCartAction.CartRequest defaultReq = new FastFoodCartAction.CartRequest();
            defaultReq.action = 'summary';
            FastFoodCartAction.CartResponse defaultSession = FastFoodCartAction.manageCart(new List<FastFoodCartAction.CartRequest>{ defaultReq })[0];
            Test.stopTest();

            Assert.areEqual(4, summary.itemCount);
            Assert.areEqual(19.76, summary.subtotal);
            Assert.areEqual(1.63, summary.tax, '19.76 x 8.25% = 1.6302');
            Assert.areEqual(21.39, summary.grandTotal);
            Assert.areEqual(0, cleared.itemCount);
            Assert.areEqual('The cart is empty.', cleared.cartSummary);
            Assert.areEqual(1, [SELECT COUNT() FROM Fast_Food_Cart_Item__c], 'Clear only affects its own session');
            Assert.isFalse(bad.success);
            Assert.isFalse(noItem.success);
            Assert.isTrue(defaultSession.success);
            Assert.areEqual(0, defaultSession.itemCount);
        }
    }
}