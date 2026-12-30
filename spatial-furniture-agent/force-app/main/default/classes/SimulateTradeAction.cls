/**
 * Simulate Portfolio Trade: moves a dollar amount from cash or an existing
 * position into a buy ticker entirely in memory (zero DML) and returns a
 * before vs. after comparison of weights, dividends and risk compliance.
 */
public with sharing class SimulateTradeAction {

    public static final String DISCLAIMER = 'This is an educational simulation only and does not execute live orders.';

    public class Request {
        @InvocableVariable(label='Portfolio Name' description='Name of the portfolio. Leave blank to use the most recently modified portfolio.')
        public String portfolioName;
        @InvocableVariable(label='Sell Ticker' description='Ticker to sell to fund the buy. Leave blank to fund the buy from cash.')
        public String sellTicker;
        @InvocableVariable(label='Buy Ticker' description='Ticker to buy. Must already be held in this or another portfolio so its price and sector are known.' required=true)
        public String buyTicker;
        @InvocableVariable(label='Dollar Amount' description='Dollar amount to move into the buy ticker.' required=true)
        public Decimal dollarAmount;
    }

    public class WeightChange {
        public String name;
        public Decimal beforePct;
        public Decimal afterPct;
        public Decimal changePct;
    }

    public class SimulationResult {
        public Boolean isSimulation = true;
        public String portfolioName;
        public String fundingSource;
        public String sellTicker;
        public String buyTicker;
        public Decimal dollarAmount;
        public Decimal sharesSold;
        public Decimal sharesBought;
        public Decimal cashBefore;
        public Decimal cashAfter;
        public Decimal annualDividendBefore;
        public Decimal annualDividendAfter;
        public Decimal annualDividendDelta;
        public Decimal weightedYieldPctBefore;
        public Decimal weightedYieldPctAfter;
        public Boolean isCompliantBefore;
        public Boolean isCompliantAfter;
        public List<WeightChange> tickerWeights;
        public List<WeightChange> sectorWeights;
        public CheckConcentrationRiskAction.RiskResult riskBefore;
        public CheckConcentrationRiskAction.RiskResult riskAfter;
        public String disclaimer = SimulateTradeAction.DISCLAIMER;
    }

    @InvocableMethod(label='Simulate Portfolio Trade' description='Simulates moving a dollar amount from cash or a held ticker into a buy ticker without changing any records, and returns before vs. after weights, sector weights, dividend change and risk compliance.')
    public static List<PortfolioSummaryAction.Response> simulateTrade(List<Request> requests) {
        List<PortfolioSummaryAction.Response> responses = new List<PortfolioSummaryAction.Response>();
        for (Request req : requests) {
            try {
                responses.add(PortfolioSummaryAction.success(JSON.serialize(simulate(req))));
            } catch (Exception e) {
                responses.add(PortfolioSummaryAction.failure(e.getMessage()));
            }
        }
        return responses;
    }

    private static SimulationResult simulate(Request req) {
        String buyTicker = PortfolioSummaryAction.normalizeTicker(req.buyTicker);
        String sellTicker = String.isBlank(req.sellTicker) ? null : PortfolioSummaryAction.normalizeTicker(req.sellTicker);
        Decimal amount = req.dollarAmount;
        if (String.isBlank(buyTicker)) {
            throw new PortfolioSummaryAction.PortfolioException('A buy ticker is required.');
        }
        if (amount == null || amount <= 0) {
            throw new PortfolioSummaryAction.PortfolioException('The dollar amount must be greater than zero.');
        }
        if (buyTicker == sellTicker) {
            throw new PortfolioSummaryAction.PortfolioException('The buy and sell tickers must be different.');
        }

        Portfolio__c portfolio = PortfolioSummaryAction.loadPortfolio(req.portfolioName);
        Decimal maxStock = CheckConcentrationRiskAction.resolveLimit(null, portfolio.Max_Single_Stock_Pct__c, 20);
        Decimal maxSector = CheckConcentrationRiskAction.resolveLimit(null, portfolio.Max_Sector_Pct__c, 35);
        Decimal cash = PortfolioSummaryAction.nz(portfolio.Cash_Balance__c);

        PortfolioSummaryAction.Summary before = PortfolioSummaryAction.summarize(
            portfolio, PortfolioSummaryAction.toPositions(portfolio.Holdings__r), cash);

        // Independent copy: the "after" side is mutated, the records never are.
        List<PortfolioSummaryAction.Position> positions = PortfolioSummaryAction.toPositions(portfolio.Holdings__r);
        Map<String, PortfolioSummaryAction.Position> byTicker = new Map<String, PortfolioSummaryAction.Position>();
        for (PortfolioSummaryAction.Position p : positions) {
            byTicker.put(p.ticker, p);
        }

        SimulationResult result = new SimulationResult();
        result.portfolioName = portfolio.Name;
        result.buyTicker = buyTicker;
        result.sellTicker = sellTicker;
        result.dollarAmount = PortfolioSummaryAction.money(amount);
        result.sharesSold = 0;

        if (sellTicker == null) {
            if (cash < amount) {
                throw new PortfolioSummaryAction.PortfolioException('Insufficient cash: the trade needs $' + amount.setScale(2)
                    + ' but the cash balance is $' + cash.setScale(2) + '.');
            }
            result.fundingSource = 'Cash';
            cash -= amount;
        } else {
            PortfolioSummaryAction.Position sell = byTicker.get(sellTicker);
            if (sell == null) {
                throw new PortfolioSummaryAction.PortfolioException('Unknown ticker: ' + sellTicker + ' is not held in ' + portfolio.Name + '.');
            }
            if (sell.currentPrice <= 0) {
                throw new PortfolioSummaryAction.PortfolioException(sellTicker + ' has no current price to sell at.');
            }
            if (sell.marketValue() < amount) {
                throw new PortfolioSummaryAction.PortfolioException('Insufficient position value: ' + sellTicker + ' is worth $'
                    + sell.marketValue().setScale(2, RoundingMode.HALF_UP) + ' but the trade needs $' + amount.setScale(2) + '.');
            }
            result.fundingSource = 'Sell ' + sellTicker;
            Decimal sharesSold = amount / sell.currentPrice;
            sell.shares -= sharesSold;
            result.sharesSold = sharesSold.setScale(4, RoundingMode.HALF_UP);
            if (sell.shares.setScale(4, RoundingMode.HALF_UP) == 0) {
                for (Integer i = positions.size() - 1; i >= 0; i--) {
                    if (positions[i].ticker == sellTicker) {
                        positions.remove(i);
                    }
                }
                byTicker.remove(sellTicker);
            }
        }

        PortfolioSummaryAction.Position buy = byTicker.get(buyTicker);
        if (buy == null) {
            buy = referencePosition(buyTicker, portfolio.Name);
            positions.add(buy);
        }
        if (buy.currentPrice <= 0) {
            throw new PortfolioSummaryAction.PortfolioException(buyTicker + ' has no current price to buy at.');
        }
        Decimal sharesBought = amount / buy.currentPrice;
        Decimal newShares = buy.shares + sharesBought;
        buy.avgCost = (buy.costBasis() + amount) / newShares;
        buy.shares = newShares;
        result.sharesBought = sharesBought.setScale(4, RoundingMode.HALF_UP);

        PortfolioSummaryAction.Summary after = PortfolioSummaryAction.summarize(portfolio, positions, cash);
        result.riskBefore = CheckConcentrationRiskAction.evaluate(before, maxStock, maxSector);
        result.riskAfter = CheckConcentrationRiskAction.evaluate(after, maxStock, maxSector);
        result.isCompliantBefore = result.riskBefore.isCompliant;
        result.isCompliantAfter = result.riskAfter.isCompliant;
        result.cashBefore = before.cashBalance;
        result.cashAfter = after.cashBalance;
        result.annualDividendBefore = before.totalAnnualDividend;
        result.annualDividendAfter = after.totalAnnualDividend;
        result.annualDividendDelta = after.totalAnnualDividend - before.totalAnnualDividend;
        result.weightedYieldPctBefore = before.weightedYieldPct;
        result.weightedYieldPctAfter = after.weightedYieldPct;
        result.tickerWeights = compare(tickerWeights(before), tickerWeights(after));
        result.sectorWeights = compare(sectorWeights(before), sectorWeights(after));
        return result;
    }

    /** Price, sector and yield for a ticker not held here, taken from another portfolio's holding. */
    private static PortfolioSummaryAction.Position referencePosition(String ticker, String portfolioName) {
        List<Holding__c> matches = [
            SELECT Ticker__c, Company_Name__c, Asset_Class__c, Sector__c, Current_Price__c, Dividend_Yield__c,
                Shares__c, Avg_Cost__c
            FROM Holding__c
            WHERE Ticker__c = :ticker
            WITH USER_MODE
            ORDER BY Last_Price_Sync__c DESC NULLS LAST
            LIMIT 1
        ];
        if (matches.isEmpty()) {
            throw new PortfolioSummaryAction.PortfolioException('Unknown ticker: ' + ticker + ' is not held in ' + portfolioName
                + ' or any other portfolio, so there is no price or sector data to simulate with.');
        }
        PortfolioSummaryAction.Position p = PortfolioSummaryAction.toPositions(matches)[0];
        p.shares = 0;
        p.avgCost = 0;
        return p;
    }

    private static Map<String, Decimal> tickerWeights(PortfolioSummaryAction.Summary s) {
        Map<String, Decimal> weights = new Map<String, Decimal>();
        for (PortfolioSummaryAction.HoldingSummary h : s.holdings) {
            weights.put(h.ticker, h.weightPct);
        }
        return weights;
    }

    private static Map<String, Decimal> sectorWeights(PortfolioSummaryAction.Summary s) {
        Map<String, Decimal> weights = new Map<String, Decimal>();
        for (PortfolioSummaryAction.Breakdown b : s.sectorBreakdown) {
            weights.put(b.name, b.weightPct);
        }
        return weights;
    }

    private static List<WeightChange> compare(Map<String, Decimal> before, Map<String, Decimal> after) {
        Set<String> names = new Set<String>(before.keySet());
        names.addAll(after.keySet());
        List<String> sorted = new List<String>(names);
        sorted.sort();
        List<WeightChange> rows = new List<WeightChange>();
        for (String name : sorted) {
            WeightChange w = new WeightChange();
            w.name = name;
            w.beforePct = before.containsKey(name) ? before.get(name) : 0.00;
            w.afterPct = after.containsKey(name) ? after.get(name) : 0.00;
            w.changePct = w.afterPct - w.beforePct;
            rows.add(w);
        }
        return rows;
    }
}