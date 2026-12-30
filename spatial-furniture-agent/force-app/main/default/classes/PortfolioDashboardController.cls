/**
 * Backs the portfolioDashboard LWC. Reuses the action engine so the dashboard
 * and the agent always report the same figures.
 */
public with sharing class PortfolioDashboardController {

    public class HoldingRow {
        @AuraEnabled public String ticker;
        @AuraEnabled public String companyName;
        @AuraEnabled public String assetClass;
        @AuraEnabled public String sector;
        @AuraEnabled public Decimal shares;
        @AuraEnabled public Decimal avgCost;
        @AuraEnabled public Decimal currentPrice;
        @AuraEnabled public Decimal marketValue;
        @AuraEnabled public Decimal unrealizedGain;
        @AuraEnabled public Decimal unrealizedGainPct;
        @AuraEnabled public Decimal weightPct;
        @AuraEnabled public Decimal dividendYieldPct;
        @AuraEnabled public Decimal annualDividend;
        @AuraEnabled public Boolean overLimit;
    }

    public class SectorRow {
        @AuraEnabled public String name;
        @AuraEnabled public Decimal marketValue;
        @AuraEnabled public Decimal weightPct;
        @AuraEnabled public Boolean overLimit;
    }

    public class RiskFlag {
        @AuraEnabled public String breachType;
        @AuraEnabled public String name;
        @AuraEnabled public Decimal weightPct;
        @AuraEnabled public Decimal limitPct;
        @AuraEnabled public Decimal excessPct;
        @AuraEnabled public Decimal excessAmount;
    }

    public class DashboardData {
        @AuraEnabled public String portfolioName;
        @AuraEnabled public String riskProfile;
        @AuraEnabled public Decimal totalPortfolioValue;
        @AuraEnabled public Decimal totalInvested;
        @AuraEnabled public Decimal cashBalance;
        @AuraEnabled public Decimal totalUnrealizedGain;
        @AuraEnabled public Decimal totalUnrealizedGainPct;
        @AuraEnabled public Decimal totalAnnualDividend;
        @AuraEnabled public Decimal weightedYieldPct;
        @AuraEnabled public Decimal maxSingleStockPct;
        @AuraEnabled public Decimal maxSectorPct;
        @AuraEnabled public Boolean isCompliant;
        @AuraEnabled public Datetime lastPriceSync;
        @AuraEnabled public List<HoldingRow> holdings = new List<HoldingRow>();
        @AuraEnabled public List<SectorRow> sectors = new List<SectorRow>();
        @AuraEnabled public List<RiskFlag> riskFlags = new List<RiskFlag>();
    }

    @AuraEnabled(cacheable=true)
    public static List<String> getPortfolioNames() {
        List<String> names = new List<String>();
        for (Portfolio__c p : [SELECT Name FROM Portfolio__c WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT 200]) {
            names.add(p.Name);
        }
        return names;
    }

    @AuraEnabled(cacheable=true)
    public static DashboardData getDashboard(String portfolioName) {
        try {
            return build(portfolioName);
        } catch (Exception e) {
            throw handled(e);
        }
    }

    /** Runs the same refresh as the agent action: Finnhub is not used here, so this is the mock tick. */
    @AuraEnabled
    public static DashboardData refreshPrices(String portfolioName) {
        RefreshMarketPricesAction.Request req = new RefreshMarketPricesAction.Request();
        req.portfolioName = portfolioName;
        PortfolioSummaryAction.Response res = RefreshMarketPricesAction.refreshMarketPrices(
            new List<RefreshMarketPricesAction.Request>{ req })[0];
        if (!res.isSuccess) {
            throw handled(new PortfolioSummaryAction.PortfolioException(res.errorMessage));
        }
        try {
            return build(portfolioName);
        } catch (Exception e) {
            throw handled(e);
        }
    }

    private static DashboardData build(String portfolioName) {
        Portfolio__c portfolio = PortfolioSummaryAction.loadPortfolio(portfolioName);
        PortfolioSummaryAction.Summary s = PortfolioSummaryAction.summarize(
            portfolio, PortfolioSummaryAction.toPositions(portfolio.Holdings__r), portfolio.Cash_Balance__c);
        Decimal maxStock = CheckConcentrationRiskAction.resolveLimit(null, portfolio.Max_Single_Stock_Pct__c, 20);
        Decimal maxSector = CheckConcentrationRiskAction.resolveLimit(null, portfolio.Max_Sector_Pct__c, 35);
        CheckConcentrationRiskAction.RiskResult risk = CheckConcentrationRiskAction.evaluate(s, maxStock, maxSector);

        DashboardData d = new DashboardData();
        d.portfolioName = s.portfolioName;
        d.riskProfile = s.riskProfile;
        d.totalPortfolioValue = s.totalPortfolioValue;
        d.totalInvested = s.totalInvested;
        d.cashBalance = s.cashBalance;
        d.totalUnrealizedGain = s.totalUnrealizedGain;
        d.totalUnrealizedGainPct = s.totalUnrealizedGainPct;
        d.totalAnnualDividend = s.totalAnnualDividend;
        d.weightedYieldPct = s.weightedYieldPct;
        d.maxSingleStockPct = maxStock;
        d.maxSectorPct = maxSector;
        d.isCompliant = risk.isCompliant;

        for (Holding__c h : portfolio.Holdings__r) {
            if (h.Last_Price_Sync__c != null && (d.lastPriceSync == null || h.Last_Price_Sync__c > d.lastPriceSync)) {
                d.lastPriceSync = h.Last_Price_Sync__c;
            }
        }
        for (PortfolioSummaryAction.HoldingSummary h : s.holdings) {
            HoldingRow row = new HoldingRow();
            row.ticker = h.ticker;
            row.companyName = h.companyName;
            row.assetClass = h.assetClass;
            row.sector = h.sector;
            row.shares = h.shares;
            row.avgCost = h.avgCost;
            row.currentPrice = h.currentPrice;
            row.marketValue = h.marketValue;
            row.unrealizedGain = h.unrealizedGain;
            row.unrealizedGainPct = h.unrealizedGainPct;
            row.weightPct = h.weightPct;
            row.dividendYieldPct = h.dividendYieldPct;
            row.annualDividend = h.annualDividend;
            row.overLimit = h.weightPct > maxStock;
            d.holdings.add(row);
        }
        for (PortfolioSummaryAction.Breakdown b : s.sectorBreakdown) {
            SectorRow row = new SectorRow();
            row.name = b.name;
            row.marketValue = b.marketValue;
            row.weightPct = b.weightPct;
            row.overLimit = b.weightPct > maxSector;
            d.sectors.add(row);
        }
        List<CheckConcentrationRiskAction.Breach> breaches = new List<CheckConcentrationRiskAction.Breach>(risk.stockBreaches);
        breaches.addAll(risk.sectorBreaches);
        for (CheckConcentrationRiskAction.Breach b : breaches) {
            RiskFlag f = new RiskFlag();
            f.breachType = b.breachType;
            f.name = b.name;
            f.weightPct = b.weightPct;
            f.limitPct = b.limitPct;
            f.excessPct = b.excessPct;
            f.excessAmount = b.excessAmount;
            d.riskFlags.add(f);
        }
        return d;
    }

    private static AuraHandledException handled(Exception e) {
        AuraHandledException ae = new AuraHandledException(e.getMessage());
        ae.setMessage(e.getMessage());
        return ae;
    }
}