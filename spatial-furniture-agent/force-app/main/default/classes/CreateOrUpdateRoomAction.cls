/**
 * Agentforce action: creates a Room_Design__c or updates its dimensions.
 */
public with sharing class CreateOrUpdateRoomAction {
    public class Request {
        @InvocableVariable(label='Room Id' description='Existing Room_Design__c Id to update. Leave blank to create a new room.')
        public String roomId;
        @InvocableVariable(label='Room Name' description='Display name for the room, for example Main Living Room.')
        public String roomName;
        @InvocableVariable(label='Room Width (ft)' description='Room width along the X axis in feet. Required when creating a room.')
        public Decimal roomWidthFt;
        @InvocableVariable(label='Room Length (ft)' description='Room length along the Z axis in feet. Required when creating a room.')
        public Decimal roomLengthFt;
        @InvocableVariable(label='Ceiling Height (ft)' description='Ceiling height in feet. Defaults to 9.')
        public Decimal ceilingHeightFt;
        @InvocableVariable(label='Walkway Buffer (in)' description='Minimum recommended walkway clearance in inches. Defaults to 30.')
        public Decimal walkwayBufferIn;
    }

    public class Response {
        @InvocableVariable(label='Room Id' description='Id of the created or updated Room_Design__c record.')
        public String roomId;
        @InvocableVariable(label='Summary' description='Human-readable summary of the saved room dimensions and current total cost.')
        public String summary;
        @InvocableVariable(label='Scene Command JSON' description='SET_ROOM command for the room planner canvas.')
        public String sceneCommandJson;
        @InvocableVariable(label='Room Width (ft)' description='Saved room width in feet.')
        public Decimal roomWidthFt;
        @InvocableVariable(label='Room Length (ft)' description='Saved room length in feet.')
        public Decimal roomLengthFt;
        @InvocableVariable(label='Ceiling Height (ft)' description='Saved ceiling height in feet.')
        public Decimal ceilingHeightFt;
        @InvocableVariable(label='Walkway Buffer (in)' description='Saved walkway buffer in inches.')
        public Decimal walkwayBufferIn;
        @InvocableVariable(label='Room Total Cost' description='Current estimated total cost of items placed in the room.')
        public Decimal roomTotalCost;
        @InvocableVariable(label='Success' description='True when the room was saved.')
        public Boolean success;
    }

    @InvocableMethod(
        label='Create or Update Room'
        description='Creates a room design or updates its width, length, ceiling height and walkway buffer. Returns the room Id and a summary.'
    )
    public static List<Response> execute(List<Request> requests) {
        Set<Id> existingIds = new Set<Id>();
        for (Request req : requests) {
            Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
            if (roomId != null) {
                existingIds.add(roomId);
            }
        }
        Map<Id, Room_Design__c> existing = new Map<Id, Room_Design__c>(
            [
                SELECT Id, Name, Room_Width_Ft__c, Room_Length_Ft__c, Ceiling_Height_Ft__c, Walkway_Buffer_In__c,
                    Total_Estimated_Cost__c, Status__c
                FROM Room_Design__c
                WHERE Id IN :existingIds
                WITH USER_MODE
            ]
        );

        List<Response> responses = new List<Response>();
        List<Room_Design__c> toUpsert = new List<Room_Design__c>();
        List<Integer> upsertIndex = new List<Integer>();
        for (Integer i = 0; i < requests.size(); i++) {
            Request req = requests[i];
            Response res = new Response();
            res.success = false;
            responses.add(res);
            try {
                Room_Design__c room;
                if (String.isNotBlank(req.roomId)) {
                    Id roomId = RoomGeometryService.toIdOrNull(req.roomId);
                    room = roomId == null ? null : existing.get(roomId);
                    if (room == null) {
                        throw new RoomGeometryService.GeometryException('Room ' + req.roomId + ' was not found or is not accessible.');
                    }
                } else {
                    room = new Room_Design__c(Status__c = 'Draft', Total_Estimated_Cost__c = 0);
                }
                if (String.isNotBlank(req.roomName)) {
                    room.Name = req.roomName.left(80);
                } else if (room.Name == null) {
                    room.Name = 'My Room';
                }
                if (req.roomWidthFt != null) {
                    room.Room_Width_Ft__c = req.roomWidthFt;
                }
                if (req.roomLengthFt != null) {
                    room.Room_Length_Ft__c = req.roomLengthFt;
                }
                if (req.ceilingHeightFt != null) {
                    room.Ceiling_Height_Ft__c = req.ceilingHeightFt;
                } else if (room.Ceiling_Height_Ft__c == null) {
                    room.Ceiling_Height_Ft__c = RoomGeometryService.DEFAULT_CEILING_FT;
                }
                if (req.walkwayBufferIn != null) {
                    room.Walkway_Buffer_In__c = req.walkwayBufferIn;
                } else if (room.Walkway_Buffer_In__c == null) {
                    room.Walkway_Buffer_In__c = RoomGeometryService.DEFAULT_BUFFER_IN;
                }
                RoomGeometryService.validateRoom(room);
                toUpsert.add(room);
                upsertIndex.add(i);
            } catch (Exception e) {
                res.summary = 'Room not saved: ' + e.getMessage();
            }
        }

        if (!toUpsert.isEmpty()) {
            List<Database.UpsertResult> results = Database.upsert(toUpsert, false, AccessLevel.USER_MODE);
            Set<Id> changedRoomIds = new Set<Id>();
            for (Integer k = 0; k < results.size(); k++) {
                Response res = responses[upsertIndex[k]];
                Room_Design__c room = toUpsert[k];
                if (!results[k].isSuccess()) {
                    res.summary = 'Room not saved: ' + results[k].getErrors()[0].getMessage();
                    continue;
                }
                changedRoomIds.add(room.Id);
                res.success = true;
                res.roomId = room.Id;
                res.roomWidthFt = room.Room_Width_Ft__c;
                res.roomLengthFt = room.Room_Length_Ft__c;
                res.ceilingHeightFt = room.Ceiling_Height_Ft__c;
                res.walkwayBufferIn = room.Walkway_Buffer_In__c;
                res.roomTotalCost = room.Total_Estimated_Cost__c == null ? 0 : room.Total_Estimated_Cost__c;
                res.summary =
                    (results[k].isCreated() ? 'Created' : 'Updated') + ' room "' + room.Name + '": ' +
                    room.Room_Width_Ft__c + ' ft wide x ' + room.Room_Length_Ft__c + ' ft long with a ' +
                    room.Ceiling_Height_Ft__c + ' ft ceiling and a ' + room.Walkway_Buffer_In__c +
                    ' in walkway buffer. Current room total: $' + res.roomTotalCost.setScale(2) + '.';
                res.sceneCommandJson = JSON.serialize(
                    new Map<String, Object>{
                        'type' => 'SET_ROOM',
                        'roomId' => room.Id,
                        'widthFt' => room.Room_Width_Ft__c,
                        'lengthFt' => room.Room_Length_Ft__c,
                        'heightFt' => room.Ceiling_Height_Ft__c
                    }
                );
            }
            // Resized rooms can change the fit of furniture that is already placed.
            if (!existingIds.isEmpty()) {
                Set<Id> resized = new Set<Id>(existingIds);
                resized.retainAll(changedRoomIds);
                if (!resized.isEmpty()) {
                    RoomGeometryService.refreshRoomFitStatuses(resized);
                }
            }
        }
        return responses;
    }
}