/**
 * Apex controller for the roomPlanner3D Lightning Web Component. All fit math is delegated to RoomGeometryService.
 */
public with sharing class RoomPlannerController {
    public class PlacementState {
        @AuraEnabled public Id placementId;
        @AuraEnabled public String name;
        @AuraEnabled public Id productId;
        @AuraEnabled public String productName;
        @AuraEnabled public String sku;
        @AuraEnabled public String category;
        @AuraEnabled public String colorHex;
        @AuraEnabled public Decimal price;
        @AuraEnabled public Decimal widthIn;
        @AuraEnabled public Decimal depthIn;
        @AuraEnabled public Decimal heightIn;
        @AuraEnabled public Decimal posX;
        @AuraEnabled public Decimal posZ;
        @AuraEnabled public Decimal rotationDeg;
        @AuraEnabled public String fitStatus;
        @AuraEnabled public Decimal minClearanceIn;
        @AuraEnabled public Decimal nearestObstacleIn;
        @AuraEnabled public String nearestObstacleName;
        @AuraEnabled public Decimal clearanceLeftIn;
        @AuraEnabled public Decimal clearanceRightIn;
        @AuraEnabled public Decimal clearanceBackIn;
        @AuraEnabled public Decimal clearanceFrontIn;
        @AuraEnabled public String detailedReport;
    }

    public class RoomState {
        @AuraEnabled public Room_Design__c room;
        @AuraEnabled public List<PlacementState> placements = new List<PlacementState>();
        @AuraEnabled public Decimal totalCost = 0;
        @AuraEnabled public Integer collisionCount = 0;
        @AuraEnabled public Integer tightCount = 0;
        @AuraEnabled public Id lastPlacementId;
    }

    @AuraEnabled(cacheable=true)
    public static List<Furniture_Product__c> getCatalog() {
        return [
            SELECT Id, Name, SKU__c, Category__c, Style__c, Color__c, Primary_Color_Hex__c, Price__c,
                Width_In__c, Depth_In__c, Height_In__c, In_Stock__c, Model_URL__c, Description__c
            FROM Furniture_Product__c
            WHERE In_Stock__c = TRUE
            WITH USER_MODE
            ORDER BY Category__c, Price__c
            LIMIT 500
        ];
    }

    /** Returns the room and its placements. A null roomId loads the most recently modified room, or null if none exist. */
    @AuraEnabled
    public static RoomState getRoomState(Id roomId) {
        try {
            Id targetId = roomId;
            if (targetId == null) {
                List<Room_Design__c> recent = [
                    SELECT Id
                    FROM Room_Design__c
                    WITH USER_MODE
                    ORDER BY LastModifiedDate DESC
                    LIMIT 1
                ];
                if (recent.isEmpty()) {
                    return null;
                }
                targetId = recent[0].Id;
            }
            return buildState(targetId, RoomGeometryService.refreshRoomFitStatuses(new Set<Id>{ targetId }));
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    @AuraEnabled
    public static RoomState saveRoomDimensions(Id roomId, String name, Decimal widthFt, Decimal lengthFt, Decimal heightFt) {
        CreateOrUpdateRoomAction.Request req = new CreateOrUpdateRoomAction.Request();
        req.roomId = roomId;
        req.roomName = name;
        req.roomWidthFt = widthFt;
        req.roomLengthFt = lengthFt;
        req.ceilingHeightFt = heightFt;
        CreateOrUpdateRoomAction.Response res = CreateOrUpdateRoomAction.execute(new List<CreateOrUpdateRoomAction.Request>{ req })[0];
        if (res.success != true) {
            throw newAuraError(res.summary);
        }
        return getRoomState(res.roomId);
    }

    @AuraEnabled
    public static RoomState upsertPlacement(Id roomId, Id placementId, Id productId, Decimal posX, Decimal posZ, Decimal rotationDeg) {
        try {
            Room_Design__c room = RoomGeometryService.queryRoomsWithPlacements(new Set<Id>{ roomId }).get(roomId);
            if (room == null) {
                throw new RoomGeometryService.GeometryException('Room not found or not accessible.');
            }
            if (room.Status__c == GetRoomCartSummaryAction.STATUS_CHECKED_OUT) {
                throw new RoomGeometryService.GeometryException('This room is already checked out.');
            }
            List<Room_Placement__c> others = new List<Room_Placement__c>();
            Room_Placement__c current;
            for (Room_Placement__c p : room.Room_Placements__r) {
                if (p.Id == placementId) {
                    current = p;
                } else {
                    others.add(p);
                }
            }
            if (placementId != null && current == null) {
                throw new RoomGeometryService.GeometryException('Placement not found in this room.');
            }
            Id resolvedProductId = productId != null ? productId : current?.Furniture_Product__c;
            List<Furniture_Product__c> products = [
                SELECT Id, Name, SKU__c, Category__c, Price__c, Width_In__c, Depth_In__c, Height_In__c, In_Stock__c
                FROM Furniture_Product__c
                WHERE Id = :resolvedProductId
                WITH USER_MODE
            ];
            if (products.isEmpty()) {
                throw new RoomGeometryService.GeometryException('Product not found.');
            }
            Furniture_Product__c product = products[0];

            RoomGeometryService.FitResult fit;
            if (current == null && posX == null && posZ == null) {
                fit = RoomGeometryService.findBestPosition(room, product, rotationDeg == null ? 0 : rotationDeg, others, true);
            } else {
                fit = RoomGeometryService.evaluateFit(room, product, posX, posZ, rotationDeg, others);
            }
            Room_Placement__c record = new Room_Placement__c(
                Id = placementId,
                Pos_X_Ft__c = RoomGeometryService.round2(fit.posXFt),
                Pos_Z_Ft__c = RoomGeometryService.round2(fit.posZFt),
                Rotation_Deg__c = fit.rotationDeg,
                Fit_Status__c = fit.fitStatus
            );
            if (placementId == null) {
                record.Room_Design__c = roomId;
                record.Furniture_Product__c = product.Id;
                Database.insert(record, AccessLevel.USER_MODE);
            } else {
                Database.update(record, AccessLevel.USER_MODE);
            }
            RoomGeometryService.recalculateRoomTotal(roomId);
            RoomState state = buildState(roomId, RoomGeometryService.refreshRoomFitStatuses(new Set<Id>{ roomId }));
            state.lastPlacementId = record.Id;
            return state;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    @AuraEnabled
    public static RoomState deletePlacement(Id placementId) {
        try {
            List<Room_Placement__c> rows = [SELECT Id, Room_Design__c FROM Room_Placement__c WHERE Id = :placementId WITH USER_MODE];
            if (rows.isEmpty()) {
                throw new RoomGeometryService.GeometryException('Placement not found.');
            }
            Id roomId = rows[0].Room_Design__c;
            Database.delete(rows, AccessLevel.USER_MODE);
            RoomGeometryService.recalculateRoomTotal(roomId);
            return buildState(roomId, RoomGeometryService.refreshRoomFitStatuses(new Set<Id>{ roomId }));
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** Marks the room Checked Out via the same logic the agent uses, returning the cart summary text. */
    @AuraEnabled
    public static String checkoutRoom(Id roomId) {
        GetRoomCartSummaryAction.Request req = new GetRoomCartSummaryAction.Request();
        req.roomId = roomId;
        req.markAsCheckedOut = true;
        return GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ req })[0].cartSummaryText;
    }

    private static RoomState buildState(Id roomId, Map<Id, RoomGeometryService.FitResult> fits) {
        Room_Design__c room = RoomGeometryService.queryRoomsWithPlacements(new Set<Id>{ roomId }).get(roomId);
        if (room == null) {
            throw new RoomGeometryService.GeometryException('Room not found or not accessible.');
        }
        RoomState state = new RoomState();
        state.room = room;
        state.totalCost = room.Total_Estimated_Cost__c == null ? 0 : room.Total_Estimated_Cost__c;
        for (Room_Placement__c p : room.Room_Placements__r) {
            Furniture_Product__c prod = p.Furniture_Product__r;
            RoomGeometryService.FitResult fit = fits.get(p.Id);
            PlacementState ps = new PlacementState();
            ps.placementId = p.Id;
            ps.name = p.Name;
            ps.productId = prod.Id;
            ps.productName = prod.Name;
            ps.sku = prod.SKU__c;
            ps.category = prod.Category__c;
            ps.colorHex = prod.Primary_Color_Hex__c;
            ps.price = prod.Price__c;
            ps.widthIn = prod.Width_In__c;
            ps.depthIn = prod.Depth_In__c;
            ps.heightIn = prod.Height_In__c;
            ps.posX = p.Pos_X_Ft__c;
            ps.posZ = p.Pos_Z_Ft__c;
            ps.rotationDeg = p.Rotation_Deg__c;
            ps.fitStatus = fit == null ? p.Fit_Status__c : fit.fitStatus;
            if (fit != null) {
                ps.minClearanceIn = fit.minClearanceIn;
                ps.nearestObstacleIn = fit.nearestObstacleIn;
                ps.nearestObstacleName = fit.nearestObstacleName;
                ps.clearanceLeftIn = fit.clearanceLeftIn;
                ps.clearanceRightIn = fit.clearanceRightIn;
                ps.clearanceBackIn = fit.clearanceBackIn;
                ps.clearanceFrontIn = fit.clearanceFrontIn;
                ps.detailedReport = fit.detailedReport;
            }
            if (ps.fitStatus == RoomGeometryService.STATUS_COLLISION) {
                state.collisionCount++;
            } else if (ps.fitStatus == RoomGeometryService.STATUS_TIGHT) {
                state.tightCount++;
            }
            state.placements.add(ps);
        }
        return state;
    }

    private static AuraHandledException auraError(Exception e) {
        if (e instanceof AuraHandledException) {
            return (AuraHandledException) e;
        }
        return newAuraError(e.getMessage());
    }

    private static AuraHandledException newAuraError(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}