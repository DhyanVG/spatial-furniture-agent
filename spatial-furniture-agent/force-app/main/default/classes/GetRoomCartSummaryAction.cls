/**
 * Agentforce action: itemizes a room's placed furniture, flags fit warnings and optionally checks the room out.
 */
public with sharing class GetRoomCartSummaryAction {
    public static final String STATUS_CHECKED_OUT = 'Checked Out';

    public class Request {
        @InvocableVariable(label='Room Id' description='Room_Design__c Id to summarize.' required=true)
        public String roomId;
        @InvocableVariable(label='Mark as Checked Out' description='Set to true only after the customer confirms checkout. Defaults to false.')
        public Boolean markAsCheckedOut;
    }

    public class Response {
        @InvocableVariable(label='Item Count' description='Number of items placed in the room.')
        public Integer itemCount;
        @InvocableVariable(label='Total Cost' description='Grand total of all placed items.')
        public Decimal totalCost;
        @InvocableVariable(label='Has Warnings' description='True when any placed item has a Tight or Collision fit.')
        public Boolean hasWarnings;
        @InvocableVariable(label='Collision Count' description='Number of placed items with a Collision fit.')
        public Integer collisionCount;
        @InvocableVariable(label='Tight Count' description='Number of placed items with a Tight fit.')
        public Integer tightCount;
        @InvocableVariable(label='Room Status' description='Room status after this call: Draft, Saved or Checked Out.')
        public String roomStatus;
        @InvocableVariable(label='Cart Summary Text' description='Itemized cart with fit warnings, subtotals and grand total.')
        public String cartSummaryText;
    }

    private class LineItem {
        String name;
        String sku;
        Integer quantity = 0;
        Decimal unitPrice;
        Decimal subtotal = 0;
    }

    @InvocableMethod(
        label='Get Room Cart Summary'
        description='Returns the itemized cart for a room with fit warnings and the grand total, and optionally marks the room as Checked Out.'
    )
    public static List<Response> execute(List<Request> requests) {
        Set<Id> roomIds = new Set<Id>();
        for (Request req : requests) {
            Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
            if (roomId != null) {
                roomIds.add(roomId);
            }
        }
        // Fit statuses can go stale as other items move, so re-evaluate before summarizing.
        Map<Id, RoomGeometryService.FitResult> fitByPlacement = roomIds.isEmpty()
            ? new Map<Id, RoomGeometryService.FitResult>()
            : RoomGeometryService.refreshRoomFitStatuses(roomIds);
        Map<Id, Decimal> totals = roomIds.isEmpty() ? new Map<Id, Decimal>() : RoomGeometryService.recalculateRoomTotals(roomIds);
        Map<Id, Room_Design__c> rooms = RoomGeometryService.queryRoomsWithPlacements(roomIds);

        List<Response> responses = new List<Response>();
        List<Room_Design__c> checkouts = new List<Room_Design__c>();
        for (Request req : requests) {
            Response res = new Response();
            res.itemCount = 0;
            res.totalCost = 0;
            res.hasWarnings = false;
            res.collisionCount = 0;
            res.tightCount = 0;
            responses.add(res);
            Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
            Room_Design__c room = roomId == null ? null : rooms.get(roomId);
            if (room == null) {
                res.cartSummaryText = 'Room ' + req.roomId + ' was not found or is not accessible.';
                continue;
            }

            Map<String, LineItem> lines = new Map<String, LineItem>();
            List<String> warnings = new List<String>();
            for (Room_Placement__c p : room.Room_Placements__r) {
                Furniture_Product__c prod = p.Furniture_Product__r;
                LineItem line = lines.get(prod.SKU__c);
                if (line == null) {
                    line = new LineItem();
                    line.name = prod.Name;
                    line.sku = prod.SKU__c;
                    line.unitPrice = prod.Price__c;
                    lines.put(prod.SKU__c, line);
                }
                line.quantity++;
                line.subtotal += prod.Price__c;
                res.itemCount++;

                RoomGeometryService.FitResult fit = fitByPlacement.get(p.Id);
                String status = fit == null ? p.Fit_Status__c : fit.fitStatus;
                if (status == RoomGeometryService.STATUS_COLLISION) {
                    res.collisionCount++;
                } else if (status == RoomGeometryService.STATUS_TIGHT) {
                    res.tightCount++;
                }
                if (status == RoomGeometryService.STATUS_COLLISION || status == RoomGeometryService.STATUS_TIGHT) {
                    String detail = fit == null ? '' : describeWarning(fit);
                    warnings.add(prod.Name + ' (' + prod.SKU__c + ', ' + p.Name + '): ' + status + detail);
                }
            }
            res.totalCost = totals.containsKey(room.Id) ? totals.get(room.Id) : 0;
            res.hasWarnings = !warnings.isEmpty();

            List<String> text = new List<String>();
            text.add(
                'Cart for "' + room.Name + '" (' + room.Room_Width_Ft__c + ' ft x ' + room.Room_Length_Ft__c + ' ft, ' +
                room.Ceiling_Height_Ft__c + ' ft ceiling): ' + res.itemCount + ' item(s).'
            );
            for (LineItem line : lines.values()) {
                text.add('- ' + line.name + ' (' + line.sku + ') x' + line.quantity + ' @ $' + line.unitPrice.setScale(2) + ' = $' + line.subtotal.setScale(2));
            }
            text.add('Grand total: $' + res.totalCost.setScale(2));
            if (res.hasWarnings) {
                text.add('Fit warnings (' + res.collisionCount + ' collision, ' + res.tightCount + ' tight):');
                for (String w : warnings) {
                    text.add('! ' + w);
                }
            } else if (res.itemCount > 0) {
                text.add('All items fit cleanly.');
            }

            res.roomStatus = room.Status__c;
            if (req.markAsCheckedOut == true) {
                if (res.itemCount == 0) {
                    text.add('Checkout skipped: the room has no items.');
                } else if (room.Status__c != STATUS_CHECKED_OUT) {
                    checkouts.add(new Room_Design__c(Id = room.Id, Status__c = STATUS_CHECKED_OUT));
                    res.roomStatus = STATUS_CHECKED_OUT;
                    text.add('Room status updated to Checked Out.');
                } else {
                    text.add('Room was already Checked Out.');
                }
            }
            res.cartSummaryText = String.join(text, '\n');
        }
        if (!checkouts.isEmpty()) {
            Database.update(checkouts, AccessLevel.USER_MODE);
        }
        return responses;
    }

    private static String describeWarning(RoomGeometryService.FitResult fit) {
        List<String> parts = new List<String>();
        if (!fit.collidesWith.isEmpty()) {
            parts.add('overlaps ' + String.join(fit.collidesWith, ', '));
        }
        if (fit.exceedsWalls) {
            parts.add('extends past a wall');
        }
        if (fit.exceedsCeiling) {
            parts.add('taller than the ceiling');
        }
        parts.add('minimum clearance ' + fit.minClearanceIn.setScale(1) + ' in vs ' + fit.walkwayBufferIn.setScale(1) + ' in buffer');
        return ' - ' + String.join(parts, '; ');
    }
}