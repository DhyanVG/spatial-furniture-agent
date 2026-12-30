@IsTest
private class PortfolioActionsTest {

    private static final String MAIN = 'Test Growth & Income';
    private static final String EMPTY = 'Test Empty';

    @TestSetup
    static void setup() {
        Portfolio__c main = new Portfolio__c(Name = MAIN, Risk_Profile__c = 'Moderate', Cash_Balance__c = 1000,
            Max_Single_Stock_Pct__c = 20, Max_Sector_Pct__c = 35);
        Portfolio__c empty = new Portfolio__c(Name = EMPTY, Risk_Profile__c = 'Conservative', Cash_Balance__c = 500,
            Max_Single_Stock_Pct__c = 20, Max_Sector_Pct__c = 35);
        Database.insert(new List<Portfolio__c>{ main, empty }, AccessLevel.SYSTEM_MODE);
        // Total value 10,000: NVDA 40% (stock breach), Technology 60% (sector breach).
        Database.insert(new List<Holding__c>{
            holding(main.Id, 'NVDA', 'Technology', 'Equity', 20, 100, 200, 0),
            holding(main.Id, 'MSFT', 'Technology', 'Equity', 10, 150, 200, 1),
            holding(main.Id, 'SCHD', 'Broad Market ETF', 'ETF', 100, 25, 20, 4),
            holding(main.Id, 'XOM', 'Energy', 'Equity', 10, 120, 100, 3)
        }, AccessLevel.SYSTEM_MODE);

        // Setup objects go in their own context to avoid mixed DML.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            User agent = new User(
                ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User'].Id,
                LastName = 'Portfolio Agent', Alias = 'pfagent', Email = 'portfolio.agent@example.com',
                Username = 'portfolio.agent.' + System.currentTimeMillis() + '@example.com',
                TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
            insert agent;
            insert new PermissionSetAssignment(AssigneeId = agent.Id,
                PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Portfolio_Copilot_Agent_Access'].Id);
        }
    }

    /** Runs actions with only the agent permission set, the same access the agent user gets. */
    private static User agentUser() {
        return [SELECT Id FROM User WHERE Alias = 'pfagent' LIMIT 1];
    }

    private static Holding__c holding(Id portfolioId, String ticker, String sector, String assetClass,
            Decimal shares, Decimal avgCost, Decimal price, Decimal yieldPct) {
        return new Holding__c(Portfolio__c = portfolioId, Ticker__c = ticker, Company_Name__c = ticker + ' Inc',
            Sector__c = sector, Asset_Class__c = assetClass, Shares__c = shares, Avg_Cost__c = avgCost,
            Current_Price__c = price, Dividend_Yield__c = yieldPct);
    }

    private static Map<String, Object> parse(PortfolioSummaryAction.Response r) {
        Assert.isTrue(r.isSuccess, 'Expected success but got: ' + r.errorMessage);
        return (Map<String, Object>) JSON.deserializeUntyped(r.resultJson);
    }

    private static Decimal dec(Object value) {
        return Decimal.valueOf(String.valueOf(value));
    }

    // ---------- Summary ----------

    @IsTest
    static void summaryComputesTotalsWeightsAndDividends() {
        System.runAs(agentUser()) {
            PortfolioSummaryAction.Request req = new PortfolioSummaryAction.Request();
            req.portfolioName = MAIN;
            Test.startTest();
            Map<String, Object> s = parse(PortfolioSummaryAction.getPortfolioSummary(new List<PortfolioSummaryAction.Request>{ req })[0]);
            Test.stopTest();

            Assert.areEqual(9000, dec(s.get('totalInvested')));
            Assert.areEqual(10000, dec(s.get('totalPortfolioValue')));
            Assert.areEqual(7200, dec(s.get('totalCostBasis')));
            Assert.areEqual(1800, dec(s.get('totalUnrealizedGain')));
            Assert.areEqual(25.00, dec(s.get('totalUnrealizedGainPct')));
            // MSFT 2000 * 1% + SCHD 2000 * 4% + XOM 1000 * 3% = 20 + 80 + 30
            Assert.areEqual(130, dec(s.get('totalAnnualDividend')));
            Assert.areEqual(1.44, dec(s.get('weightedYieldPct')));
            Assert.areEqual(10.00, dec(s.get('cashWeightPct')));

            Map<String, Map<String, Object>> holdings = new Map<String, Map<String, Object>>();
            for (Object o : (List<Object>) s.get('holdings')) {
                Map<String, Object> h = (Map<String, Object>) o;
                holdings.put((String) h.get('ticker'), h);
            }
            Assert.areEqual(40.00, dec(holdings.get('NVDA').get('weightPct')));
            Assert.areEqual(2000, dec(holdings.get('NVDA').get('unrealizedGain')));
            Assert.areEqual(100.00, dec(holdings.get('NVDA').get('unrealizedGainPct')));
            Assert.areEqual(-200, dec(holdings.get('XOM').get('unrealizedGain')));

            Map<String, Decimal> sectors = new Map<String, Decimal>();
            for (Object o : (List<Object>) s.get('sectorBreakdown')) {
                Map<String, Object> b = (Map<String, Object>) o;
                sectors.put((String) b.get('name'), dec(b.get('weightPct')));
            }
            Assert.areEqual(60.00, sectors.get('Technology'));
            Assert.areEqual(2, ((List<Object>) s.get('assetClassBreakdown')).size());
        }
    }

