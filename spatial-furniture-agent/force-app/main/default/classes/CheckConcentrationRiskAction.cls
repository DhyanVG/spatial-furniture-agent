/**
 * Check Portfolio Concentration Risk: compares each holding's weight against the
 * single-stock limit and each sector's combined weight against the sector limit.
 */
public with sharing class CheckConcentrationRiskAction {

    public class Request {
        @InvocableVariable(label='Portfolio Name' description='Name of the portfolio. Leave blank to use the most recently modified portfolio.')
        public String portfolioName;
        @InvocableVariable(label='Max Stock % Override' description='Optional single-stock limit in percent, for example 15. Leave blank to use the portfolio limit.')
        public Decimal maxStockPctOverride;
        @InvocableVariable(label='Max Sector % Override' description='Optional sector limit in percent, for example 30. Leave blank to use the portfolio limit.')
        public Decimal maxSectorPctOverride;
    }

    public class Breach {
        public String breachType;
        public String name;
        public Decimal weightPct;
        public Decimal limitPct;
        public Decimal excessPct;
        public Decimal excessAmount;
    }

    public class RiskResult {
        public String portfolioName;
        public Boolean isCompliant;
        public Decimal maxSingleStockPct;
        public Decimal maxSectorPct;
        public Decimal totalPortfolioValue;
        public Integer breachCount;
        public List<Breach> stockBreaches = new List<Breach>();
        public List<Breach> sectorBreaches = new List<Breach>();
    }

    @InvocableMethod(label='Check Portfolio Concentration Risk' description='Checks every holding and sector weight against the portfolio limits and returns compliance plus the exact excess percent and dollar amount for each breach.')
    public static List<PortfolioSummaryAction.Response> checkConcentrationRisk(List<Request> requests) {
        List<PortfolioSummaryAction.Response> responses = new List<PortfolioSummaryAction.Response>();
        for (Request req : requests) {
            try {
                Portfolio__c portfolio = PortfolioSummaryAction.loadPortfolio(req.portfolioName);
                PortfolioSummaryAction.Summary summary = PortfolioSummaryAction.summarize(
                    portfolio, PortfolioSummaryAction.toPositions(portfolio.Holdings__r), portfolio.Cash_Balance__c);
                RiskResult result = evaluate(summary,
                    resolveLimit(req.maxStockPctOverride, portfolio.Max_Single_Stock_Pct__c, 20),
                    resolveLimit(req.maxSectorPctOverride, portfolio.Max_Sector_Pct__c, 35));
                responses.add(PortfolioSummaryAction.success(JSON.serialize(result)));
            } catch (Exception e) {
                responses.add(PortfolioSummaryAction.failure(e.getMessage()));
            }
        }
        return responses;
    }

    public static RiskResult evaluate(PortfolioSummaryAction.Summary summary, Decimal maxStockPct, Decimal maxSectorPct) {
        RiskResult result = new RiskResult();
        result.portfolioName = summary.portfolioName;
        result.maxSingleStockPct = maxStockPct;
        result.maxSectorPct = maxSectorPct;
        result.totalPortfolioValue = summary.totalPortfolioValue;
        for (PortfolioSummaryAction.HoldingSummary h : summary.holdings) {
            if (h.weightPct > maxStockPct) {
                result.stockBreaches.add(breach('Stock', h.ticker, h.marketValue, h.weightPct, maxStockPct, summary.totalPortfolioValue));
            }
        }
        for (PortfolioSummaryAction.Breakdown b : summary.sectorBreakdown) {
            if (b.weightPct > maxSectorPct) {
                result.sectorBreaches.add(breach('Sector', b.name, b.marketValue, b.weightPct, maxSectorPct, summary.totalPortfolioValue));
            }
        }
        result.breachCount = result.stockBreaches.size() + result.sectorBreaches.size();
        result.isCompliant = result.breachCount == 0;
        return result;
    }

    public static Decimal resolveLimit(Decimal overridePct, Decimal portfolioPct, Decimal defaultPct) {
        if (overridePct != null && overridePct > 0) {
            return overridePct;
        }
        return portfolioPct != null ? portfolioPct : defaultPct;
    }

    private static Breach breach(String breachType, String name, Decimal marketValue, Decimal weightPct, Decimal limitPct, Decimal total) {
        Breach b = new Breach();
        b.breachType = breachType;
        b.name = name;
        b.weightPct = weightPct;
        b.limitPct = limitPct;
        b.excessPct = (weightPct - limitPct).setScale(2, RoundingMode.HALF_UP);
        // Dollars that would have to move out to sit exactly at the limit.
        b.excessAmount = PortfolioSummaryAction.money(marketValue - (total * limitPct / 100));
        return b;
    }
}