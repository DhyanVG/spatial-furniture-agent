/**
 * Agentforce action: places a product in a saved room, records its fit status and recalculates the room total.
 */
public with sharing class PlaceFurnitureInRoomAction {
    public class Request {
        @InvocableVariable(label='Room Id' description='Room_Design__c Id to place the item in.' required=true)
        public String roomId;
        @InvocableVariable(label='Product SKU' description='SKU of the product to place, for example SOFA-APT-72. Provide this or Product Name.')
        public String productSku;
        @InvocableVariable(label='Product Name' description='Exact product name, used when the SKU is unknown or does not match.')
        public String productName;
        @InvocableVariable(label='Position X (ft)' description='Optional center X position in feet (0 = room center). Leave blank with Position Z to auto-place against the back wall or in the first open spot.')
        public Decimal posXFt;
        @InvocableVariable(label='Position Z (ft)' description='Optional center Z position in feet (0 = room center, negative = toward the back wall).')
        public Decimal posZFt;
        @InvocableVariable(label='Rotation (deg)' description='Rotation on the floor plane: 0, 90, 180 or 270. Defaults to 0.')
        public Decimal rotationDeg;
    }

    public class Response {
        @InvocableVariable(label='Placement Id' description='Id of the new Room_Placement__c record.')
        public String placementId;
        @InvocableVariable(label='Fit Status' description='Optimal, Tight or Collision for the placed item.')
        public String fitStatus;
        @InvocableVariable(label='Minimum Clearance (in)' description='Smallest clearance in inches from the placed item to a wall or other furniture.')
        public Decimal minClearanceIn;
        @InvocableVariable(label='Room Total Cost' description='Updated estimated total cost of all items in the room.')
        public Decimal roomTotalCost;
        @InvocableVariable(label='Message' description='Human-readable result including position, clearances and the room total.')
        public String message;
        @InvocableVariable(label='Scene Command JSON' description='PLACE_ITEM command for the room planner canvas.')
        public String sceneCommandJson;
    }

    @InvocableMethod(
        label='Place Furniture in Room'
        description='Places a furniture product in a saved room at a position and rotation (or auto-places it), records the fit status and returns the updated room total cost.'
    )
    public static List<Response> execute(List<Request> requests) {
        Set<Id> roomIds = new Set<Id>();
        Set<String> skus = new Set<String>();
        Set<String> names = new Set<String>();
        for (Request req : requests) {
            Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
            if (roomId != null) {
                roomIds.add(roomId);
            }
            if (String.isNotBlank(req.productSku)) {
                skus.add(req.productSku.trim());
            }
            if (String.isNotBlank(req.productName)) {
                names.add(req.productName.trim());
            }
        }
        Map<Id, Room_Design__c> rooms = RoomGeometryService.queryRoomsWithPlacements(roomIds);
        Map<String, Furniture_Product__c> products = RoomGeometryService.queryProductsByKey(skus, names);

        // Placements already in each room, including ones added earlier in this batch.
        Map<Id, List<Room_Placement__c>> placementsByRoom = new Map<Id, List<Room_Placement__c>>();
        for (Room_Design__c room : rooms.values()) {
            placementsByRoom.put(room.Id, new List<Room_Placement__c>(room.Room_Placements__r));
        }

        List<Response> responses = new List<Response>();
        List<Room_Placement__c> toInsert = new List<Room_Placement__c>();
        List<Integer> insertIndex = new List<Integer>();
        List<RoomGeometryService.FitResult> fits = new List<RoomGeometryService.FitResult>();
        for (Integer i = 0; i < requests.size(); i++) {
            Request req = requests[i];
            Response res = new Response();
            responses.add(res);
            try {
                Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
                Room_Design__c room = roomId == null ? null : rooms.get(roomId);
                if (room == null) {
                    throw new RoomGeometryService.GeometryException('Room ' + req.roomId + ' was not found or is not accessible. Save the room first.');
                }
                if (room.Status__c == 'Checked Out') {
                    throw new RoomGeometryService.GeometryException('Room "' + room.Name + '" is already checked out.');
                }
                Furniture_Product__c product = CheckRoomFitAction.resolveProduct(req.productSku, req.productName, products);
                if (product.In_Stock__c != true) {
                    throw new RoomGeometryService.GeometryException(product.Name + ' is out of stock.');
                }
                List<Room_Placement__c> existing = placementsByRoom.get(room.Id);
                RoomGeometryService.FitResult fit;
                if (req.posXFt == null && req.posZFt == null) {
                    Decimal rot = req.rotationDeg == null ? 0 : req.rotationDeg;
                    fit = RoomGeometryService.findBestPosition(room, product, rot, existing, true);
                } else {
                    fit = RoomGeometryService.evaluateFit(room, product, req.posXFt, req.posZFt, req.rotationDeg, existing);
                }
                Room_Placement__c placement = new Room_Placement__c(
                    Room_Design__c = room.Id,
                    Furniture_Product__c = product.Id,
                    Pos_X_Ft__c = RoomGeometryService.round2(fit.posXFt),
                    Pos_Z_Ft__c = RoomGeometryService.round2(fit.posZFt),
                    Rotation_Deg__c = fit.rotationDeg,
                    Fit_Status__c = fit.fitStatus
                );
                placement.Furniture_Product__r = product;
                existing.add(placement);
                toInsert.add(placement);
                insertIndex.add(i);
                fits.add(fit);
            } catch (Exception e) {
                res.message = 'Item not placed: ' + e.getMessage();
            }
        }

        if (!toInsert.isEmpty()) {
            List<Room_Placement__c> clean = new List<Room_Placement__c>();
            for (Room_Placement__c p : toInsert) {
                clean.add(
                    new Room_Placement__c(
                        Room_Design__c = p.Room_Design__c,
                        Furniture_Product__c = p.Furniture_Product__c,
                        Pos_X_Ft__c = p.Pos_X_Ft__c,
                        Pos_Z_Ft__c = p.Pos_Z_Ft__c,
                        Rotation_Deg__c = p.Rotation_Deg__c,
                        Fit_Status__c = p.Fit_Status__c
                    )
                );
            }
            Database.insert(clean, AccessLevel.USER_MODE);
            Set<Id> touchedRooms = new Set<Id>();
            for (Room_Placement__c p : clean) {
                touchedRooms.add(p.Room_Design__c);
            }
            Map<Id, Decimal> totals = RoomGeometryService.recalculateRoomTotals(touchedRooms);
            Map<Id, RoomGeometryService.FitResult> refreshed = RoomGeometryService.refreshRoomFitStatuses(touchedRooms);

            for (Integer k = 0; k < clean.size(); k++) {
                Room_Placement__c p = clean[k];
                Furniture_Product__c product = toInsert[k].Furniture_Product__r;
                RoomGeometryService.FitResult fit = refreshed.containsKey(p.Id) ? refreshed.get(p.Id) : fits[k];
                Room_Design__c room = rooms.get(p.Room_Design__c);
                Response res = responses[insertIndex[k]];
                res.placementId = p.Id;
                res.fitStatus = fit.fitStatus;
                res.minClearanceIn = fit.minClearanceIn;
                res.roomTotalCost = totals.get(p.Room_Design__c);
                res.message =
                    'Placed ' + product.Name + ' (' + product.SKU__c + ') in "' + room.Name + '" (' +
                    room.Room_Width_Ft__c + ' ft x ' + room.Room_Length_Ft__c + ' ft).\n' + fit.detailedReport +
                    '\nRoom total is now $' + res.roomTotalCost.setScale(2) + '.';
                res.sceneCommandJson = JSON.serialize(
                    new Map<String, Object>{
                        'type' => 'PLACE_ITEM',
                        'placementId' => p.Id,
                        'sku' => product.SKU__c,
                        'x' => p.Pos_X_Ft__c,
                        'z' => p.Pos_Z_Ft__c,
                        'rotationDeg' => p.Rotation_Deg__c,
                        'fitStatus' => fit.fitStatus
                    }
                );
            }
        }
        return responses;
    }
}