    @IsTest
    static void summaryDefaultsToMostRecentlyModifiedPortfolio() {
        System.runAs(agentUser()) {
            Portfolio__c main = [SELECT Id FROM Portfolio__c WHERE Name = :MAIN WITH SYSTEM_MODE];
            main.Cash_Balance__c = 1000;
            Database.update(main, AccessLevel.SYSTEM_MODE);
            Map<String, Object> s = parse(PortfolioSummaryAction.getPortfolioSummary(
                new List<PortfolioSummaryAction.Request>{ new PortfolioSummaryAction.Request() })[0]);
            Assert.isNotNull(s.get('portfolioName'));
        }
    }

    @IsTest
    static void summaryHandlesEmptyPortfolio() {
        System.runAs(agentUser()) {
            PortfolioSummaryAction.Request req = new PortfolioSummaryAction.Request();
            req.portfolioName = EMPTY;
            Map<String, Object> s = parse(PortfolioSummaryAction.getPortfolioSummary(new List<PortfolioSummaryAction.Request>{ req })[0]);
            Assert.areEqual(0, dec(s.get('totalInvested')));
            Assert.areEqual(500, dec(s.get('totalPortfolioValue')));
            Assert.areEqual(0, dec(s.get('weightedYieldPct')));
            Assert.areEqual(0, ((List<Object>) s.get('holdings')).size());
        }
    }

    @IsTest
    static void summaryReportsUnknownPortfolio() {
        System.runAs(agentUser()) {
            PortfolioSummaryAction.Request req = new PortfolioSummaryAction.Request();
            req.portfolioName = 'Does Not Exist';
            PortfolioSummaryAction.Response r = PortfolioSummaryAction.getPortfolioSummary(new List<PortfolioSummaryAction.Request>{ req })[0];
            Assert.isFalse(r.isSuccess);
            Assert.isTrue(r.errorMessage.contains('Does Not Exist'));
        }
    }

    // ---------- Concentration risk ----------

    @IsTest
    static void riskFlagsStockAndSectorBreaches() {
        System.runAs(agentUser()) {
            CheckConcentrationRiskAction.Request req = new CheckConcentrationRiskAction.Request();
            req.portfolioName = MAIN;
            Map<String, Object> r = parse(CheckConcentrationRiskAction.checkConcentrationRisk(new List<CheckConcentrationRiskAction.Request>{ req })[0]);

            Assert.isFalse((Boolean) r.get('isCompliant'));
            List<Object> stock = (List<Object>) r.get('stockBreaches');
            // NVDA 40% only; MSFT is exactly 20%, which is at (not over) the limit.
            Assert.areEqual(1, stock.size());
            Map<String, Object> nvda = (Map<String, Object>) stock[0];
            Assert.areEqual('NVDA', nvda.get('name'));
            Assert.areEqual(20.00, dec(nvda.get('excessPct')));
            Assert.areEqual(2000, dec(nvda.get('excessAmount')));

            Map<String, Object> tech = (Map<String, Object>) ((List<Object>) r.get('sectorBreaches'))[0];
            Assert.areEqual('Technology', tech.get('name'));
            Assert.areEqual(25.00, dec(tech.get('excessPct')));
            Assert.areEqual(2500, dec(tech.get('excessAmount')));
        }
    }

    @IsTest
    static void riskHonorsOverrides() {
        System.runAs(agentUser()) {
            CheckConcentrationRiskAction.Request req = new CheckConcentrationRiskAction.Request();
            req.portfolioName = MAIN;
            req.maxStockPctOverride = 50;
            req.maxSectorPctOverride = 70;
            Map<String, Object> r = parse(CheckConcentrationRiskAction.checkConcentrationRisk(new List<CheckConcentrationRiskAction.Request>{ req })[0]);
            Assert.isTrue((Boolean) r.get('isCompliant'));
            Assert.areEqual(50, dec(r.get('maxSingleStockPct')));
        }
    }

