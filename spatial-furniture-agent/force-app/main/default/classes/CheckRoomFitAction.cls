/**
 * Agentforce action: deterministically checks whether a product fits in a room, with exact clearances.
 */
public with sharing class CheckRoomFitAction {
    public class Request {
        @InvocableVariable(label='Room Id' description='Room_Design__c Id. Optional when raw room dimensions are provided. When set, already placed furniture is considered.')
        public String roomId;
        @InvocableVariable(label='Room Width (ft)' description='Room width in feet. Used when no Room Id is provided.')
        public Decimal roomWidthFt;
        @InvocableVariable(label='Room Length (ft)' description='Room length in feet. Used when no Room Id is provided.')
        public Decimal roomLengthFt;
        @InvocableVariable(label='Ceiling Height (ft)' description='Ceiling height in feet. Used when no Room Id is provided. Defaults to 9.')
        public Decimal ceilingHeightFt;
        @InvocableVariable(label='Product SKU' description='SKU of the product to check, for example SOFA-MOD-86.')
        public String productSku;
        @InvocableVariable(label='Product Name' description='Exact product name, used when no SKU is provided.')
        public String productName;
        @InvocableVariable(label='Position X (ft)' description='Center X position in feet (0 = room center). Leave blank with Position Z to search for the best spot.')
        public Decimal posXFt;
        @InvocableVariable(label='Position Z (ft)' description='Center Z position in feet (0 = room center, negative = toward the back wall).')
        public Decimal posZFt;
        @InvocableVariable(label='Rotation (deg)' description='Rotation on the floor plane: 0, 90, 180 or 270. Defaults to 0 when a position is given; when no position is given and rotation is blank, 0 and 90 are both tried.')
        public Decimal rotationDeg;
    }

    public class Response {
        @InvocableVariable(label='Fits' description='True when the product fits without wall, ceiling or furniture collisions.')
        public Boolean fits;
        @InvocableVariable(label='Fit Status' description='Optimal, Tight or Collision.')
        public String fitStatus;
        @InvocableVariable(label='Effective Width (ft)' description='Footprint width in feet after rotation.')
        public Decimal effectiveWidthFt;
        @InvocableVariable(label='Effective Depth (ft)' description='Footprint depth in feet after rotation.')
        public Decimal effectiveDepthFt;
        @InvocableVariable(label='Minimum Clearance (in)' description='Smallest clearance in inches to any wall or other furniture. Negative means overlap.')
        public Decimal minClearanceIn;
        @InvocableVariable(label='Walkway Buffer (in)' description='Walkway buffer in inches used for the Tight threshold.')
        public Decimal walkwayBufferIn;
        @InvocableVariable(label='Evaluated Position X (ft)' description='Center X position that was evaluated.')
        public Decimal posXFt;
        @InvocableVariable(label='Evaluated Position Z (ft)' description='Center Z position that was evaluated.')
        public Decimal posZFt;
        @InvocableVariable(label='Evaluated Rotation (deg)' description='Rotation that was evaluated.')
        public Decimal rotationDeg;
        @InvocableVariable(label='Product SKU' description='SKU of the product that was evaluated.')
        public String productSku;
        @InvocableVariable(label='Product Category' description='Category of the product that was evaluated.')
        public String productCategory;
        @InvocableVariable(label='Detailed Report' description='Human-readable clearance breakdown for every wall, the ceiling and the nearest furniture.')
        public String detailedReport;
        @InvocableVariable(label='Scene Command JSON' description='PREVIEW_ITEM command for the room planner canvas.')
        public String sceneCommandJson;
    }

    @InvocableMethod(
        label='Check Room Fit'
        description='Deterministically checks whether a furniture product fits in a room at a position and rotation and returns the fit status with exact inch clearances.'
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

        List<Response> responses = new List<Response>();
        for (Request req : requests) {
            Response res = new Response();
            res.fits = false;
            try {
                Room_Design__c room = resolveRoom(req, rooms);
                Furniture_Product__c product = resolveProduct(req.productSku, req.productName, products);
                List<Room_Placement__c> existing = room.Id == null ? new List<Room_Placement__c>() : room.Room_Placements__r;

                RoomGeometryService.FitResult fit;
                if (req.posXFt == null && req.posZFt == null) {
                    fit = RoomGeometryService.findBestPosition(room, product, req.rotationDeg, existing, false);
                } else {
                    fit = RoomGeometryService.evaluateFit(room, product, req.posXFt, req.posZFt, req.rotationDeg, existing);
                }
                res.fits = fit.fits;
                res.fitStatus = fit.fitStatus;
                res.effectiveWidthFt = fit.effectiveWidthFt;
                res.effectiveDepthFt = fit.effectiveDepthFt;
                res.minClearanceIn = fit.minClearanceIn;
                res.walkwayBufferIn = fit.walkwayBufferIn;
                res.posXFt = fit.posXFt;
                res.posZFt = fit.posZFt;
                res.rotationDeg = fit.rotationDeg;
                res.productSku = product.SKU__c;
                res.productCategory = product.Category__c;
                res.detailedReport =
                    'Room: ' + room.Room_Width_Ft__c + ' ft x ' + room.Room_Length_Ft__c + ' ft, ' +
                    (room.Ceiling_Height_Ft__c == null ? RoomGeometryService.DEFAULT_CEILING_FT : room.Ceiling_Height_Ft__c) +
                    ' ft ceiling.\n' + fit.detailedReport;
                res.sceneCommandJson = JSON.serialize(
                    new Map<String, Object>{
                        'type' => 'PREVIEW_ITEM',
                        'roomId' => room.Id,
                        'sku' => product.SKU__c,
                        'x' => fit.posXFt,
                        'z' => fit.posZFt,
                        'rotationDeg' => fit.rotationDeg,
                        'fitStatus' => fit.fitStatus
                    }
                );
            } catch (Exception e) {
                res.fitStatus = null;
                res.detailedReport = 'Fit check could not run: ' + e.getMessage();
            }
            responses.add(res);
        }
        return responses;
    }

    private static Room_Design__c resolveRoom(Request req, Map<Id, Room_Design__c> rooms) {
        Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
        if (roomId != null) {
            Room_Design__c room = rooms.get(roomId);
            if (room == null) {
                throw new RoomGeometryService.GeometryException('Room ' + req.roomId + ' was not found or is not accessible.');
            }
            return room;
        }
        Room_Design__c room = RoomGeometryService.transientRoom(req.roomWidthFt, req.roomLengthFt, req.ceilingHeightFt, null);
        RoomGeometryService.validateRoom(room);
        return room;
    }

    public static Furniture_Product__c resolveProduct(String sku, String name, Map<String, Furniture_Product__c> products) {
        Furniture_Product__c product;
        if (String.isNotBlank(sku)) {
            product = products.get(sku.trim().toLowerCase());
        }
        if (product == null && String.isNotBlank(name)) {
            product = products.get(name.trim().toLowerCase());
        }
        if (product == null) {
            throw new RoomGeometryService.GeometryException(
                'Product ' + (String.isNotBlank(sku) ? sku : name) + ' was not found. Provide a valid SKU or exact product name.'
            );
        }
        return product;
    }
}