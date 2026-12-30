@IsTest
private class RoomPlannerActionsTest {
    @TestSetup
    static void setup() {
        insert new List<Furniture_Product__c>{
            product('SOFA-APT-72', 'Apartment 72-Inch Sofa', 'Sofa', 'Minimalist', 899, 72, 34, 32),
            product('SOFA-MOD-86', 'Cloud 86-Inch Modern Sofa', 'Sofa', 'Modern', 1299, 86, 38, 34),
            product('SECT-GRAND-124', 'Grand 124-Inch Sectional', 'Sectional', 'Modern', 2699, 124, 92, 35),
            product('SECT-COMP-96', 'Compact 96-Inch Sectional', 'Sectional', 'Scandinavian', 1899, 96, 68, 34),
            product('CHAIR-ACC-32', 'Accent Chair 32', 'Armchair', 'Mid-Century', 449, 32, 34, 33),
            product('CHAIR-LNG-38', 'Lounge Chair 38', 'Armchair', 'Modern', 599, 38, 39, 31),
            product('CHAIR-WIDE-70', 'Wide Cuddle Chair 70', 'Armchair', 'Modern', 199, 70, 70, 30),
            product('TBL-COF-48', 'Oak Coffee Table 48', 'Coffee Table', 'Scandinavian', 329, 48, 26, 18),
            product('TBL-COF-36', 'Round Coffee Table 36', 'Coffee Table', 'Minimalist', 249, 36, 22, 17),
            product('RUG-8X10', 'Area Rug 8x10', 'Rug', 'Modern', 299, 96, 120, 1),
            product('BOOK-TALL-120', 'Cathedral Bookshelf', 'Bookshelf', 'Industrial', 799, 36, 14, 120)
        };
        Furniture_Product__c outOfStock = product('SOFA-OOS-60', 'Out of Stock Loveseat', 'Sofa', 'Modern', 99, 60, 30, 30);
        outOfStock.In_Stock__c = false;
        insert outOfStock;
    }

    static Furniture_Product__c product(String sku, String name, String category, String style, Decimal price, Decimal w, Decimal d, Decimal h) {
        return new Furniture_Product__c(
            SKU__c = sku,
            Name = name,
            Category__c = category,
            Style__c = style,
            Price__c = price,
            Width_In__c = w,
            Depth_In__c = d,
            Height_In__c = h,
            In_Stock__c = true,
            Primary_Color_Hex__c = '#4A5568'
        );
    }

    static Furniture_Product__c sku(String sku) {
        return [
            SELECT Id, Name, SKU__c, Category__c, Price__c, Width_In__c, Depth_In__c, Height_In__c, In_Stock__c
            FROM Furniture_Product__c
            WHERE SKU__c = :sku
        ];
    }

    static Id createRoom(Decimal widthFt, Decimal lengthFt) {
        CreateOrUpdateRoomAction.Request req = new CreateOrUpdateRoomAction.Request();
        req.roomName = 'Test Room';
        req.roomWidthFt = widthFt;
        req.roomLengthFt = lengthFt;
        CreateOrUpdateRoomAction.Response res = CreateOrUpdateRoomAction.execute(new List<CreateOrUpdateRoomAction.Request>{ req })[0];
        Assert.isTrue(res.success, res.summary);
        return res.roomId;
    }

    static PlaceFurnitureInRoomAction.Response place(Id roomId, String productSku, Decimal x, Decimal z, Decimal rot) {
        PlaceFurnitureInRoomAction.Request req = new PlaceFurnitureInRoomAction.Request();
        req.roomId = roomId;
        req.productSku = productSku;
        req.posXFt = x;
        req.posZFt = z;
        req.rotationDeg = rot;
        return PlaceFurnitureInRoomAction.execute(new List<PlaceFurnitureInRoomAction.Request>{ req })[0];
    }

    static CheckRoomFitAction.Response check(Id roomId, Decimal w, Decimal l, String productSku, Decimal x, Decimal z, Decimal rot) {
        CheckRoomFitAction.Request req = new CheckRoomFitAction.Request();
        req.roomId = roomId;
        req.roomWidthFt = w;
        req.roomLengthFt = l;
        req.productSku = productSku;
        req.posXFt = x;
        req.posZFt = z;
        req.rotationDeg = rot;
        return CheckRoomFitAction.execute(new List<CheckRoomFitAction.Request>{ req })[0];
    }

