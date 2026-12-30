/**
 * Get Portfolio Summary: deterministic valuation, P&L, weights, dividends and
 * sector / asset class breakdowns. Also hosts the shared portfolio math used by
 * CheckConcentrationRiskAction and SimulateTradeAction so every action computes
 * figures the same way.
 */
public with sharing class PortfolioSummaryAction {

    public class PortfolioException extends Exception {}

    public class Request {
        @InvocableVariable(label='Portfolio Name' description='Name of the portfolio. Leave blank to use the most recently modified portfolio.')
        public String portfolioName;
    }

    public class Response {
        @InvocableVariable(label='Is Success' description='True when the summary was computed.')
        public Boolean isSuccess;
        @InvocableVariable(label='Result JSON' description='Portfolio totals, per-holding figures, and sector and asset class breakdowns as JSON.')
        public String resultJson;
        @InvocableVariable(label='Error Message' description='Reason the summary could not be computed.')
        public String errorMessage;
    }

    /** In-memory position. Simulations mutate these without touching Holding__c. */
    public class Position {
        public String ticker;
        public String companyName;
        public String assetClass;
        public String sector;
        public Decimal shares;
        public Decimal avgCost;
        public Decimal currentPrice;
        public Decimal dividendYieldPct;

        public Decimal marketValue() { return shares * currentPrice; }
        public Decimal costBasis() { return shares * avgCost; }
        public Decimal annualDividend() { return marketValue() * dividendYieldPct / 100; }
    }

    public class HoldingSummary {
        public String ticker;
        public String companyName;
        public String assetClass;
        public String sector;
        public Decimal shares;
        public Decimal avgCost;
        public Decimal currentPrice;
        public Decimal marketValue;
        public Decimal costBasis;
        public Decimal unrealizedGain;
        public Decimal unrealizedGainPct;
        public Decimal weightPct;
        public Decimal dividendYieldPct;
        public Decimal annualDividend;
    }

    public class Breakdown {
        public String name;
        public Decimal marketValue;
        public Decimal weightPct;
    }

    public class Summary {
        public String portfolioName;
        public String riskProfile;
        public Decimal maxSingleStockPct;
        public Decimal maxSectorPct;
        public Decimal cashBalance;
        public Decimal cashWeightPct;
        public Integer holdingCount;
        public Decimal totalInvested;
        public Decimal totalCostBasis;
        public Decimal totalPortfolioValue;
        public Decimal totalUnrealizedGain;
        public Decimal totalUnrealizedGainPct;
        public Decimal totalAnnualDividend;
        public Decimal weightedYieldPct;
        public List<HoldingSummary> holdings = new List<HoldingSummary>();
        public List<Breakdown> sectorBreakdown = new List<Breakdown>();
        public List<Breakdown> assetClassBreakdown = new List<Breakdown>();
    }

    @InvocableMethod(label='Get Portfolio Summary' description='Returns market value, cost basis, unrealized P&L, weights, annual dividends, weighted yield, and sector and asset class breakdowns for a portfolio.')
    public static List<Response> getPortfolioSummary(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            try {
                Portfolio__c portfolio = loadPortfolio(req.portfolioName);
                responses.add(success(JSON.serialize(summarize(portfolio, toPositions(portfolio.Holdings__r), portfolio.Cash_Balance__c))));
            } catch (Exception e) {
                responses.add(failure(e.getMessage()));
            }
        }
        return responses;
    }

    // ---------- Shared portfolio engine ----------

    public static Portfolio__c loadPortfolio(String portfolioName) {
        List<Portfolio__c> found;
        if (String.isBlank(portfolioName)) {
            found = [
                SELECT Id, Name, Risk_Profile__c, Cash_Balance__c, Max_Single_Stock_Pct__c, Max_Sector_Pct__c,
                    (SELECT Id, Ticker__c, Company_Name__c, Asset_Class__c, Sector__c, Shares__c, Avg_Cost__c,
                        Current_Price__c, Dividend_Yield__c, Last_Price_Sync__c
                     FROM Holdings__r ORDER BY Ticker__c)
                FROM Portfolio__c
                WITH USER_MODE
                ORDER BY LastModifiedDate DESC
                LIMIT 1
            ];
        } else {
            String name = portfolioName.trim();
            found = [
                SELECT Id, Name, Risk_Profile__c, Cash_Balance__c, Max_Single_Stock_Pct__c, Max_Sector_Pct__c,
                    (SELECT Id, Ticker__c, Company_Name__c, Asset_Class__c, Sector__c, Shares__c, Avg_Cost__c,
                        Current_Price__c, Dividend_Yield__c, Last_Price_Sync__c
                     FROM Holdings__r ORDER BY Ticker__c)
                FROM Portfolio__c
                WHERE Name = :name
                WITH USER_MODE
                ORDER BY LastModifiedDate DESC
                LIMIT 1
            ];
        }
        if (found.isEmpty()) {
            throw new PortfolioException(String.isBlank(portfolioName)
                ? 'No portfolios were found.'
                : 'No portfolio named "' + portfolioName.trim() + '" was found.');
        }
        return found[0];
    }

    public static List<Position> toPositions(List<Holding__c> holdings) {
        List<Position> positions = new List<Position>();
        if (holdings == null) {
            return positions;
        }
        for (Holding__c h : holdings) {
            Position p = new Position();
            p.ticker = normalizeTicker(h.Ticker__c);
            p.companyName = h.Company_Name__c;
            p.assetClass = h.Asset_Class__c;
            p.sector = h.Sector__c;
            p.shares = nz(h.Shares__c);
            p.avgCost = nz(h.Avg_Cost__c);
            p.currentPrice = nz(h.Current_Price__c);
            p.dividendYieldPct = nz(h.Dividend_Yield__c);
            positions.add(p);
        }
        return positions;
    }

    public static Summary summarize(Portfolio__c portfolio, List<Position> positions, Decimal cashBalance) {
        Decimal cash = nz(cashBalance);
        Decimal invested = 0;
        Decimal cost = 0;
        Decimal dividends = 0;
        Map<String, Decimal> bySector = new Map<String, Decimal>();
        Map<String, Decimal> byAssetClass = new Map<String, Decimal>();
        for (Position p : positions) {
            invested += p.marketValue();
            cost += p.costBasis();
            dividends += p.annualDividend();
            addTo(bySector, label(p.sector), p.marketValue());
            addTo(byAssetClass, label(p.assetClass), p.marketValue());
        }
        Decimal total = invested + cash;

        Summary s = new Summary();
        s.portfolioName = portfolio.Name;
        s.riskProfile = portfolio.Risk_Profile__c;
        s.maxSingleStockPct = portfolio.Max_Single_Stock_Pct__c;
        s.maxSectorPct = portfolio.Max_Sector_Pct__c;
        s.cashBalance = money(cash);
        s.cashWeightPct = pct(cash, total);
        s.holdingCount = positions.size();
        s.totalInvested = money(invested);
        s.totalCostBasis = money(cost);
        s.totalPortfolioValue = money(total);
        s.totalUnrealizedGain = money(invested - cost);
        s.totalUnrealizedGainPct = pct(invested - cost, cost);
        s.totalAnnualDividend = money(dividends);
        s.weightedYieldPct = pct(dividends, invested);

        for (Position p : positions) {
            HoldingSummary h = new HoldingSummary();
            h.ticker = p.ticker;
            h.companyName = p.companyName;
            h.assetClass = p.assetClass;
            h.sector = p.sector;
            h.shares = p.shares.setScale(4, RoundingMode.HALF_UP);
            h.avgCost = money(p.avgCost);
            h.currentPrice = money(p.currentPrice);
            h.marketValue = money(p.marketValue());
            h.costBasis = money(p.costBasis());
            h.unrealizedGain = money(p.marketValue() - p.costBasis());
            h.unrealizedGainPct = pct(p.marketValue() - p.costBasis(), p.costBasis());
            h.weightPct = pct(p.marketValue(), total);
            h.dividendYieldPct = p.dividendYieldPct.setScale(2, RoundingMode.HALF_UP);
            h.annualDividend = money(p.annualDividend());
            s.holdings.add(h);
        }
        s.sectorBreakdown = toBreakdown(bySector, total);
        s.assetClassBreakdown = toBreakdown(byAssetClass, total);
        return s;
    }

    public static String normalizeTicker(String ticker) {
        return ticker == null ? null : ticker.trim().toUpperCase();
    }

    public static Decimal money(Decimal value) {
        return nz(value).setScale(2, RoundingMode.HALF_UP);
    }

    /** part / whole as a percentage, 0 when whole is 0. */
    public static Decimal pct(Decimal part, Decimal whole) {
        if (whole == null || whole == 0) {
            return 0.00;
        }
        return (nz(part) * 100 / whole).setScale(2, RoundingMode.HALF_UP);
    }

    public static Decimal nz(Decimal value) {
        return value == null ? 0 : value;
    }

    public static Response success(String resultJson) {
        Response r = new Response();
        r.isSuccess = true;
        r.resultJson = resultJson;
        return r;
    }

    public static Response failure(String message) {
        Response r = new Response();
        r.isSuccess = false;
        r.errorMessage = message;
        return r;
    }

    private static String label(String value) {
        return String.isBlank(value) ? 'Unclassified' : value;
    }

    private static void addTo(Map<String, Decimal> totals, String key, Decimal amount) {
        totals.put(key, nz(totals.get(key)) + amount);
    }

    private static List<Breakdown> toBreakdown(Map<String, Decimal> totals, Decimal portfolioTotal) {
        List<String> keys = new List<String>(totals.keySet());
        keys.sort();
        List<Breakdown> rows = new List<Breakdown>();
        for (String key : keys) {
            Breakdown b = new Breakdown();
            b.name = key;
            b.marketValue = money(totals.get(key));
            b.weightPct = pct(totals.get(key), portfolioTotal);
            rows.add(b);
        }
        return rows;
    }
}