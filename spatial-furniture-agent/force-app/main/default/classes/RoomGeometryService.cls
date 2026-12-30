/**
 * Deterministic spatial math for the Spatial Furniture Planner.
 *
 * Coordinate system (all positions in feet, origin at the room center):
 *   X axis: left wall at -width/2, right wall at +width/2
 *   Z axis: back wall at -length/2, front wall at +length/2
 * Rotations of 90 or 270 degrees swap the product's effective width and depth.
 * Rugs sit underneath other furniture, so they never collide with or obstruct other items.
 */
public with sharing class RoomGeometryService {
    public static final Decimal INCHES_PER_FOOT = 12;
    public static final Decimal DEFAULT_CEILING_FT = 9;
    public static final Decimal DEFAULT_BUFFER_IN = 30;
    public static final Decimal SCAN_STEP_FT = 0.5;

    public static final String STATUS_OPTIMAL = 'Optimal';
    public static final String STATUS_TIGHT = 'Tight';
    public static final String STATUS_COLLISION = 'Collision';
    public static final String CATEGORY_RUG = 'Rug';

    public class GeometryException extends Exception {
    }

    public class Footprint {
        public Decimal widthFt;
        public Decimal depthFt;
        public Decimal rotationDeg;
    }

    public class FitResult {
        public Boolean fits;
        public String fitStatus;
        public Decimal posXFt;
        public Decimal posZFt;
        public Decimal rotationDeg;
        public Decimal effectiveWidthFt;
        public Decimal effectiveDepthFt;
        public Decimal heightFt;
        public Decimal clearanceLeftIn;
        public Decimal clearanceRightIn;
        public Decimal clearanceBackIn;
        public Decimal clearanceFrontIn;
        public Decimal ceilingClearanceIn;
        public Decimal nearestObstacleIn;
        public String nearestObstacleName;
        public Decimal minClearanceIn;
        public Decimal walkwayBufferIn;
        public Boolean exceedsWalls;
        public Boolean exceedsCeiling;
        public List<String> collidesWith = new List<String>();
        public String detailedReport;
    }

    /** Normalizes a rotation to 0, 90, 180 or 270 (snapping to the nearest quarter turn). */
    public static Decimal normalizeRotation(Decimal rotationDeg) {
        if (rotationDeg == null) {
            return 0;
        }
        Decimal quarter = (rotationDeg / 90).round(System.RoundingMode.HALF_UP);
        Integer q = Math.mod(Math.mod(quarter.intValue(), 4) + 4, 4);
        return q * 90;
    }

    public static Footprint calculateEffectiveFootprint(Decimal widthIn, Decimal depthIn, Decimal rotationDeg) {
        if (widthIn == null || depthIn == null || widthIn <= 0 || depthIn <= 0) {
            throw new GeometryException('Product width and depth must be positive numbers of inches.');
        }
        Decimal rot = normalizeRotation(rotationDeg);
        Boolean swapped = rot == 90 || rot == 270;
        Footprint fp = new Footprint();
        fp.rotationDeg = rot;
        fp.widthFt = (swapped ? depthIn : widthIn) / INCHES_PER_FOOT;
        fp.depthFt = (swapped ? widthIn : depthIn) / INCHES_PER_FOOT;
        return fp;
    }

    /**
     * Evaluates whether a product fits at a position. existingPlacements must exclude the placement
     * being evaluated and must include Furniture_Product__r Name, SKU__c, Category__c, Width_In__c, Depth_In__c.
     */
    public static FitResult evaluateFit(
        Room_Design__c room,
        Furniture_Product__c product,
        Decimal posX,
        Decimal posZ,
        Decimal rotationDeg,
        List<Room_Placement__c> existingPlacements
    ) {
        FitResult result = computeFit(room, product, posX, posZ, rotationDeg, toObstacles(existingPlacements));
        result.detailedReport = buildReport(product, result);
        return result;
    }

    /**
     * Finds a deterministic position for a product. When preferBackWall is true (and the product is not a rug),
     * the item is first tried centered flush against the back wall; otherwise the first Optimal spot (then the
     * first Tight spot) is chosen scanning outward from the room center. A null rotation tries 0 then 90 degrees.
     */
    public static FitResult findBestPosition(
        Room_Design__c room,
        Furniture_Product__c product,
        Decimal rotationDeg,
        List<Room_Placement__c> existingPlacements,
        Boolean preferBackWall
    ) {
        List<Obstacle> obstacles = toObstacles(existingPlacements);
        List<Decimal> rotations = rotationDeg == null
            ? new List<Decimal>{ 0, 90 }
            : new List<Decimal>{ normalizeRotation(rotationDeg) };
        Decimal lengthFt = room.Room_Length_Ft__c;

        if (preferBackWall == true && product.Category__c != CATEGORY_RUG) {
            for (Decimal rot : rotations) {
                Footprint fp = calculateEffectiveFootprint(product.Width_In__c, product.Depth_In__c, rot);
                Decimal z = (-lengthFt / 2 + fp.depthFt / 2).setScale(2, System.RoundingMode.CEILING);
                FitResult r = computeFit(room, product, 0, z, rot, obstacles);
                if (r.fitStatus != STATUS_COLLISION) {
                    r.detailedReport = buildReport(product, r);
                    return r;
                }
            }
        }

        FitResult firstTight;
        FitResult fallback;
        for (Decimal rot : rotations) {
            Footprint fp = calculateEffectiveFootprint(product.Width_In__c, product.Depth_In__c, rot);
            List<Decimal> xs = scanOffsets(room.Room_Width_Ft__c, fp.widthFt);
            List<Decimal> zs = scanOffsets(lengthFt, fp.depthFt);
            if (xs.isEmpty() || zs.isEmpty()) {
                if (fallback == null) {
                    fallback = computeFit(room, product, 0, 0, rot, obstacles);
                }
                continue;
            }
            for (Decimal z : zs) {
                for (Decimal x : xs) {
                    FitResult r = computeFit(room, product, x, z, rot, obstacles);
                    if (r.fitStatus == STATUS_OPTIMAL) {
                        r.detailedReport = buildReport(product, r);
                        return r;
                    }
                    if (r.fitStatus == STATUS_TIGHT && firstTight == null) {
                        firstTight = r;
                    } else if (fallback == null) {
                        fallback = r;
                    }
                }
            }
        }
        FitResult best = firstTight != null ? firstTight : fallback;
        if (best == null) {
            best = computeFit(room, product, 0, 0, rotations[0], obstacles);
        }
        best.detailedReport = buildReport(product, best);
        return best;
    }

    public static Decimal recalculateRoomTotal(Id roomId) {
        return recalculateRoomTotals(new Set<Id>{ roomId }).get(roomId);
    }

    public static Map<Id, Decimal> recalculateRoomTotals(Set<Id> roomIds) {
        Map<Id, Decimal> totals = new Map<Id, Decimal>();
        for (Room_Design__c room : [SELECT Id FROM Room_Design__c WHERE Id IN :roomIds WITH USER_MODE]) {
            totals.put(room.Id, 0);
        }
        for (Room_Placement__c p : [
            SELECT Room_Design__c, Furniture_Product__r.Price__c
            FROM Room_Placement__c
            WHERE Room_Design__c IN :roomIds
            WITH USER_MODE
        ]) {
            Decimal price = p.Furniture_Product__r.Price__c == null ? 0 : p.Furniture_Product__r.Price__c;
            totals.put(p.Room_Design__c, totals.get(p.Room_Design__c) + price);
        }
        List<Room_Design__c> updates = new List<Room_Design__c>();
        for (Id roomId : totals.keySet()) {
            updates.add(new Room_Design__c(Id = roomId, Total_Estimated_Cost__c = totals.get(roomId)));
        }
        Database.update(updates, AccessLevel.USER_MODE);
        return totals;
    }

    /**
     * Re-evaluates every placement in the given rooms against all other placements and persists any
     * changed Fit_Status__c. Returns the fit result for each placement Id.
     */
    public static Map<Id, FitResult> refreshRoomFitStatuses(Set<Id> roomIds) {
        Map<Id, Room_Design__c> rooms = queryRoomsWithPlacements(roomIds);
        Map<Id, FitResult> results = new Map<Id, FitResult>();
        List<Room_Placement__c> changed = new List<Room_Placement__c>();
        for (Room_Design__c room : rooms.values()) {
            for (Room_Placement__c p : room.Room_Placements__r) {
                List<Room_Placement__c> others = new List<Room_Placement__c>();
                for (Room_Placement__c o : room.Room_Placements__r) {
                    if (o.Id != p.Id) {
                        others.add(o);
                    }
                }
                FitResult r = evaluateFit(room, p.Furniture_Product__r, p.Pos_X_Ft__c, p.Pos_Z_Ft__c, p.Rotation_Deg__c, others);
                results.put(p.Id, r);
                if (p.Fit_Status__c != r.fitStatus) {
                    changed.add(new Room_Placement__c(Id = p.Id, Fit_Status__c = r.fitStatus));
                }
            }
        }
        if (!changed.isEmpty()) {
            Database.update(changed, AccessLevel.USER_MODE);
        }
        return results;
    }

    public static Map<Id, Room_Design__c> queryRoomsWithPlacements(Set<Id> roomIds) {
        return new Map<Id, Room_Design__c>(
            [
                SELECT
                    Id,
                    Name,
                    Room_Width_Ft__c,
                    Room_Length_Ft__c,
                    Ceiling_Height_Ft__c,
                    Walkway_Buffer_In__c,
                    Total_Estimated_Cost__c,
                    Status__c,
                    (
                        SELECT
                            Id,
                            Name,
                            Room_Design__c,
                            Furniture_Product__c,
                            Pos_X_Ft__c,
                            Pos_Z_Ft__c,
                            Rotation_Deg__c,
                            Fit_Status__c,
                            Furniture_Product__r.Id,
                            Furniture_Product__r.Name,
                            Furniture_Product__r.SKU__c,
                            Furniture_Product__r.Category__c,
                            Furniture_Product__r.Style__c,
                            Furniture_Product__r.Color__c,
                            Furniture_Product__r.Primary_Color_Hex__c,
                            Furniture_Product__r.Price__c,
                            Furniture_Product__r.Width_In__c,
                            Furniture_Product__r.Depth_In__c,
                            Furniture_Product__r.Height_In__c,
                            Furniture_Product__r.In_Stock__c
                        FROM Room_Placements__r
                        ORDER BY CreatedDate, Name
                    )
                FROM Room_Design__c
                WHERE Id IN :roomIds
                WITH USER_MODE
            ]
        );
    }

    /** Looks up products by SKU (case-insensitive) or exact name. Keys in the returned map are lower-cased. */
    public static Map<String, Furniture_Product__c> queryProductsByKey(Set<String> skus, Set<String> names) {
        Map<String, Furniture_Product__c> byKey = new Map<String, Furniture_Product__c>();
        Set<String> skuSet = skus == null ? new Set<String>() : skus;
        Set<String> nameSet = names == null ? new Set<String>() : names;
        if (skuSet.isEmpty() && nameSet.isEmpty()) {
            return byKey;
        }
        for (Furniture_Product__c p : [
            SELECT Id, Name, SKU__c, Category__c, Style__c, Color__c, Primary_Color_Hex__c, Price__c,
                Width_In__c, Depth_In__c, Height_In__c, In_Stock__c
            FROM Furniture_Product__c
            WHERE SKU__c IN :skuSet OR Name IN :nameSet
            WITH USER_MODE
        ]) {
            byKey.put(p.SKU__c.toLowerCase(), p);
            byKey.put(p.Name.toLowerCase(), p);
        }
        return byKey;
    }

    /** Builds an unsaved room from raw dimensions, applying the standard defaults. */
    public static Room_Design__c transientRoom(Decimal widthFt, Decimal lengthFt, Decimal ceilingFt, Decimal bufferIn) {
        return new Room_Design__c(
            Name = 'Unsaved Room',
            Room_Width_Ft__c = widthFt,
            Room_Length_Ft__c = lengthFt,
            Ceiling_Height_Ft__c = ceilingFt == null ? DEFAULT_CEILING_FT : ceilingFt,
            Walkway_Buffer_In__c = bufferIn == null ? DEFAULT_BUFFER_IN : bufferIn
        );
    }

    public static void validateRoom(Room_Design__c room) {
        if (room == null || room.Room_Width_Ft__c == null || room.Room_Length_Ft__c == null) {
            throw new GeometryException('Room width and length in feet are required.');
        }
        if (room.Room_Width_Ft__c <= 0 || room.Room_Length_Ft__c <= 0) {
            throw new GeometryException('Room width and length must be greater than zero.');
        }
        if (room.Ceiling_Height_Ft__c != null && room.Ceiling_Height_Ft__c <= 0) {
            throw new GeometryException('Ceiling height must be greater than zero.');
        }
    }

    /** Parses a record Id, returning null for blank or malformed values. */
    public static Id toIdOrNull(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            return Id.valueOf(value.trim());
        } catch (Exception e) {
            return null;
        }
    }

    public static Decimal inchesToFeet(Decimal inches) {
        return inches == null ? null : inches / INCHES_PER_FOOT;
    }

    public static Decimal round2(Decimal value) {
        return value == null ? null : value.setScale(2, System.RoundingMode.HALF_UP);
    }

    // ---------------------------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------------------------

    private class Obstacle {
        String name;
        Decimal x;
        Decimal z;
        Decimal halfW;
        Decimal halfD;
    }

    private static List<Obstacle> toObstacles(List<Room_Placement__c> placements) {
        List<Obstacle> obstacles = new List<Obstacle>();
        if (placements == null) {
            return obstacles;
        }
        for (Room_Placement__c p : placements) {
            Furniture_Product__c prod = p.Furniture_Product__r;
            if (prod == null || prod.Category__c == CATEGORY_RUG) {
                continue;
            }
            Footprint fp = calculateEffectiveFootprint(prod.Width_In__c, prod.Depth_In__c, p.Rotation_Deg__c);
            Obstacle o = new Obstacle();
            o.name = prod.Name;
            o.x = p.Pos_X_Ft__c == null ? 0 : p.Pos_X_Ft__c;
            o.z = p.Pos_Z_Ft__c == null ? 0 : p.Pos_Z_Ft__c;
            o.halfW = fp.widthFt / 2;
            o.halfD = fp.depthFt / 2;
            obstacles.add(o);
        }
        return obstacles;
    }

    private static FitResult computeFit(
        Room_Design__c room,
        Furniture_Product__c product,
        Decimal posX,
        Decimal posZ,
        Decimal rotationDeg,
        List<Obstacle> obstacles
    ) {
        validateRoom(room);
        if (product == null) {
            throw new GeometryException('A furniture product is required to evaluate fit.');
        }
        Decimal x = posX == null ? 0 : posX;
        Decimal z = posZ == null ? 0 : posZ;
        Decimal ceilingFt = room.Ceiling_Height_Ft__c == null ? DEFAULT_CEILING_FT : room.Ceiling_Height_Ft__c;
        Decimal bufferIn = room.Walkway_Buffer_In__c == null ? DEFAULT_BUFFER_IN : room.Walkway_Buffer_In__c;
        Footprint fp = calculateEffectiveFootprint(product.Width_In__c, product.Depth_In__c, rotationDeg);
        Decimal halfW = fp.widthFt / 2;
        Decimal halfD = fp.depthFt / 2;
        Decimal halfRoomW = room.Room_Width_Ft__c / 2;
        Decimal halfRoomL = room.Room_Length_Ft__c / 2;

        FitResult r = new FitResult();
        r.posXFt = x;
        r.posZFt = z;
        r.rotationDeg = fp.rotationDeg;
        r.effectiveWidthFt = round2(fp.widthFt);
        r.effectiveDepthFt = round2(fp.depthFt);
        r.heightFt = product.Height_In__c == null ? 0 : round2(product.Height_In__c / INCHES_PER_FOOT);
        r.walkwayBufferIn = bufferIn;

        // Signed clearances: negative means the item pokes through the wall or ceiling.
        r.clearanceLeftIn = round2(((x - halfW) - (-halfRoomW)) * INCHES_PER_FOOT);
        r.clearanceRightIn = round2((halfRoomW - (x + halfW)) * INCHES_PER_FOOT);
        r.clearanceBackIn = round2(((z - halfD) - (-halfRoomL)) * INCHES_PER_FOOT);
        r.clearanceFrontIn = round2((halfRoomL - (z + halfD)) * INCHES_PER_FOOT);
        Decimal heightIn = product.Height_In__c == null ? 0 : product.Height_In__c;
        r.ceilingClearanceIn = round2(ceilingFt * INCHES_PER_FOOT - heightIn);

        r.exceedsWalls = r.clearanceLeftIn < 0 || r.clearanceRightIn < 0 || r.clearanceBackIn < 0 || r.clearanceFrontIn < 0;
        r.exceedsCeiling = r.ceilingClearanceIn < 0;

        Decimal minClear = Math.min(Math.min(r.clearanceLeftIn, r.clearanceRightIn), Math.min(r.clearanceBackIn, r.clearanceFrontIn));

        if (product.Category__c != CATEGORY_RUG && obstacles != null) {
            for (Obstacle o : obstacles) {
                Decimal gapX = (x - o.x).abs() - (halfW + o.halfW);
                Decimal gapZ = (z - o.z).abs() - (halfD + o.halfD);
                Decimal distIn;
                if (gapX < 0 && gapZ < 0) {
                    r.collidesWith.add(o.name);
                    distIn = round2(Math.max(gapX, gapZ) * INCHES_PER_FOOT);
                } else {
                    Decimal dx = Math.max(gapX, 0);
                    Decimal dz = Math.max(gapZ, 0);
                    distIn = round2(Decimal.valueOf(Math.sqrt((dx * dx + dz * dz).doubleValue())) * INCHES_PER_FOOT);
                }
                if (r.nearestObstacleIn == null || distIn < r.nearestObstacleIn) {
                    r.nearestObstacleIn = distIn;
                    r.nearestObstacleName = o.name;
                }
            }
        }
        if (r.nearestObstacleIn != null) {
            minClear = Math.min(minClear, r.nearestObstacleIn);
        }
        r.minClearanceIn = round2(minClear);

        if (r.exceedsWalls || r.exceedsCeiling || !r.collidesWith.isEmpty()) {
            r.fitStatus = STATUS_COLLISION;
        } else if (r.minClearanceIn < bufferIn) {
            r.fitStatus = STATUS_TIGHT;
        } else {
            r.fitStatus = STATUS_OPTIMAL;
        }
        r.fits = r.fitStatus != STATUS_COLLISION;
        return r;
    }

    /** Center positions (feet) where an item of the given span stays inside the room, ordered center-out. */
    private static List<Decimal> scanOffsets(Decimal roomSpanFt, Decimal itemSpanFt) {
        List<Decimal> offsets = new List<Decimal>();
        Decimal maxOffset = (roomSpanFt - itemSpanFt) / 2;
        if (maxOffset < 0) {
            return offsets;
        }
        offsets.add(0);
        Decimal step = SCAN_STEP_FT;
        while (step <= maxOffset) {
            offsets.add(-step);
            offsets.add(step);
            step += SCAN_STEP_FT;
        }
        return offsets;
    }

    private static String fmt(Decimal value) {
        return value == null ? 'n/a' : String.valueOf(value.setScale(1, System.RoundingMode.HALF_UP));
    }

    private static String buildReport(Furniture_Product__c product, FitResult r) {
        List<String> lines = new List<String>();
        lines.add(
            r.fitStatus + ': ' + product.Name + (product.SKU__c == null ? '' : ' (' + product.SKU__c + ')') +
            ' at X ' + fmt(r.posXFt) + ' ft, Z ' + fmt(r.posZFt) + ' ft, rotated ' + r.rotationDeg.intValue() + ' deg.'
        );
        lines.add('Effective footprint: ' + r.effectiveWidthFt + ' ft wide x ' + r.effectiveDepthFt + ' ft deep x ' + r.heightFt + ' ft tall.');
        lines.add(
            'Wall clearance (in): left ' + fmt(r.clearanceLeftIn) + ', right ' + fmt(r.clearanceRightIn) +
            ', back ' + fmt(r.clearanceBackIn) + ', front ' + fmt(r.clearanceFrontIn) + '; ceiling ' + fmt(r.ceilingClearanceIn) + '.'
        );
        if (r.nearestObstacleName != null) {
            lines.add('Nearest furniture: ' + r.nearestObstacleName + ' at ' + fmt(r.nearestObstacleIn) + ' in.');
        }
        if (r.exceedsWalls) {
            lines.add('Extends past a wall (negative clearance above).');
        }
        if (r.exceedsCeiling) {
            lines.add('Taller than the ceiling by ' + fmt(-r.ceilingClearanceIn) + ' in.');
        }
        if (!r.collidesWith.isEmpty()) {
            lines.add('Overlaps: ' + String.join(r.collidesWith, ', ') + '.');
        }
        if (r.fitStatus == STATUS_TIGHT) {
            lines.add('Minimum clearance ' + fmt(r.minClearanceIn) + ' in is below the ' + fmt(r.walkwayBufferIn) + ' in walkway buffer.');
        } else if (r.fitStatus == STATUS_OPTIMAL) {
            lines.add('Minimum clearance ' + fmt(r.minClearanceIn) + ' in meets the ' + fmt(r.walkwayBufferIn) + ' in walkway buffer.');
        }
        return String.join(lines, '\n');
    }
}