    @IsTest
    static void optimalFitInTwelveByFifteenRoom() {
        // 72" sofa centered in a 12 ft wide room leaves (144 - 72) / 2 = 36" per side, above the 30" buffer.
        CheckRoomFitAction.Response res = check(null, 12, 15, 'SOFA-APT-72', 0, 0, 0);
        Assert.areEqual('Optimal', res.fitStatus, res.detailedReport);
        Assert.isTrue(res.fits);
        Assert.areEqual(6.00, res.effectiveWidthFt);
        Assert.areEqual(2.83, res.effectiveDepthFt);
        Assert.areEqual(36.00, res.minClearanceIn);
        Assert.isTrue(res.detailedReport.contains('left 36.0'), res.detailedReport);
        Assert.isTrue(res.sceneCommandJson.contains('PREVIEW_ITEM'));
    }

    @IsTest
    static void tightFitBelowWalkwayBuffer() {
        // 86" sofa centered in a 144" wide room leaves 29" per side, under the 30" buffer.
        CheckRoomFitAction.Response res = check(null, 12, 15, 'SOFA-MOD-86', 0, 0, 0);
        Assert.areEqual('Tight', res.fitStatus, res.detailedReport);
        Assert.isTrue(res.fits);
        Assert.areEqual(29.00, res.minClearanceIn);
        Assert.isTrue(res.detailedReport.contains('below the 30.0 in walkway buffer'), res.detailedReport);
    }

    @IsTest
    static void wallAndCeilingCollisions() {
        // 72" sofa centered at X = 4 ft: right edge at 7 ft, past the 6 ft wall by 12".
        CheckRoomFitAction.Response wall = check(null, 12, 15, 'SOFA-APT-72', 4, 0, 0);
        Assert.areEqual('Collision', wall.fitStatus);
        Assert.isFalse(wall.fits);
        Assert.areEqual(-12.00, wall.minClearanceIn);

        // 124" sectional is wider than a 10 ft (120") room in either orientation.
        CheckRoomFitAction.Response tooBig = check(null, 10, 10, 'SECT-GRAND-124', 0, 0, 0);
        Assert.areEqual('Collision', tooBig.fitStatus);

        // 120" tall bookshelf exceeds an 8 ft ceiling.
        CheckRoomFitAction.Request req = new CheckRoomFitAction.Request();
        req.roomWidthFt = 12;
        req.roomLengthFt = 15;
        req.ceilingHeightFt = 8;
        req.productName = 'Cathedral Bookshelf';
        req.posXFt = 0;
        req.posZFt = 0;
        CheckRoomFitAction.Response ceiling = CheckRoomFitAction.execute(new List<CheckRoomFitAction.Request>{ req })[0];
        Assert.areEqual('Collision', ceiling.fitStatus);
        Assert.isTrue(ceiling.detailedReport.contains('Taller than the ceiling by 24.0 in'), ceiling.detailedReport);
    }

    @IsTest
    static void furnitureCollisionButRugsSitUnderneath() {
        Id roomId = createRoom(12, 15);
        PlaceFurnitureInRoomAction.Response rug = place(roomId, 'RUG-8X10', 0, 0, 0);
        PlaceFurnitureInRoomAction.Response sofa = place(roomId, 'SOFA-APT-72', 0, -3, 0);
        PlaceFurnitureInRoomAction.Response table = place(roomId, 'TBL-COF-48', 0, 0, 0);
        Assert.areNotEqual('Collision', rug.fitStatus, rug.message);
        Assert.areNotEqual('Collision', sofa.fitStatus, sofa.message);
        Assert.areNotEqual('Collision', table.fitStatus, table.message);

        // A second coffee table on top of the first overlaps it.
        CheckRoomFitAction.Response overlap = check(roomId, null, null, 'TBL-COF-36', 0, 0, 0);
        Assert.areEqual('Collision', overlap.fitStatus, overlap.detailedReport);
        Assert.isTrue(overlap.detailedReport.contains('Overlaps: Oak Coffee Table 48'), overlap.detailedReport);
        Assert.isFalse(overlap.detailedReport.contains('Area Rug'), overlap.detailedReport);

        // Placing it anyway records a Collision and flips the existing table to Collision too.
        PlaceFurnitureInRoomAction.Response collided = place(roomId, 'TBL-COF-36', 0, 0, 0);
        Assert.areEqual('Collision', collided.fitStatus);
        Room_Placement__c first = [SELECT Fit_Status__c FROM Room_Placement__c WHERE Id = :table.placementId];
        Assert.areEqual('Collision', first.Fit_Status__c);
        Room_Placement__c rugRow = [SELECT Fit_Status__c FROM Room_Placement__c WHERE Id = :rug.placementId];
        Assert.areNotEqual('Collision', rugRow.Fit_Status__c);
    }