    @IsTest
    static void riskReportsUnknownPortfolio() {
        System.runAs(agentUser()) {
            CheckConcentrationRiskAction.Request req = new CheckConcentrationRiskAction.Request();
            req.portfolioName = 'Nope';
            Assert.isFalse(CheckConcentrationRiskAction.checkConcentrationRisk(new List<CheckConcentrationRiskAction.Request>{ req })[0].isSuccess);
        }
    }

    // ---------- Trade simulation ----------

    private static PortfolioSummaryAction.Response simulate(String sellTicker, String buyTicker, Decimal amount) {
        SimulateTradeAction.Request req = new SimulateTradeAction.Request();
        req.portfolioName = MAIN;
        req.sellTicker = sellTicker;
        req.buyTicker = buyTicker;
        req.dollarAmount = amount;
        return SimulateTradeAction.simulateTrade(new List<SimulateTradeAction.Request>{ req })[0];
    }

    @IsTest
    static void simulateSellToBuyFixesBreachWithoutDml() {
        System.runAs(agentUser()) {
            Test.startTest();
            Map<String, Object> r = parse(simulate('nvda', 'SCHD', 2000));
            Integer dmlUsed = Limits.getDmlStatements();
            Test.stopTest();

            Assert.areEqual(0, dmlUsed, 'Simulation must not perform DML');
            Assert.areEqual(20, [SELECT Shares__c FROM Holding__c WHERE Ticker__c = 'NVDA'].Shares__c);
            Assert.areEqual(true, r.get('isSimulation'));
            Assert.areEqual('Sell NVDA', r.get('fundingSource'));
            Assert.areEqual(10, dec(r.get('sharesSold')));
            Assert.areEqual(100, dec(r.get('sharesBought')));
            Assert.areEqual(130, dec(r.get('annualDividendBefore')));
            Assert.areEqual(210, dec(r.get('annualDividendAfter')));
            Assert.areEqual(80, dec(r.get('annualDividendDelta')));
            Assert.isFalse((Boolean) r.get('isCompliantBefore'));
            Assert.areEqual(SimulateTradeAction.DISCLAIMER, r.get('disclaimer'));

            for (Object o : (List<Object>) r.get('tickerWeights')) {
                Map<String, Object> w = (Map<String, Object>) o;
                if (w.get('name') == 'NVDA') {
                    Assert.areEqual(40.00, dec(w.get('beforePct')));
                    Assert.areEqual(20.00, dec(w.get('afterPct')));
                }
            }
        }
    }

    @IsTest
    static void simulateCashBuyAndFullSell() {
        System.runAs(agentUser()) {
            Map<String, Object> cashBuy = parse(simulate(null, 'XOM', 1000));
            Assert.areEqual('Cash', cashBuy.get('fundingSource'));
            Assert.areEqual(0, dec(cashBuy.get('cashAfter')));

            Map<String, Object> fullSell = parse(simulate('XOM', 'MSFT', 1000));
            for (Object o : (List<Object>) fullSell.get('tickerWeights')) {
                Map<String, Object> w = (Map<String, Object>) o;
                if (w.get('name') == 'XOM') {
                    Assert.areEqual(0, dec(w.get('afterPct')));
                }
            }
        }
    }

    @IsTest
    static void simulateBuysTickerHeldInAnotherPortfolio() {
        System.runAs(agentUser()) {
            Portfolio__c other = [SELECT Id FROM Portfolio__c WHERE Name = :EMPTY WITH SYSTEM_MODE];
            Database.insert(holding(other.Id, 'JNJ', 'Healthcare', 'Equity', 5, 150, 160, 3), AccessLevel.SYSTEM_MODE);
            Map<String, Object> r = parse(simulate(null, 'JNJ', 800));
            Assert.areEqual(5, dec(r.get('sharesBought')));
            Assert.areEqual(0, [SELECT COUNT() FROM Holding__c WHERE Ticker__c = 'JNJ' AND Portfolio__r.Name = :MAIN]);
        }
    }

    @IsTest
    static void simulateRejectsInvalidTrades() {
        System.runAs(agentUser()) {
            Assert.isTrue(simulate(null, 'SCHD', 5000).errorMessage.startsWith('Insufficient cash'));
            Assert.isTrue(simulate('XOM', 'SCHD', 5000).errorMessage.startsWith('Insufficient position value'));
            Assert.isTrue(simulate('AAPL', 'SCHD', 100).errorMessage.startsWith('Unknown ticker: AAPL'));
            Assert.isTrue(simulate(null, 'ZZZZ', 100).errorMessage.startsWith('Unknown ticker: ZZZZ'));
            Assert.isFalse(simulate(null, 'SCHD', 0).isSuccess);
            Assert.isFalse(simulate(null, ' ', 100).isSuccess);
            Assert.isFalse(simulate('SCHD', 'schd', 100).isSuccess);
        }
    }

