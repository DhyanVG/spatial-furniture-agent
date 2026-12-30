/**
 * Refresh Market Prices: updates Current_Price__c and Last_Price_Sync__c for each
 * holding. With an API key it calls Finnhub; without one it applies a
 * deterministic mock tick of up to +/-2% so the app works with no external key.
 */
public with sharing class RefreshMarketPricesAction {

    public static final String FINNHUB_QUOTE_URL = 'https://finnhub.io/api/v1/quote';
    private static final Integer MAX_CALLOUTS = 100;

    public class Request {
        @InvocableVariable(label='Portfolio Name' description='Name of the portfolio. Leave blank to use the most recently modified portfolio.')
        public String portfolioName;
        @InvocableVariable(label='API Key' description='Optional Finnhub API key. Leave blank to run a deterministic mock price update.')
        public String apiKey;
    }

    public class PriceUpdate {
        public String ticker;
        public Decimal oldPrice;
        public Decimal newPrice;
        public Decimal changePct;
        public Boolean updated;
        public String message;
    }

    public class RefreshResult {
        public String portfolioName;
        public String source;
        public Datetime syncedAt;
        public Integer updatedCount = 0;
        public Integer failedCount = 0;
        public List<PriceUpdate> prices = new List<PriceUpdate>();
    }

    @InvocableMethod(label='Refresh Market Prices' description='Refreshes current prices for every holding in a portfolio from Finnhub, or with a deterministic mock tick when no API key is given, and returns old and new prices.' callout=true)
    public static List<PortfolioSummaryAction.Response> refreshMarketPrices(List<Request> requests) {
        // All callouts happen before any DML so later requests in the batch can still call out.
        List<RefreshResult> results = new List<RefreshResult>();
        List<String> errors = new List<String>();
        List<Holding__c> toUpdate = new List<Holding__c>();
        Integer calloutsUsed = 0;
        for (Request req : requests) {
            try {
                Portfolio__c portfolio = PortfolioSummaryAction.loadPortfolio(req.portfolioName);
                Boolean live = String.isNotBlank(req.apiKey);
                RefreshResult result = new RefreshResult();
                result.portfolioName = portfolio.Name;
                result.source = live ? 'Finnhub' : 'Mock';
                result.syncedAt = Datetime.now();
                for (Holding__c h : portfolio.Holdings__r) {
                    PriceUpdate pu = new PriceUpdate();
                    pu.ticker = PortfolioSummaryAction.normalizeTicker(h.Ticker__c);
                    pu.oldPrice = PortfolioSummaryAction.money(h.Current_Price__c);
                    Decimal price;
                    if (!live) {
                        price = mockPrice(pu.ticker, pu.oldPrice, Date.today());
                    } else if (calloutsUsed >= MAX_CALLOUTS) {
                        pu.message = 'Skipped: callout limit reached.';
                    } else {
                        calloutsUsed++;
                        try {
                            price = fetchQuote(pu.ticker, req.apiKey.trim());
                        } catch (Exception e) {
                            pu.message = e.getMessage();
                        }
                    }
                    pu.updated = price != null && price > 0;
                    if (pu.updated) {
                        pu.newPrice = PortfolioSummaryAction.money(price);
                        pu.changePct = PortfolioSummaryAction.pct(pu.newPrice - pu.oldPrice, pu.oldPrice);
                        toUpdate.add(new Holding__c(Id = h.Id, Current_Price__c = pu.newPrice, Last_Price_Sync__c = result.syncedAt));
                        result.updatedCount++;
                    } else {
                        pu.newPrice = pu.oldPrice;
                        pu.changePct = 0.00;
                        if (pu.message == null) {
                            pu.message = 'No price returned for ' + pu.ticker + '.';
                        }
                        result.failedCount++;
                    }
                    result.prices.add(pu);
                }
                results.add(result);
                errors.add(null);
            } catch (Exception e) {
                results.add(null);
                errors.add(e.getMessage());
            }
        }

        String dmlError;
        if (!toUpdate.isEmpty()) {
            try {
                Database.update(toUpdate, true, AccessLevel.USER_MODE);
            } catch (Exception e) {
                dmlError = 'Prices could not be saved: ' + e.getMessage();
            }
        }

        List<PortfolioSummaryAction.Response> responses = new List<PortfolioSummaryAction.Response>();
        for (Integer i = 0; i < results.size(); i++) {
            if (errors[i] != null) {
                responses.add(PortfolioSummaryAction.failure(errors[i]));
            } else if (dmlError != null) {
                responses.add(PortfolioSummaryAction.failure(dmlError));
            } else {
                responses.add(PortfolioSummaryAction.success(JSON.serialize(results[i])));
            }
        }
        return responses;
    }

    /** Same ticker, price and day always yield the same tick, between -2.00% and +2.00%. */
    public static Decimal mockPrice(String ticker, Decimal price, Date asOf) {
        Integer seed = Math.abs((ticker + '|' + String.valueOf(asOf)).hashCode());
        Decimal tickPct = (Math.mod(seed, 401) - 200) / 100.0;
        return (price * (1 + tickPct / 100)).setScale(2, RoundingMode.HALF_UP);
    }

    private static Decimal fetchQuote(String ticker, String apiKey) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(FINNHUB_QUOTE_URL + '?symbol=' + EncodingUtil.urlEncode(ticker, 'UTF-8')
            + '&token=' + EncodingUtil.urlEncode(apiKey, 'UTF-8'));
        req.setMethod('GET');
        req.setTimeout(10000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new PortfolioSummaryAction.PortfolioException('Finnhub returned HTTP ' + res.getStatusCode() + ' for ' + ticker + '.');
        }
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Object current = body.get('c');
        return current == null ? null : Decimal.valueOf(String.valueOf(current));
    }
}