    @IsTest
    static void rotationSwapsWidthAndDepth() {
        RoomGeometryService.Footprint fp0 = RoomGeometryService.calculateEffectiveFootprint(86, 38, 0);
        RoomGeometryService.Footprint fp90 = RoomGeometryService.calculateEffectiveFootprint(86, 38, 90);
        RoomGeometryService.Footprint fp180 = RoomGeometryService.calculateEffectiveFootprint(86, 38, 180);
        RoomGeometryService.Footprint fp270 = RoomGeometryService.calculateEffectiveFootprint(86, 38, -90);
        Assert.areEqual(7.1667, fp0.widthFt.setScale(4));
        Assert.areEqual(fp0.widthFt, fp90.depthFt);
        Assert.areEqual(fp0.depthFt, fp90.widthFt);
        Assert.areEqual(fp0.widthFt, fp180.widthFt);
        Assert.areEqual(270, fp270.rotationDeg);
        Assert.areEqual(fp90.widthFt, fp270.widthFt);

        // A 72" sofa collides in a 5.5 ft wide room at 0 degrees but fits when rotated 90.
        Assert.areEqual('Collision', check(null, 5.5, 12, 'SOFA-APT-72', 0, 0, 0).fitStatus);
        CheckRoomFitAction.Response rotated = check(null, 5.5, 12, 'SOFA-APT-72', 0, 0, 90);
        Assert.isTrue(rotated.fits, rotated.detailedReport);
        Assert.areEqual(2.83, rotated.effectiveWidthFt);
        Assert.areEqual(6.00, rotated.effectiveDepthFt);

        // With no position or rotation the best spot search also finds the rotated fit.
        CheckRoomFitAction.Response auto = check(null, 5.5, 12, 'SOFA-APT-72', null, null, null);
        Assert.isTrue(auto.fits, auto.detailedReport);
        Assert.areEqual(90, auto.rotationDeg);
    }