    // ---------- Price refresh ----------

    private class FinnhubMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            Assert.isTrue(req.getEndpoint().startsWith(RefreshMarketPricesAction.FINNHUB_QUOTE_URL));
            HttpResponse res = new HttpResponse();
            if (req.getEndpoint().contains('symbol=XOM')) {
                res.setStatusCode(500);
                res.setBody('{}');
            } else if (req.getEndpoint().contains('symbol=SCHD')) {
                res.setStatusCode(200);
                res.setBody('{"c":0}');
            } else {
                res.setStatusCode(200);
                res.setBody('{"c":123.45,"d":1.2,"dp":0.98}');
            }
            return res;
        }
    }

    private static PortfolioSummaryAction.Response refresh(String portfolioName, String apiKey) {
        RefreshMarketPricesAction.Request req = new RefreshMarketPricesAction.Request();
        req.portfolioName = portfolioName;
        req.apiKey = apiKey;
        return RefreshMarketPricesAction.refreshMarketPrices(new List<RefreshMarketPricesAction.Request>{ req })[0];
    }

    @IsTest
    static void refreshWithFinnhubUpdatesPrices() {
        System.runAs(agentUser()) {
            Test.setMock(HttpCalloutMock.class, new FinnhubMock());
            Test.startTest();
            Map<String, Object> r = parse(refresh(MAIN, 'test-key'));
            Test.stopTest();

            Assert.areEqual('Finnhub', r.get('source'));
            Assert.areEqual(2, r.get('updatedCount'));
            Assert.areEqual(2, r.get('failedCount'));
            Holding__c nvda = [SELECT Current_Price__c, Last_Price_Sync__c FROM Holding__c WHERE Ticker__c = 'NVDA'];
            Assert.areEqual(123.45, nvda.Current_Price__c);
            Assert.isNotNull(nvda.Last_Price_Sync__c);
            Assert.areEqual(100, [SELECT Current_Price__c FROM Holding__c WHERE Ticker__c = 'XOM'].Current_Price__c);
        }
    }

    @IsTest
    static void refreshWithoutKeyRunsDeterministicMock() {
        System.runAs(agentUser()) {
            Map<String, Object> r = parse(refresh(MAIN, null));
            Assert.areEqual('Mock', r.get('source'));
            Assert.areEqual(4, r.get('updatedCount'));
            for (Object o : (List<Object>) r.get('prices')) {
                Decimal change = dec(((Map<String, Object>) o).get('changePct'));
                Assert.isTrue(change >= -2.00 && change <= 2.00, 'Mock tick out of range: ' + change);
            }
            Date d = Date.newInstance(2026, 1, 15);
            Assert.areEqual(RefreshMarketPricesAction.mockPrice('NVDA', 200, d), RefreshMarketPricesAction.mockPrice('NVDA', 200, d));
        }
    }

    @IsTest
    static void refreshReportsUnknownPortfolio() {
        System.runAs(agentUser()) {
            Assert.isFalse(refresh('Nope', null).isSuccess);
        }
    }

    // ---------- Dashboard controller ----------

    @IsTest
    static void dashboardReturnsKpisHoldingsSectorsAndFlags() {
        System.runAs(agentUser()) {
            Assert.isTrue(PortfolioDashboardController.getPortfolioNames().contains(MAIN));
            PortfolioDashboardController.DashboardData d = PortfolioDashboardController.getDashboard(MAIN);
            Assert.areEqual(10000, d.totalPortfolioValue);
            Assert.areEqual(130, d.totalAnnualDividend);
            Assert.isFalse(d.isCompliant);
            Assert.areEqual(4, d.holdings.size());
            Assert.areEqual(2, d.riskFlags.size());
            for (PortfolioDashboardController.HoldingRow h : d.holdings) {
                Assert.areEqual(h.ticker == 'NVDA', h.overLimit);
            }
            for (PortfolioDashboardController.SectorRow r : d.sectors) {
                Assert.areEqual(r.name == 'Technology', r.overLimit);
            }
        }
    }

    @IsTest
    static void dashboardRefreshUpdatesPrices() {
        System.runAs(agentUser()) {
            PortfolioDashboardController.DashboardData d = PortfolioDashboardController.refreshPrices(MAIN);
            Assert.isNotNull(d.lastPriceSync);
        }
    }

    @IsTest
    static void dashboardSurfacesErrors() {
        System.runAs(agentUser()) {
            try {
                PortfolioDashboardController.getDashboard('Nope');
                Assert.fail('Expected an AuraHandledException');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Nope'));
            }
            try {
                PortfolioDashboardController.refreshPrices('Nope');
                Assert.fail('Expected an AuraHandledException');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Nope'));
            }
        }
    }
}