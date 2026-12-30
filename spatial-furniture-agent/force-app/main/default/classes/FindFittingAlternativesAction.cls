/**
 * Agentforce action: finds in-stock products that fit a room (Optimal or Tight), Optimal first then cheapest.
 */
public with sharing class FindFittingAlternativesAction {
    public static final Integer MAX_RESULTS = 10;

    public class Request {
        @InvocableVariable(label='Room Id' description='Room_Design__c Id. When set, the room dimensions and already placed furniture are used.')
        public String roomId;
        @InvocableVariable(label='Room Width (ft)' description='Room width in feet. Used when no Room Id is provided.')
        public Decimal roomWidthFt;
        @InvocableVariable(label='Room Length (ft)' description='Room length in feet. Used when no Room Id is provided.')
        public Decimal roomLengthFt;
        @InvocableVariable(label='Ceiling Height (ft)' description='Ceiling height in feet. Used when no Room Id is provided. Defaults to 9.')
        public Decimal ceilingHeightFt;
        @InvocableVariable(label='Category' description='Product category: Sofa, Sectional, Armchair, Coffee Table, TV Stand, Rug, Dining Table or Bookshelf.')
        public String category;
        @InvocableVariable(label='Max Price' description='Optional maximum price per item.')
        public Decimal maxPrice;
        @InvocableVariable(label='Style' description='Optional style: Modern, Mid-Century, Minimalist, Industrial or Scandinavian.')
        public String style;
        @InvocableVariable(label='Exclude SKU' description='Optional SKU to leave out, such as the item that did not fit.')
        public String excludeSku;
    }

    public class Response {
        @InvocableVariable(label='Matching Count' description='Number of in-stock products that fit.')
        public Integer matchingCount;
        @InvocableVariable(label='Alternatives Summary' description='Human-readable list of fitting products with price, dimensions, fit status and clearance.')
        public String alternativesSummary;
        @InvocableVariable(label='Alternatives JSON' description='JSON array of fitting products with SKU, price, dimensions, fit status, minimum clearance and suggested position.')
        public String alternativesJson;
    }

    public class Alternative implements Comparable {
        public String sku;
        public String name;
        public String category;
        public String style;
        public Decimal price;
        public Decimal widthIn;
        public Decimal depthIn;
        public Decimal heightIn;
        public String fitStatus;
        public Decimal minClearanceIn;
        public Decimal suggestedXFt;
        public Decimal suggestedZFt;
        public Decimal suggestedRotationDeg;

        public Integer compareTo(Object other) {
            Alternative o = (Alternative) other;
            Integer rankA = fitStatus == RoomGeometryService.STATUS_OPTIMAL ? 0 : 1;
            Integer rankB = o.fitStatus == RoomGeometryService.STATUS_OPTIMAL ? 0 : 1;
            if (rankA != rankB) {
                return rankA - rankB;
            }
            if (price != o.price) {
                return price < o.price ? -1 : 1;
            }
            return sku.compareTo(o.sku);
        }
    }

    @InvocableMethod(
        label='Find Fitting Alternatives'
        description='Finds in-stock furniture in a category, optionally filtered by style and max price, that fits the room with Optimal or Tight clearance. Optimal fits are listed first, then by price.'
    )
    public static List<Response> execute(List<Request> requests) {
        Set<Id> roomIds = new Set<Id>();
        Set<String> categories = new Set<String>();
        for (Request req : requests) {
            Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
            if (roomId != null) {
                roomIds.add(roomId);
            }
            if (String.isNotBlank(req.category)) {
                categories.add(req.category.trim());
            }
        }
        Map<Id, Room_Design__c> rooms = RoomGeometryService.queryRoomsWithPlacements(roomIds);
        List<Furniture_Product__c> catalog = [
            SELECT Id, Name, SKU__c, Category__c, Style__c, Price__c, Width_In__c, Depth_In__c, Height_In__c
            FROM Furniture_Product__c
            WHERE In_Stock__c = TRUE AND Category__c IN :categories
            WITH USER_MODE
            ORDER BY Price__c ASC
            LIMIT 2000
        ];

        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.matchingCount = 0;
            res.alternativesJson = '[]';
            try {
                if (String.isBlank(req.category)) {
                    throw new RoomGeometryService.GeometryException('A category is required.');
                }
                Room_Design__c room;
                Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
                if (roomId != null) {
                    room = rooms.get(roomId);
                    if (room == null) {
                        throw new RoomGeometryService.GeometryException('Room ' + req.roomId + ' was not found or is not accessible.');
                    }
                } else {
                    room = RoomGeometryService.transientRoom(req.roomWidthFt, req.roomLengthFt, req.ceilingHeightFt, null);
                }
                RoomGeometryService.validateRoom(room);
                List<Room_Placement__c> existing = room.Id == null ? new List<Room_Placement__c>() : room.Room_Placements__r;

                List<Alternative> matches = new List<Alternative>();
                for (Furniture_Product__c p : catalog) {
                    if (!p.Category__c.equalsIgnoreCase(req.category.trim())) {
                        continue;
                    }
                    if (req.maxPrice != null && p.Price__c > req.maxPrice) {
                        continue;
                    }
                    if (String.isNotBlank(req.style) && (p.Style__c == null || !p.Style__c.equalsIgnoreCase(req.style.trim()))) {
                        continue;
                    }
                    if (String.isNotBlank(req.excludeSku) && p.SKU__c.equalsIgnoreCase(req.excludeSku.trim())) {
                        continue;
                    }
                    RoomGeometryService.FitResult fit = RoomGeometryService.findBestPosition(room, p, null, existing, false);
                    if (!fit.fits) {
                        continue;
                    }
                    Alternative a = new Alternative();
                    a.sku = p.SKU__c;
                    a.name = p.Name;
                    a.category = p.Category__c;
                    a.style = p.Style__c;
                    a.price = p.Price__c;
                    a.widthIn = p.Width_In__c;
                    a.depthIn = p.Depth_In__c;
                    a.heightIn = p.Height_In__c;
                    a.fitStatus = fit.fitStatus;
                    a.minClearanceIn = fit.minClearanceIn;
                    a.suggestedXFt = fit.posXFt;
                    a.suggestedZFt = fit.posZFt;
                    a.suggestedRotationDeg = fit.rotationDeg;
                    matches.add(a);
                }
                matches.sort();
                res.matchingCount = matches.size();
                List<Alternative> top = new List<Alternative>();
                List<String> lines = new List<String>();
                for (Alternative a : matches) {
                    if (top.size() == MAX_RESULTS) {
                        break;
                    }
                    top.add(a);
                    lines.add(
                        (top.size()) + '. ' + a.name + ' (' + a.sku + ') - $' + a.price.setScale(2) + ', ' +
                        a.widthIn.stripTrailingZeros().toPlainString() + '" W x ' + a.depthIn.stripTrailingZeros().toPlainString() + '" D x ' +
                        a.heightIn.stripTrailingZeros().toPlainString() + '" H - ' + a.fitStatus + ', ' +
                        a.minClearanceIn.setScale(1) + ' in minimum clearance' +
                        (a.suggestedRotationDeg != 0 ? ' when rotated ' + a.suggestedRotationDeg.intValue() + ' deg' : '') + '.'
                    );
                }
                res.alternativesJson = JSON.serialize(top);
                res.alternativesSummary = matches.isEmpty()
                    ? 'No in-stock ' + req.category + ' items' + filterText(req) + ' fit this ' + room.Room_Width_Ft__c + ' ft x ' + room.Room_Length_Ft__c + ' ft room.'
                    : res.matchingCount + ' in-stock ' + req.category + ' item(s)' + filterText(req) + ' fit this ' +
                      room.Room_Width_Ft__c + ' ft x ' + room.Room_Length_Ft__c + ' ft room:\n' + String.join(lines, '\n');
            } catch (Exception e) {
                res.alternativesSummary = 'Alternatives search could not run: ' + e.getMessage();
            }
            responses.add(res);
        }
        return responses;
    }

    private static String filterText(Request req) {
        List<String> parts = new List<String>();
        if (String.isNotBlank(req.style)) {
            parts.add(req.style + ' style');
        }
        if (req.maxPrice != null) {
            parts.add('under $' + req.maxPrice.setScale(2));
        }
        return parts.isEmpty() ? '' : ' (' + String.join(parts, ', ') + ')';
    }
}