    @IsTest
    static void alternativesExcludeOversizedItems() {
        FindFittingAlternativesAction.Request req = new FindFittingAlternativesAction.Request();
        req.roomWidthFt = 10;
        req.roomLengthFt = 10;
        req.category = 'Sectional';
        FindFittingAlternativesAction.Response res = FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ req })[0];
        Assert.areEqual(1, res.matchingCount, res.alternativesSummary);
        Assert.isTrue(res.alternativesJson.contains('SECT-COMP-96'));
        Assert.isFalse(res.alternativesJson.contains('SECT-GRAND-124'));

        // Out-of-stock and over-budget sofas are filtered; style filter narrows further.
        FindFittingAlternativesAction.Request sofas = new FindFittingAlternativesAction.Request();
        sofas.roomWidthFt = 12;
        sofas.roomLengthFt = 15;
        sofas.category = 'Sofa';
        sofas.maxPrice = 1000;
        FindFittingAlternativesAction.Response sofaRes = FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ sofas })[0];
        Assert.areEqual(1, sofaRes.matchingCount, sofaRes.alternativesSummary);
        Assert.isTrue(sofaRes.alternativesJson.contains('SOFA-APT-72'));
        Assert.isFalse(sofaRes.alternativesJson.contains('SOFA-OOS-60'));
        sofas.style = 'Industrial';
        Assert.areEqual(0, FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ sofas })[0].matchingCount);
    }

    @IsTest
    static void alternativesSortOptimalFirstThenPrice() {
        // In a 10x10 room the $199 70" chair is only Tight (25" clearance), so both Optimal chairs come first.
        FindFittingAlternativesAction.Request req = new FindFittingAlternativesAction.Request();
        req.roomWidthFt = 10;
        req.roomLengthFt = 10;
        req.category = 'Armchair';
        FindFittingAlternativesAction.Response res = FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ req })[0];
        Assert.areEqual(3, res.matchingCount, res.alternativesSummary);
        List<Object> items = (List<Object>) JSON.deserializeUntyped(res.alternativesJson);
        Assert.areEqual('CHAIR-ACC-32', ((Map<String, Object>) items[0]).get('sku'));
        Assert.areEqual('CHAIR-LNG-38', ((Map<String, Object>) items[1]).get('sku'));
        Assert.areEqual('CHAIR-WIDE-70', ((Map<String, Object>) items[2]).get('sku'));
        Assert.areEqual('Tight', ((Map<String, Object>) items[2]).get('fitStatus'));

        // Excluding a SKU and using a saved room also work.
        req.roomId = createRoom(10, 10);
        req.excludeSku = 'CHAIR-ACC-32';
        Assert.areEqual(2, FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ req })[0].matchingCount);
    }

    @IsTest
    static void placeAutoPositionsAgainstBackWall() {
        Id roomId = createRoom(12, 15);
        PlaceFurnitureInRoomAction.Response res = place(roomId, 'SOFA-APT-72', null, null, null);
        Assert.isNotNull(res.placementId, res.message);
        Room_Placement__c p = [SELECT Pos_X_Ft__c, Pos_Z_Ft__c, Rotation_Deg__c, Fit_Status__c FROM Room_Placement__c WHERE Id = :res.placementId];
        Assert.areEqual(0, p.Pos_X_Ft__c);
        // Back wall at -7.5 ft, half depth 34/24 ft: center at -6.0833, rounded toward the room to -6.08.
        Assert.areEqual(-6.08, p.Pos_Z_Ft__c);
        Assert.areEqual('Tight', p.Fit_Status__c);
        Assert.areEqual(899, res.roomTotalCost);
        Assert.isTrue(res.sceneCommandJson.contains('PLACE_ITEM'));

        // A rug auto-places centered underneath.
        PlaceFurnitureInRoomAction.Response rug = place(roomId, 'RUG-8X10', null, null, null);
        Room_Placement__c rp = [SELECT Pos_X_Ft__c, Pos_Z_Ft__c FROM Room_Placement__c WHERE Id = :rug.placementId];
        Assert.areEqual(0, rp.Pos_X_Ft__c);
        Assert.areEqual(0, rp.Pos_Z_Ft__c);
        Assert.areEqual(1198, rug.roomTotalCost);
    }

    @IsTest
    static void placeResolvesProductByNameWhenSkuIsWrong() {
        Id roomId = createRoom(12, 15);
        PlaceFurnitureInRoomAction.Request req = new PlaceFurnitureInRoomAction.Request();
        req.roomId = roomId;
        req.productSku = 'COFFEE-OAK-48';
        req.productName = 'Oak Coffee Table 48';
        Test.startTest();
        PlaceFurnitureInRoomAction.Response res = PlaceFurnitureInRoomAction.execute(new List<PlaceFurnitureInRoomAction.Request>{ req })[0];
        Test.stopTest();
        Assert.isNotNull(res.placementId, res.message);
        Assert.areEqual(329, res.roomTotalCost);
        Assert.isTrue(res.message.contains('TBL-COF-48'), res.message);
    }

    @IsTest
    static void cartSummaryTotalsAndCheckout() {
        Id roomId = createRoom(12, 15);
        place(roomId, 'RUG-8X10', 0, 0, 0);
        place(roomId, 'SOFA-MOD-86', 0, -5.5, 0);
        place(roomId, 'TBL-COF-48', 0, -1.5, 0);

        GetRoomCartSummaryAction.Request req = new GetRoomCartSummaryAction.Request();
        req.roomId = roomId;
        GetRoomCartSummaryAction.Response preview = GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ req })[0];
        Assert.areEqual(3, preview.itemCount);
        Assert.areEqual(1927, preview.totalCost);
        Assert.areEqual('Draft', preview.roomStatus);
        Assert.isTrue(preview.cartSummaryText.contains('Grand total: $1927.00'), preview.cartSummaryText);

        req.markAsCheckedOut = true;
        GetRoomCartSummaryAction.Response done = GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ req })[0];
        Assert.areEqual('Checked Out', done.roomStatus);
        Room_Design__c room = [SELECT Status__c, Total_Estimated_Cost__c FROM Room_Design__c WHERE Id = :roomId];
        Assert.areEqual('Checked Out', room.Status__c);
        Assert.areEqual(1927, room.Total_Estimated_Cost__c);
        Assert.isTrue(GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ req })[0].cartSummaryText.contains('already Checked Out'));

        // Checked-out rooms reject new placements.
        Assert.isNull(place(roomId, 'TBL-COF-36', 3, 3, 0).placementId);
    }

    @IsTest
    static void cartSummaryFlagsCollisions() {
        Id roomId = createRoom(12, 15);
        place(roomId, 'TBL-COF-48', 0, 0, 0);
        place(roomId, 'TBL-COF-36', 0, 0, 0);
        GetRoomCartSummaryAction.Request req = new GetRoomCartSummaryAction.Request();
        req.roomId = roomId;
        GetRoomCartSummaryAction.Response res = GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ req })[0];
        Assert.isTrue(res.hasWarnings);
        Assert.areEqual(2, res.collisionCount);
        Assert.areEqual(578, res.totalCost);
        Assert.isTrue(res.cartSummaryText.contains('overlaps'), res.cartSummaryText);
    }

    @IsTest
    static void createAndResizeRoom() {
        Id roomId = createRoom(12, 15);
        place(roomId, 'SOFA-APT-72', 0, 0, 0);

        CreateOrUpdateRoomAction.Request req = new CreateOrUpdateRoomAction.Request();
        req.roomId = roomId;
        req.roomWidthFt = 5;
        req.ceilingHeightFt = 8;
        req.walkwayBufferIn = 24;
        CreateOrUpdateRoomAction.Response res = CreateOrUpdateRoomAction.execute(new List<CreateOrUpdateRoomAction.Request>{ req })[0];
        Assert.isTrue(res.success, res.summary);
        Assert.areEqual(5, res.roomWidthFt);
        Assert.areEqual(15, res.roomLengthFt);
        Assert.areEqual(899, res.roomTotalCost);
        Assert.isTrue(res.sceneCommandJson.contains('"type":"SET_ROOM"'));
        Assert.isTrue(res.summary.startsWith('Updated'), res.summary);
        // The 6 ft sofa no longer fits the 5 ft room.
        Assert.areEqual('Collision', [SELECT Fit_Status__c FROM Room_Placement__c WHERE Room_Design__c = :roomId].Fit_Status__c);
        Room_Design__c room = [SELECT Ceiling_Height_Ft__c, Walkway_Buffer_In__c FROM Room_Design__c WHERE Id = :roomId];
        Assert.areEqual(8, room.Ceiling_Height_Ft__c);
        Assert.areEqual(24, room.Walkway_Buffer_In__c);
    }

    @IsTest
    static void invalidInputsReturnFriendlyErrors() {
        CreateOrUpdateRoomAction.Request noDims = new CreateOrUpdateRoomAction.Request();
        noDims.roomName = 'Nowhere';
        CreateOrUpdateRoomAction.Request badId = new CreateOrUpdateRoomAction.Request();
        badId.roomId = 'not-an-id';
        badId.roomWidthFt = 10;
        List<CreateOrUpdateRoomAction.Response> roomRes = CreateOrUpdateRoomAction.execute(
            new List<CreateOrUpdateRoomAction.Request>{ noDims, badId }
        );
        Assert.isFalse(roomRes[0].success);
        Assert.isFalse(roomRes[1].success);

        Assert.isTrue(check(null, 12, 15, 'NOPE-1', 0, 0, 0).detailedReport.startsWith('Fit check could not run'));
        Assert.isTrue(check(null, null, 15, 'SOFA-APT-72', 0, 0, 0).detailedReport.contains('width and length'));
        Assert.isTrue(check(null, 0, 15, 'SOFA-APT-72', 0, 0, 0).detailedReport.contains('greater than zero'));

        Id roomId = createRoom(12, 15);
        delete [SELECT Id FROM Room_Design__c WHERE Id = :roomId];
        Assert.isTrue(check(roomId, null, null, 'SOFA-APT-72', 0, 0, 0).detailedReport.contains('not found'));
        Assert.isNull(place(roomId, 'SOFA-APT-72', 0, 0, 0).placementId);

        FindFittingAlternativesAction.Request alt = new FindFittingAlternativesAction.Request();
        alt.roomWidthFt = 10;
        alt.roomLengthFt = 10;
        Assert.isTrue(FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ alt })[0].alternativesSummary.contains('category'));
        alt.category = 'Sofa';
        alt.roomId = roomId;
        Assert.isTrue(FindFittingAlternativesAction.execute(new List<FindFittingAlternativesAction.Request>{ alt })[0].alternativesSummary.contains('not found'));

        GetRoomCartSummaryAction.Request cart = new GetRoomCartSummaryAction.Request();
        cart.roomId = roomId;
        Assert.isTrue(GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ cart })[0].cartSummaryText.contains('not found'));

        Id liveRoom = createRoom(12, 15);
        Assert.isTrue(place(liveRoom, 'SOFA-OOS-60', 0, 0, 0).message.contains('out of stock'));
        cart.roomId = liveRoom;
        cart.markAsCheckedOut = true;
        Assert.isTrue(GetRoomCartSummaryAction.execute(new List<GetRoomCartSummaryAction.Request>{ cart })[0].cartSummaryText.contains('no items'));

        try {
            RoomGeometryService.calculateEffectiveFootprint(0, 10, 0);
            Assert.fail('Expected a GeometryException');
        } catch (RoomGeometryService.GeometryException e) {
            Assert.isTrue(e.getMessage().contains('positive'));
        }
    }

    @IsTest
    static void bestPositionFallsBackWhenNothingFits() {
        Room_Design__c tiny = RoomGeometryService.transientRoom(5, 5, null, null);
        RoomGeometryService.FitResult r = RoomGeometryService.findBestPosition(tiny, sku('SECT-GRAND-124'), null, null, true);
        Assert.areEqual('Collision', r.fitStatus);
        Assert.isNotNull(r.detailedReport);
        Assert.areEqual(0, RoomGeometryService.recalculateRoomTotal(createRoom(12, 15)));
    }

    @IsTest
    static void controllerRoundTrip() {
        Assert.isNull(RoomPlannerController.getRoomState(null));
        Assert.isFalse(RoomPlannerController.getCatalog().isEmpty());
        for (Furniture_Product__c p : RoomPlannerController.getCatalog()) {
            Assert.isTrue(p.In_Stock__c);
        }

        RoomPlannerController.RoomState state = RoomPlannerController.saveRoomDimensions(null, 'Den', 12, 15, 9);
        Id roomId = state.room.Id;
        Assert.areEqual(0, state.placements.size());
        Assert.areEqual(roomId, RoomPlannerController.getRoomState(null).room.Id);

        Id sofaId = sku('SOFA-APT-72').Id;
        state = RoomPlannerController.upsertPlacement(roomId, null, sofaId, null, null, null);
        Assert.areEqual(1, state.placements.size());
        Assert.areEqual(899, state.totalCost);
        Id placementId = state.lastPlacementId;
        Assert.areEqual('Tight', state.placements[0].fitStatus);
        Assert.isNotNull(state.placements[0].clearanceBackIn);

        // Drag to the center: Optimal.
        state = RoomPlannerController.upsertPlacement(roomId, placementId, null, 0, 0, 0);
        Assert.areEqual('Optimal', state.placements[0].fitStatus, state.placements[0].detailedReport);

        // Add a table on top of it: both collide.
        state = RoomPlannerController.upsertPlacement(roomId, null, sku('TBL-COF-36').Id, 0, 0, 0);
        Assert.areEqual(2, state.collisionCount);
        Assert.areEqual(1148, state.totalCost);

        state = RoomPlannerController.deletePlacement(state.lastPlacementId);
        Assert.areEqual(1, state.placements.size());
        Assert.areEqual(0, state.collisionCount);
        Assert.areEqual(899, state.totalCost);

        state = RoomPlannerController.saveRoomDimensions(roomId, 'Den', 14, 16, 10);
        Assert.areEqual(14, state.room.Room_Width_Ft__c);

        Assert.isTrue(RoomPlannerController.checkoutRoom(roomId).contains('Checked Out'));
        try {
            RoomPlannerController.upsertPlacement(roomId, placementId, null, 1, 1, 0);
            Assert.fail('Expected checked-out error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('checked out'), e.getMessage());
        }
        try {
            RoomPlannerController.saveRoomDimensions(null, 'Bad', null, null, null);
            Assert.fail('Expected validation error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Room not saved'), e.getMessage());
        }
        try {
            RoomPlannerController.deletePlacement(placementId);
            RoomPlannerController.deletePlacement(placementId);
            Assert.fail('Expected not found error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('not found'), e.getMessage());
        }
    }
}