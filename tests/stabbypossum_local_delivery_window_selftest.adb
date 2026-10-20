with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Local_Delivery; use Stabbypossum_Local_Delivery;
with Stabbypossum_Local_Timeline_Query;
with Stabbypossum_FS;
with Stabbypossum_Storage;

procedure Stabbypossum_Local_Delivery_Window_Selftest is
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Local_Delivery.Mutation_Operation;
   use type Stabbypossum_Local_Timeline_Query.Query_Status;
   Failures : Natural := 0;
   Secret   : constant String := "local-delivery-window-test-secret";

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Order_Key (Value : Natural) return String is
      Result    : String (1 .. 20) := (others => '0');
      Remaining : Natural := Value;
   begin
      Result (17) := '-';
      for Position in reverse 1 .. 16 loop
         Result (Position) :=
           Character'Val (Character'Pos ('0') + Remaining mod 10);
         Remaining := Remaining / 10;
      end loop;
      return Result;
   end Order_Key;

   function Projection_For (Value : Natural) return Stabbypossum_JSON.Value is
      Projection : Stabbypossum_JSON.Value := Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Projection, "id", "entry-" & Natural'Image (Value));
      Stabbypossum_JSON.Set_Field (Projection, "uri", "object-" & Natural'Image (Value));
      Stabbypossum_JSON.Set_Field (Projection, "value", Integer (Value));
      return Projection;
   end Projection_For;

   function Digest (Projection : Stabbypossum_JSON.Value) return String is
     (String'(GNAT.SHA256.Digest (Write (Projection))));

   procedure Apply_Status_Item
     (Target   : Delivery_Target;
      Value    : Natural;
      Operation : Mutation_Operation := Upsert_Operation;
      Expected  : Apply_Status := Mutation_Applied)
   is
      Projection : constant Stabbypossum_JSON.Value :=
        (if Operation = Delete_Operation
         then Create_Object else Projection_For (Value));
      Mutation : Timeline_Mutation;
      Decode   : Decode_Status;
      Applied  : Apply_Status;
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Operation,
         Entry_Key       => Order_Key (Value),
         Mutation_Key    =>
           Order_Key (if Operation = Delete_Operation then Value + 1_000 else Value),
         Entry_ID        => "entry-" & Natural'Image (Value),
         Object_ID       => "object-" & Natural'Image (Value),
         Revision        =>
           (if Operation = Delete_Operation then "" else Digest (Projection)),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "status mutation decodes" & Natural'Image (Value));
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Expected,
            "status mutation applies" & Natural'Image (Value));
      end if;
   end Apply_Status_Item;

   procedure Apply_Notification
     (Target : Delivery_Target;
      Value  : Natural)
   is
      Projection : constant Stabbypossum_JSON.Value := Projection_For (Value);
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Order_Key (Value),
         Mutation_Key    => Order_Key (Value),
         Entry_ID        => "notification-" & Natural'Image (Value),
         Object_ID       => "notification-object-" & Natural'Image (Value),
         Revision        => Digest (Projection),
         Projection_Type => Notification_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "notification decodes" & Natural'Image (Value));
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
         Check
           (Applied = Mutation_Applied,
            "notification applies" & Natural'Image (Value));
      end if;
   end Apply_Notification;

   procedure Read
     (Target      : Delivery_Target;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Stabbypossum_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status) renames Read_Window;

begin
   if Ada.Command_Line.Argument_Count /= 1 then
      Ada.Text_IO.Put_Line
        ("usage: stabbypossum_local_delivery_window_selftest <temp-root>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      Root : constant String := Ada.Command_Line.Argument (1);
      Home_Root : constant String := Ada.Directories.Compose (Root, "home-user");
      Other_Root : constant String := Ada.Directories.Compose (Root, "other-user");
      Notify_Root : constant String := Ada.Directories.Compose (Root, "notify-user");
      User : Stabbypossum_Storage.User := (others => <>);
      Other_User : Stabbypossum_Storage.User := (others => <>);
      Notify_User : Stabbypossum_Storage.User := (others => <>);
   begin
      Ada.Directories.Create_Path (Home_Root);
      Ada.Directories.Create_Path (Other_Root);
      Ada.Directories.Create_Path (Notify_Root);
      User.UID := To_Unbounded_String ("alice");
      User.Basedir := To_Unbounded_String (Home_Root);
      Other_User.UID := To_Unbounded_String ("bob");
      Other_User.Basedir := To_Unbounded_String (Other_Root);
      Notify_User.UID := To_Unbounded_String ("notify");
      Notify_User.Basedir := To_Unbounded_String (Notify_Root);

      declare
         Home : constant Delivery_Target := User_Target (User, Home_Timeline);
         Authored : constant Delivery_Target :=
           User_Target (User, Authored_Timeline);
         Other : constant Delivery_Target :=
           User_Target (Other_User, Home_Timeline);
         Notifications : constant Delivery_Target :=
           User_Target (Notify_User, Notifications_Timeline);
         First : constant Timeline_Cursor := First_Cursor (Home);
         Decoded : Timeline_Cursor;
         Next : Timeline_Cursor;
         Cursor_Result : Cursor_Status;
         Wire : Unbounded_String;
         Tampered : Unbounded_String;
         Items : Stabbypossum_JSON.Value;
         More : Boolean;
         Tag : Unbounded_String;
         Old_Tag : Unbounded_String;
         Generation : Natural;
         Window_Result : Window_Status;
      begin
         declare
            Records : Natural;
            Journal_Status : Journal_Recovery_Status;
            Key : Unbounded_String;
            Lookup : Entry_Key_Lookup_Status;
            Count : Natural;
            Count_Status : Live_Count_Status;
         begin
            Find_Entry_Key (Home, "entry- 1", "", Key, Lookup);
            Check
              (Lookup = Entry_Key_Journal_Not_Recovered,
               "entry lookup refuses unrecovered journal");
            Live_Count (Home, Count, Count_Status);
            Check
              (Count_Status = Live_Count_Journal_Not_Recovered,
               "live count refuses unrecovered journal");
            Recover_Journal (Home, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Empty and then Records = 0,
               "empty journal recovery enables target map");
            Find_Entry_Key (Home, "entry- 1", "", Key, Lookup);
            Check
              (Lookup = Entry_Key_Not_Found,
               "recovered empty journal reports missing entry");
            Recover_Journal (Notifications, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Empty,
               "notifications journal ready before publication");
            Recover_Journal (Authored, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Empty,
               "authored journal ready before publication");
            declare
               Count : Natural;
               Count_Status : Live_Count_Status;
            begin
               Live_Count (Authored, Count, Count_Status);
               Check
                 (Count_Status = Live_Count_Read and then Count = 0,
                  "empty authored journal has zero O(1) live count");
            end;
         end;

         Encode_Cursor (Home, Secret, First, Wire, Cursor_Result);
         Check (Cursor_Result = Cursor_Ready, "first cursor encodes");
         Check
           (Ada.Strings.Fixed.Index (To_String (Wire), "+") = 0,
            "cursor is URL safe (+)");
         Check
           (Ada.Strings.Fixed.Index (To_String (Wire), "/") = 0,
            "cursor is URL safe (/)");
         Check
           (Ada.Strings.Fixed.Index (To_String (Wire), "=") = 0,
            "cursor omits padding");
         Decode_Cursor (Home, Secret, To_String (Wire), Decoded, Cursor_Result);
         Check (Cursor_Result = Cursor_Ready, "first cursor round trip");
         Decode_Cursor (Other, Secret, To_String (Wire), Decoded, Cursor_Result);
         Check
           (Cursor_Result = Cursor_Invalid_Wire,
            "cursor cannot cross owner target");
         Decode_Cursor (Home, "wrong", To_String (Wire), Decoded, Cursor_Result);
         Check
           (Cursor_Result = Cursor_Invalid_Wire,
            "cursor rejects wrong HMAC secret");
         Tampered := Wire;
         Replace_Element
           (Tampered,
            1,
            (if Element (Tampered, 1) = 'A' then 'B' else 'A'));
         Decode_Cursor
           (Home, Secret, To_String (Tampered), Decoded, Cursor_Result);
         Check
           (Cursor_Result = Cursor_Invalid_Wire,
            "cursor rejects payload tampering");

         Read
           (Home, First_Cursor (Home), 81, Items, Next, More, Tag,
            Generation, Window_Result);
         Check
           (Window_Result = Window_Invalid_Limit,
            "window rejects limit above hard maximum");

         --  Fill archives, then insert both below the oldest entry and in a
         --  gap above an archive's immutable page identity. Neither may
         --  violate the strictly descending page-link invariant.
         declare
            Gap : constant Delivery_Target :=
              User_Target (Other_User, Authored_Timeline);
            Position : Timeline_Cursor;
            Total : Natural := 0;
            Previous_Value : Natural := 1_001;
            Found_Old : Boolean := False;
            Recovered : Natural;
            Recovery : Journal_Recovery_Status;
         begin
            Recover_Journal (Gap, Recovered, Recovery);
            Check
              (Recovery in Journal_Recovery_Ready | Journal_Recovery_Empty,
               "old/gap journal initialized");
            for Value in 101 .. 181 loop
               Apply_Status_Item (Gap, Value);
            end loop;
            Apply_Status_Item (Gap, 1);
            Apply_Status_Item (Gap, 1_000);
            for Value in 900 .. 925 loop
               Apply_Status_Item (Gap, Value);
            end loop;
            Position := First_Cursor (Gap);
            for Page in 1 .. 10 loop
               Read
                 (Gap, Position, 80, Items, Next, More, Tag,
                  Generation, Window_Result);
               Check (Window_Result = Window_Read, "old/gap window readable");
               for Index in 1 .. Length (Items) loop
                  declare
                     Value : constant Natural := Stabbypossum_JSON.Get (Get (Items, Index), "value");
                  begin
                     Check (Value < Previous_Value, "old/gap strict entry order");
                     Previous_Value := Value;
                     Found_Old := Found_Old or else Value = 1;
                     Total := Total + 1;
                  end;
               end loop;
               exit when not More;
               Position := Next;
            end loop;
            Check (not More, "old/gap pagination terminates");
            Check (Total = 109 and then Found_Old, "old/gap all entries visible");
            Apply_Status_Item (Gap, 1, Delete_Operation);
         end;

         --  Authored is an independent user-owned read model.  Exercise a
         --  tombstone in its archived page, stale replay protection and a
         --  journal-only rebuild so accounts/:id/statuses needs no legacy
         --  index fallback.
         for Value in 101 .. 125 loop
            Apply_Status_Item (Authored, Value);
         end loop;
         declare
            Count : Natural;
            Count_Status : Live_Count_Status;
            Projection : Stabbypossum_JSON.Value := Projection_For (125);
            Mutation : Timeline_Mutation;
            Decode : Decode_Status;
            Applied : Apply_Status;
         begin
            Stabbypossum_JSON.Set_Field (Projection, "value", Integer'(126));
            Live_Count (Authored, Count, Count_Status);
            Check
              (Count_Status = Live_Count_Read and then Count = 25,
               "authored inserts increment live count");
            Create_Mutation
              (Authored, Upsert_Operation, Order_Key (125), Order_Key (600),
               "entry- 125", "object- 125", Digest (Projection),
               Status_Projection, Projection, Mutation, Decode);
            Check (Decode = Decode_OK, "authored update decodes");
            if Decode = Decode_OK then
               Apply (Authored, Mutation, Applied);
               Check (Applied = Mutation_Applied, "authored update applies");
            end if;
            Live_Count (Authored, Count, Count_Status);
            Check
              (Count_Status = Live_Count_Read and then Count = 25,
               "authored update preserves live count");
         end;
         Apply_Status_Item (Authored, 101, Delete_Operation);
         Apply_Status_Item
           (Authored, 101, Delete_Operation, Mutation_Replayed);
         declare
            Projection : constant Stabbypossum_JSON.Value := Projection_For (101);
            Mutation   : Timeline_Mutation;
            Decode     : Decode_Status;
            Applied    : Apply_Status;
            Records    : Natural;
            Journal_Status : Journal_Recovery_Status;
            Authored_Root : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Home_Root, "timeline-v1"),
                 "authored");
            JC : Journal_Cursor := First_Journal_Cursor (Authored);
            JN : Journal_Cursor;
            JMore : Boolean := True;
            Processed : Natural;
            Replay_Status : Journal_Replay_Status;
            Total : Natural := 0;
         begin
            Create_Mutation
              (Authored, Upsert_Operation, Order_Key (101), Order_Key (500),
               "entry- 101", "object- 101", Digest (Projection),
               Status_Projection, Projection, Mutation, Decode);
            Check (Decode = Decode_OK, "authored stale upsert decodes");
            if Decode = Decode_OK then
               Apply (Authored, Mutation, Applied);
               Check
                 (Applied = Mutation_Stale,
                  "authored stale upsert cannot resurrect tombstone");
            end if;
            Read
              (Authored, First_Cursor (Authored), 80, Items, Next, More,
               Tag, Generation, Window_Result);
            Check
              (Window_Result = Window_Read and then Length (Items) = 24,
               "authored window hides archived tombstone");
            declare
               URIs : Stabbypossum_JSON.Value;
               Query_More : Boolean;
               Query_Status :
                 Stabbypossum_Local_Timeline_Query.Query_Status;
               Deleted_Found : Boolean := False;
               Updated_Count : Natural := 0;
            begin
               Stabbypossum_Local_Timeline_Query.Read_URIs
                 (Target    => Authored,
                  Max_Items => 80,
                  URIs      => URIs,
                  Has_More  => Query_More,
                  Status    => Query_Status);
               for Index in 1 .. Length (URIs) loop
                  if Stabbypossum_JSON.Kind (Get (URIs, Index)) = Stabbypossum_JSON.String_Value
                    and then String'(Stabbypossum_JSON.Get (Get (URIs, Index))) = "object- 101"
                  then
                     Deleted_Found := True;
                  elsif Stabbypossum_JSON.Kind (Get (URIs, Index)) = Stabbypossum_JSON.String_Value
                    and then String'(Stabbypossum_JSON.Get (Get (URIs, Index))) = "object- 125"
                  then
                     Updated_Count := Updated_Count + 1;
                  end if;
               end loop;
               Check
                 (Query_Status = Stabbypossum_Local_Timeline_Query.Query_Read
                  and then Length (URIs) = 24
                  and then not Query_More
                  and then not Deleted_Found
                  and then Updated_Count = 1,
                  "URI query reflects edit once and omits authored tombstone");
               Stabbypossum_Local_Timeline_Query.Read_URIs
                 (Target    => Authored,
                  Max_Items => 5,
                  URIs      => URIs,
                  Has_More  => Query_More,
                  Status    => Query_Status);
               Check
                 (Query_Status = Stabbypossum_Local_Timeline_Query.Query_Read
                  and then Length (URIs) = 5
                  and then Query_More
                  and then Stabbypossum_JSON.Kind (Get (URIs, 1)) = Stabbypossum_JSON.String_Value
                  and then String'(Stabbypossum_JSON.Get (Get (URIs, 1))) = "object- 125",
                  "URI query is newest-first and reports truncation");
               Stabbypossum_Local_Timeline_Query.Read_URIs
                 (Target    => Authored,
                  Max_Items =>
                    Stabbypossum_Local_Timeline_Query.Max_Query_Items + 1,
                  URIs      => URIs,
                  Has_More  => Query_More,
                  Status    => Query_Status);
               Check
                 (Query_Status =
                    Stabbypossum_Local_Timeline_Query.Query_Bound_Exceeded,
                  "URI query rejects an unbounded request");
            end;
            declare
               Count : Natural;
               Count_Status : Live_Count_Status;
            begin
               Live_Count (Authored, Count, Count_Status);
               Check
                 (Count_Status = Live_Count_Read and then Count = 24,
                  "authored delete and replay decrement live count once");
            end;

            Ada.Directories.Delete_Tree (Authored_Root);
            Recover_Journal (Authored, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Ready and then Records = 27,
               "authored journal survives materialized view loss");
            while JMore loop
               Replay_Journal
                 (Authored, JC, 9, JN, JMore, Processed, Replay_Status);
               Check
                 (Replay_Status = Journal_Replayed,
                  "authored journal rebuild batch succeeds");
               Total := Total + Processed;
               JC := JN;
            end loop;
            Check (Total = 28, "authored rebuild replays every mutation");
            Read
              (Authored, First_Cursor (Authored), 80, Items, Next, More,
               Tag, Generation, Window_Result);
            Check
              (Window_Result = Window_Read and then Length (Items) = 24,
               "authored rebuild preserves delete and no-resurrection");
            declare
               Count : Natural;
               Count_Status : Live_Count_Status;
            begin
               Live_Count (Authored, Count, Count_Status);
               Check
                 (Count_Status = Live_Count_Read and then Count = 24,
                  "authored recovery reconstructs O(1) live count");
            end;
         end;

         for Value in 1 .. 45 loop
            Apply_Status_Item (Home, Value);
         end loop;
         for Value in 21 .. 25 loop
            Apply_Status_Item (Home, Value, Delete_Operation);
         end loop;

         Read
           (Home, First_Cursor (Home), 20, Items, Next, More, Tag,
            Generation, Window_Result);
         Check (Window_Result = Window_Read, "first window reads");
         Check (Length (Items) = 20, "first window contains twenty live items");
         Check (More, "first window exposes continuation");
         Check (Length (Tag) = 66, "window emits quoted SHA-256 ETag");
         Check (Generation > 0, "window exposes generation");
         if Length (Items) = 20 then
            Check
              (Integer'(Stabbypossum_JSON.Get (Get (Items, 1), "value")) = 45,
               "first window starts newest");
            Check
              (Integer'(Stabbypossum_JSON.Get (Get (Items, 20), "value")) = 26,
               "first window ends before tombstones");
         end if;
         Old_Tag := Tag;

         Encode_Cursor (Home, Secret, Next, Wire, Cursor_Result);
         Check (Cursor_Result = Cursor_Ready, "next cursor encodes");
         Decode_Cursor (Home, Secret, To_String (Wire), Decoded, Cursor_Result);
         Check (Cursor_Result = Cursor_Ready, "next cursor decodes");
         Read
           (Home, Decoded, 20, Items, Next, More, Tag,
            Generation, Window_Result);
         Check (Window_Result = Window_Read, "second window reads");
         Check
           (Length (Items) = 20,
            "second window fills through five tombstones and next page");
         if Length (Items) = 20 then
            Check
              (Integer'(Stabbypossum_JSON.Get (Get (Items, 1), "value")) = 20,
               "second window resumes strictly older");
            Check
              (Integer'(Stabbypossum_JSON.Get (Get (Items, 20), "value")) = 1,
               "second window reaches oldest live item");
         end if;
         Check (not More, "second window reaches end");
         Check (Tag /= Old_Tag, "different window has different ETag");

         Read
           (Home, First_Cursor (Other), 20, Items, Next, More, Tag,
            Generation, Window_Result);
         Check
           (Window_Result = Window_Invalid_Cursor,
            "typed cursor cannot cross owner target");

         declare
            Home_Timeline_Root : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Home_Root, "timeline-v1"), "home");
            Pages_Root : constant String :=
              Ada.Directories.Compose (Home_Timeline_Root, "pages");
            Head_Page : Stabbypossum_JSON.Value;
            Head_Status : Read_Status;
            Recovery_Result : Recovery_Status;
            Page_Count : Natural;
            Entry_Count : Natural;
            Removed : Natural;
            Head_ID : Unbounded_String;
            Head_Text : Unbounded_String;
         begin
            Read_Head (Home, Head_Page, Head_Status);
            Check (Head_Status = Page_Read, "head available for recovery test");
            if Head_Status = Page_Read then
               Head_ID := To_Unbounded_String
                 (String'(Stabbypossum_JSON.Get (Head_Page, "page_id")));
               Head_Text := To_Unbounded_String
                 (Write (Head_Page));
               Check
                 (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                    (Home_Root,
                     Ada.Directories.Compose
                       (Pages_Root,
                        "page-" & To_String (Head_ID) & ".json"),
                     To_String (Head_Text)),
                  "crash duplicate archive fixture created");
               Check
                 (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                    (Home_Root,
                     Ada.Directories.Compose
                       (Home_Timeline_Root, "head.json.tmp"),
                     "partial"),
                  "head temporary fixture created");
               Check
                 (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                    (Home_Root,
                     Ada.Directories.Compose
                       (Pages_Root,
                        "page-0000000000000099-000.json.tmp"),
                     "partial"),
                  "page temporary fixture created");
               Recover_Timeline
                 (Home, Page_Count, Entry_Count, Removed, Recovery_Result);
               Check
                 (Recovery_Result = Recovery_Ready,
                  "recovery accepts valid reachable chain");
               Check (Page_Count = 3, "recovery reports reachable pages");
               Check (Entry_Count = 45, "recovery reports all entries");
               Check
                 (Removed = 3,
                  "recovery removes only duplicate and temporary artifacts");

               declare
                  Orphan : constant String := Ada.Directories.Compose
                    (Pages_Root, "page-0000000000000030-000.json");
               begin
                  Check
                    (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                       (Home_Root, Orphan, To_String (Head_Text)),
                     "ambiguous orphan fixture created");
                  Recover_Timeline
                    (Home, Page_Count, Entry_Count, Removed, Recovery_Result);
                  Check
                    (Recovery_Result = Recovery_Corrupt,
                     "recovery fails closed on ambiguous orphan");
                  Check
                    (Stabbypossum_FS.Durable_Delete_Storage_File_Under
                       (Home_Root, Orphan),
                     "ambiguous orphan fixture removed");
               end;

               Recover_Timeline
                 (Home, Page_Count, Entry_Count, Removed, Recovery_Result);
               Check
                 (Recovery_Result = Recovery_Ready and then Removed = 0,
                  "repeated recovery is stable");
            end if;
         end;

         --  Item 5 lives in an archived page.  Its stable entry key is
         --  resolved from the recovered journal, not by scanning GET pages.
         declare
            Records : Natural;
            Journal_Status : Journal_Recovery_Status;
            Key : Unbounded_String;
            Lookup : Entry_Key_Lookup_Status;
            Delete_Mutation : Timeline_Mutation;
            Stale_Mutation : Timeline_Mutation;
            Decode : Decode_Status;
            Applied : Apply_Status;
            Empty : constant Stabbypossum_JSON.Value := Create_Object;
            Projection : constant Stabbypossum_JSON.Value := Projection_For (5);
         begin
            Recover_Journal (Home, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Ready and then Records = 50,
               "journal recovery validates all initial mutations");
            Find_Entry_Key (Home, "", "object- 5", Key, Lookup);
            Check
              (Lookup = Entry_Key_Found and then To_String (Key) = Order_Key (5),
               "object lookup finds target-local stable entry key");

            Create_Mutation
              (Home, Delete_Operation, To_String (Key), Order_Key (1_005),
               "entry- 5", "object- 5", "", Status_Projection, Empty,
               Delete_Mutation, Decode);
            Check (Decode = Decode_OK, "archived delete decodes");
            if Decode = Decode_OK then
               Apply (Home, Delete_Mutation, Applied);
               Check
                 (Applied = Mutation_Applied,
                  "delete replaces entry in archived page with tombstone");
               Apply (Home, Delete_Mutation, Applied);
               Check
                 (Applied = Mutation_Replayed,
                  "archived delete replay is idempotent");
            end if;

            Create_Mutation
              (Home, Upsert_Operation, Order_Key (5), Order_Key (500),
               "entry- 5", "object- 5", Digest (Projection),
               Status_Projection, Projection, Stale_Mutation, Decode);
            Check (Decode = Decode_OK, "stale archived upsert decodes");
            if Decode = Decode_OK then
               Apply (Home, Stale_Mutation, Applied);
               Check
                 (Applied = Mutation_Stale,
                  "stale upsert cannot resurrect archived tombstone");
            end if;

            Read
              (Home, First_Cursor (Home), 80, Items, Next, More, Tag,
               Generation, Window_Result);
            Check
              (Window_Result = Window_Read and then Length (Items) = 39,
               "window fills across archived tombstone without resurrection");
            Check (not More, "tombstone-filled full window reaches end");
         end;

         --  Destroy only the materialized read model.  The independent
         --  journal survives and bounded replay through Apply rebuilds it.
         declare
            Home_Timeline_Root : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Home_Root, "timeline-v1"), "home");
            Records : Natural;
            Journal_Status : Journal_Recovery_Status;
            Journal_Cursor_Value : Journal_Cursor :=
              First_Journal_Cursor (Home);
            Journal_Next : Journal_Cursor;
            Journal_More : Boolean := True;
            Processed : Natural;
            Replay_Status : Journal_Replay_Status;
            Total : Natural := 0;
            Page_Count : Natural;
            Entry_Count : Natural;
            Removed : Natural;
            Recovery_Result : Recovery_Status;
         begin
            Ada.Directories.Delete_Tree (Home_Timeline_Root);
            Recover_Journal (Home, Records, Journal_Status);
            Check
              (Journal_Status = Journal_Recovery_Ready and then Records = 51,
               "independent journal survives destroyed timeline");
            while Journal_More loop
               Replay_Journal
                 (Home, Journal_Cursor_Value, 17, Journal_Next,
                  Journal_More, Processed, Replay_Status);
               Check
                 (Replay_Status = Journal_Replayed,
                  "bounded journal replay window succeeds");
               Total := Total + Processed;
               Journal_Cursor_Value := Journal_Next;
            end loop;
            Check (Total = 52, "journal rebuild replays every mutation once");
            Recover_Timeline
              (Home, Page_Count, Entry_Count, Removed, Recovery_Result);
            Check
              (Recovery_Result = Recovery_Ready and then Entry_Count = 45,
               "rebuilt chain including tombstones recovers cleanly");
            Read
              (Home, First_Cursor (Home), 80, Items, Next, More, Tag,
               Generation, Window_Result);
            Check
              (Window_Result = Window_Read and then Length (Items) = 39,
               "rebuilt window preserves delete and no-resurrection state");
         end;

         --  Simulate a crash/failure after immutable journal publication but
         --  before any page can be written, then recover and replay.
         declare
            Crash_Root : constant String :=
              Ada.Directories.Compose (Root, "crash-user");
            Crash_User : Stabbypossum_Storage.User := (others => <>);
            Crash_Target : Delivery_Target;
            Timeline_Root : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Crash_Root, "timeline-v1"), "home");
            Head_Path : constant String :=
              Ada.Directories.Compose (Timeline_Root, "head.json");
            Mutation : Timeline_Mutation;
            Decode : Decode_Status;
            Applied : Apply_Status;
            Projection : constant Stabbypossum_JSON.Value := Projection_For (77);
            Records : Natural;
            Journal_Status : Journal_Recovery_Status;
            JC : Journal_Cursor;
            JN : Journal_Cursor;
            JMore : Boolean;
            Processed : Natural;
            Replay_Status : Journal_Replay_Status;
         begin
            Ada.Directories.Create_Path (Crash_Root);
            Crash_User.UID := To_Unbounded_String ("crash");
            Crash_User.Basedir := To_Unbounded_String (Crash_Root);
            Crash_Target := User_Target (Crash_User, Home_Timeline);
            Recover_Journal (Crash_Target, Records, Journal_Status);
            Ada.Directories.Create_Path (Head_Path);
            Create_Mutation
              (Crash_Target, Upsert_Operation, Order_Key (77), Order_Key (77),
               "entry-crash", "object-crash", Digest (Projection),
               Status_Projection, Projection, Mutation, Decode);
            Check (Decode = Decode_OK, "crash fixture mutation decodes");
            if Decode = Decode_OK then
               Apply (Crash_Target, Mutation, Applied);
               Check
                 (Applied = Timeline_IO_Error,
                  "page failure occurs after durable journal publication");
            end if;
            Ada.Directories.Delete_Tree (Head_Path);
            --  Recovery settles an interrupted mutation on sight (a648a01):
            --  nothing is left pending for a parent job that may never
            --  come back, and the same mutation applied again lands.
            Recover_Journal (Crash_Target, Records, Journal_Status);
            Check
              (Journal_Status in Journal_Recovery_Ready | Journal_Recovery_Empty
               and then Records = 0,
               "crash recovery settles the interrupted mutation (got "
               & Journal_Status'Image & ", records" & Records'Image & ")");
            Apply (Crash_Target, Mutation, Applied);
            Check
              (Applied = Mutation_Applied,
               "pending crash mutation resumes through ordinary Apply");
            Read
              (Crash_Target, First_Cursor (Crash_Target), 20,
               Items, Next, More, Tag, Generation, Window_Result);
            Check
              (Window_Result = Window_Read and then Length (Items) = 1,
               "crash-replayed projection is consumer-visible");

            declare
               Journal_Root : constant String :=
                 Ada.Directories.Compose
                   (Ada.Directories.Compose
                      (Crash_Root, "local-delivery-journal-v1"), "home");
               Temporary : constant String := Ada.Directories.Compose
                 (Journal_Root,
                  "mutation-0000000000000078-000-"
                  & String'(1 .. 64 => '0') & ".json.tmp");
               Unknown : constant String :=
                 Ada.Directories.Compose (Journal_Root, "unexpected.json");
               Key : Unbounded_String;
               Lookup : Entry_Key_Lookup_Status;
            begin
               Check
                 (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                    (Crash_Root, Temporary, "partial"),
                  "journal temporary crash artifact created");
               Recover_Journal (Crash_Target, Records, Journal_Status);
               Check
                 (Journal_Status = Journal_Recovery_Ready
                  and then Stabbypossum_FS.Exists_Under
                    (Crash_Root, Temporary),
                  "active recovery does not rescan retained journal files");
               Check
                 (Stabbypossum_FS.Durable_Delete_Storage_File_Under
                    (Crash_Root, Temporary),
                  "retained temporary fixture removed explicitly");
               Check
                 (Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                    (Crash_Root, Unknown, "unknown"),
                  "unknown journal artifact created");
               Recover_Journal (Crash_Target, Records, Journal_Status);
               Check
                 (Journal_Status = Journal_Recovery_Ready,
                  "active recovery remains a bounded point-state read");
               Find_Entry_Key
                 (Crash_Target, "entry-crash", "object-crash", Key, Lookup);
               Check
                 (Lookup = Entry_Key_Found,
                  "point lookup does not scan retained journal history");
               JC := First_Journal_Cursor (Crash_Target);
               Replay_Journal
                 (Crash_Target, JC, 1, JN, JMore, Processed, Replay_Status);
               Check
                 (Replay_Status = Journal_Replay_Corrupt,
                  "explicit journal replay fails closed on unknown file");
               Check
                 (Stabbypossum_FS.Durable_Delete_Storage_File_Under
                    (Crash_Root, Unknown),
                  "unknown journal fixture removed");
               Recover_Journal (Crash_Target, Records, Journal_Status);
               Check
                 (Journal_Status = Journal_Recovery_Ready,
                  "journal recovery becomes ready after external repair");
            end;
         end;

         for Value in 1 .. 3 loop
            Apply_Notification (Notifications, Value);
         end loop;
         Read
           (Notifications, First_Cursor (Notifications), 20,
            Items, Next, More, Tag, Generation, Window_Result);
         Check
           (Window_Result = Window_Read and then Length (Items) = 3,
            "notifications visible before clear");
         declare
            Clear_Result : Notification_Clear_Status;
         begin
            Clear_Notifications (Notifications, Clear_Result);
            Check
              (Clear_Result = Notifications_Cleared,
               "notification watermark advances");
            Clear_Notifications (Notifications, Clear_Result);
            Check
              (Clear_Result = Notifications_Already_Clear,
               "notification clear is idempotent");
         end;
         Read
           (Notifications, First_Cursor (Notifications), 20,
            Items, Next, More, Tag, Generation, Window_Result);
         Check
           (Window_Result = Window_Empty and then Length (Items) = 0,
            "watermark hides prior notifications");
         Apply_Notification (Notifications, 4);
         Read
           (Notifications, First_Cursor (Notifications), 20,
            Items, Next, More, Tag, Generation, Window_Result);
         Check
           (Window_Result = Window_Read and then Length (Items) = 1,
            "new notification remains visible after clear");
      end;
   exception
      when Error : others =>
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line
           ("FAIL: unexpected exception: " &
            Ada.Exceptions.Exception_Information (Error));
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("local delivery window self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("local delivery window self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Local_Delivery_Window_Selftest;
