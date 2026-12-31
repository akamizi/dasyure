--  The purge's object scan asks every timeline once, not once per object:
--  the set of objects the timelines hold, collected from one listing of
--  each, gives the same keep or delete for every stored object as asking
--  the timelines object by object did -- a live copy keeps its object, a
--  copy taken out does not, nor no copy; a cached webfinger answer goes,
--  an object without id or unreadable stays, and an unreadable account
--  keeps everything.  The collection lists each timeline once, the
--  objects asked afterwards list nothing, and the purge deletes exactly
--  the aged objects the old question called unused.

with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Containers;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;
with GNAT.OS_Lib;
with GNAT.SHA256;

with Dasyure_Gallery;
with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Local_Delivery; use Dasyure_Local_Delivery;
with Dasyure_Server_Config;
with Dasyure_Storage;

procedure Dasyure_Purge_References_Selftest is
   use type Ada.Calendar.Time;
   use type Ada.Containers.Count_Type;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Now_Seconds : constant Long_Long_Integer :=
     Long_Long_Integer
       (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

   function Key (Sequence : Natural) return String is
      Micros : constant Long_Long_Integer :=
        Now_Seconds * 1_000_000 + Long_Long_Integer (Sequence);
      Image : constant String :=
        Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Micros), Ada.Strings.Both);
   begin
      return Ada.Strings.Fixed.Tail (Image, 16, '0') & "-000";
   end Key;

   function ISO return String is
     (Ada.Calendar.Formatting.Image (Ada.Calendar.Clock) (1 .. 10)
      & "T00:00:00.000Z");

   Base   : constant String := Ada.Command_Line.Argument (1);
   Config : Dasyure_Server_Config.Server_Config;
   Sequence : Natural := 0;

   procedure Write_File (Path, Text : String) is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (File, Text);
      Ada.Text_IO.Close (File);
   end Write_File;

   procedure Store (ID : String) is
      Object : Dasyure_JSON.Value := Create_Object;
   begin
      Set_Field (Object, "id", ID);
      Set_Field (Object, "type", "Note");
      Set_Field (Object, "attributedTo", "https://remote.example/users/bob");
      Set_Field (Object, "content", "old");
      Check (Dasyure_Storage.Overwrite_Object (Config, ID, Object),
             "store " & ID);
   end Store;

   --  A live copy of ID in Target, then, with Take_Out, its deletion.
   procedure Put (Target : Delivery_Target; ID : String; Take_Out : Boolean := False) is
      Projection : Dasyure_JSON.Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
      Arrival    : constant String := Key (Sequence + 1);
   begin
      Sequence := Sequence + 2;
      Store (ID);
      Set_Field (Projection, "id", ID);
      Set_Field (Projection, "uri", ID);
      Set_Field (Projection, "created_at", ISO);
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Arrival,
         Mutation_Key    => Arrival,
         Entry_ID        => ID,
         Object_ID       => ID,
         Revision        => String'(GNAT.SHA256.Digest (Write (Projection))),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "decode " & ID);
      Apply (Target, Mutation, Applied);
      Check (Applied = Mutation_Applied, "apply " & ID);
      if Take_Out then
         Create_Mutation
           (Target          => Target,
            Operation       => Delete_Operation,
            Entry_Key       => Arrival,
            Mutation_Key    => Key (Sequence),
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => "",
            Projection_Type => Status_Projection,
            Projection      => Create_Object,
            Result          => Mutation,
            Status          => Decode);
         Check (Decode = Decode_OK, "decode delete " & ID);
         Apply (Target, Mutation, Applied);
         Check (Applied = Mutation_Applied, "apply delete " & ID);
      end if;
   end Put;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   function Stored_MD5s return Name_Vectors.Vector is
      Result : Name_Vectors.Vector;
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      Ada.Directories.Start_Search
        (Search, Base & "/object", "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Item);
         begin
            Result.Append (Name (Name'First .. Name'Last - 5));
         end;
      end loop;
      Ada.Directories.End_Search (Search);
      return Result;
   end Stored_MD5s;

   --  Both questions on every stored object; how many each keeps.
   procedure Compare (Label : String; Expect_Kept : Natural) is
      References : Dasyure_Storage.Object_References;
      Kept       : Natural := 0;
      Before, After_Collect : Natural;
   begin
      Before := Listings_Read;
      Dasyure_Storage.Collect_Object_References (Config, References);
      After_Collect := Listings_Read;
      Check (After_Collect - Before = 1 + 4 * 2,
             Label & ": one listing per timeline, federated and four per user:"
             & Natural'Image (After_Collect - Before));
      for MD5 of Stored_MD5s loop
         declare
            Old_Answer : constant Boolean :=
              Dasyure_Storage.Object_MD5_Referenced (Config, MD5);
            Between    : constant Natural := Listings_Read;
            New_Answer : constant Boolean :=
              Dasyure_Storage.Object_MD5_Referenced (Config, References, MD5);
         begin
            Check (Listings_Read = Between,
                   Label & ": the set answers without a listing " & MD5);
            Check (Old_Answer = New_Answer,
                   Label & ": same decision for " & MD5 & " old "
                   & Old_Answer'Image & " new " & New_Answer'Image);
            if New_Answer then
               Kept := Kept + 1;
            end if;
         end;
      end loop;
      Check (Kept = Expect_Kept,
             Label & ": kept" & Kept'Image & " of" & Stored_MD5s.Length'Image);
   end Compare;

   procedure Age_Objects is
      Ten_Days_Ago : constant GNAT.OS_Lib.OS_Time :=
        GNAT.OS_Lib.To_Ada (GNAT.OS_Lib.To_C (GNAT.OS_Lib.Current_Time) - 10 * 86_400);
   begin
      for MD5 of Stored_MD5s loop
         GNAT.OS_Lib.Set_File_Last_Modify_Time_Stamp
           (Base & "/object/" & MD5 & ".json", Ten_Days_Ago);
      end loop;
   end Age_Objects;

   Alice, Bob : Dasyure_Storage.User;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   declare
      Password : Dasyure_Storage.Text;
   begin
      Check (Dasyure_Storage.Create_User (Config, "alice", Password), "create alice");
      Check (Dasyure_Storage.Create_User (Config, "bob", Password), "create bob");
   end;
   Check (Dasyure_Storage.Open_User (Config, "alice", Alice), "open alice");
   Check (Dasyure_Storage.Open_User (Config, "bob", Bob), "open bob");
   --  The skeleton an interrupted creation leaves: not a user.
   Ada.Directories.Create_Path (Base & "/user/ghost/public");

   declare
      Federated : constant Delivery_Target := Federated_Target (Config);
      Alice_Home : constant Delivery_Target := User_Target (Alice, Home_Timeline);
      Bob_Home : constant Delivery_Target := User_Target (Bob, Home_Timeline);
      Bob_Groups : constant Delivery_Target := User_Target (Bob, Groups_Timeline);
      Records  : Natural;
      Recovery : Journal_Recovery_Status;
   begin
      Recover_Journal (Federated, Records, Recovery);
      Recover_Journal (Alice_Home, Records, Recovery);
      Recover_Journal (Bob_Home, Records, Recovery);
      Recover_Journal (Bob_Groups, Records, Recovery);
      Put (Federated, "https://remote.example/post/federated");
      Put (Alice_Home, "https://remote.example/post/alice");
      Put (Alice_Home, "https://remote.example/post/alice-taken-out", Take_Out => True);
      Put (Bob_Home, "https://remote.example/post/bob");
      Put (Bob_Groups, "https://remote.example/post/group");
      Put (Bob_Home, "https://remote.example/post/both");
      Put (Federated, "https://remote.example/post/both");
   end;
   for I in 1 .. 5 loop
      Store ("https://remote.example/post/unused-" & Ada.Strings.Fixed.Trim (I'Image, Ada.Strings.Both));
   end loop;
   Write_File (Base & "/object/" & GNAT.MD5.Digest ("webfinger:someone@remote.example") & ".json",
               "{""subject"":""acct:someone@remote.example"",""links"":[]}");
   Write_File (Base & "/object/" & GNAT.MD5.Digest ("no-id") & ".json",
               "{""type"":""Note""}");
   Write_File (Base & "/object/" & GNAT.MD5.Digest ("broken") & ".json", "{ not json");

   --  Kept: federated, alice, bob, group, both, no-id, broken.  Not kept:
   --  the copy taken out, the five unused, the webfinger answer.
   Compare ("timelines", 7);

   --  The purge itself deletes the aged objects the old question finds
   --  unused, and only those.
   declare
      Keep : Name_Vectors.Vector;
   begin
      for MD5 of Stored_MD5s loop
         if Dasyure_Storage.Object_MD5_Referenced (Config, MD5) then
            Keep.Append (MD5);
         end if;
      end loop;
      Age_Objects;
      Check (Dasyure_Storage.Purge_All (Config), "purge completes");
      declare
         Left : constant Name_Vectors.Vector := Stored_MD5s;
      begin
         Check (Left.Length = Keep.Length,
                "the purge kept" & Left.Length'Image & ", expected" & Keep.Length'Image);
         for MD5 of Keep loop
            Check (Left.Contains (MD5), "the purge kept " & MD5);
         end loop;
      end;
   end;

   --  A post chosen for a gallery is kept, in no timeline as it is, until
   --  it is taken out of it; deleted from the server, it leaves it.
   declare
      ID   : constant String := "https://remote.example/post/chosen";
      Kept : constant Natural := Natural (Stored_MD5s.Length);
      function Chosen return Boolean is
        (Dasyure_Gallery.Contains (Config, "alice", ID));
      function Stored return Boolean is
        (Stored_MD5s.Contains (GNAT.MD5.Digest (ID)));
   begin
      Store (ID);
      Check (Dasyure_Gallery.Add (Config, "alice", ID, 1_000, Now_Seconds),
             "choose a post");
      Compare ("chosen for the gallery", Kept + 1);
      Age_Objects;
      Check (Dasyure_Storage.Purge_All (Config), "purge with a chosen post");
      Check (Stored, "a chosen post is kept");

      Check (Dasyure_Gallery.Remove (Config, "alice", ID), "take it out");
      Store (ID);
      Compare ("no longer chosen", Kept);
      Age_Objects;
      Check (Dasyure_Storage.Purge_All (Config), "purge without it");
      Check (not Stored, "a post taken out of the gallery goes");

      Store (ID);
      Check (Dasyure_Gallery.Add (Config, "alice", ID, 1_000, Now_Seconds),
             "choose it again");
      Check (Dasyure_Storage.Delete_User_Copies (Alice, ID),
             "delete the user's copies");
      Check (not Chosen, "erased from the server, it leaves the gallery");

      Check (Dasyure_Gallery.Add (Config, "alice", ID, 1_000, Now_Seconds),
             "choose it once more");
      Check (Dasyure_Storage.Delete_Timeline_Object (Config, Alice, ID),
             "delete it from the timeline");
      Check (not Chosen, "deleted from the timeline, it leaves the gallery");
      Check (not Stored, "and nothing keeps it");
   end;

   --  An account that cannot be read: nothing can be proven unused.
   for I in 6 .. 8 loop
      Store ("https://remote.example/post/unused-" & Ada.Strings.Fixed.Trim (I'Image, Ada.Strings.Both));
   end loop;
   Write_File (Base & "/user/carol/user.json", "{ not json");
   declare
      References : Dasyure_Storage.Object_References;
   begin
      Dasyure_Storage.Collect_Object_References (Config, References);
      Check (not References.Complete, "an unreadable account makes the set incomplete");
      for MD5 of Stored_MD5s loop
         Check (Dasyure_Storage.Object_MD5_Referenced (Config, MD5)
                = Dasyure_Storage.Object_MD5_Referenced (Config, References, MD5),
                "unreadable account: same decision for " & MD5);
         Check (Dasyure_Storage.Object_MD5_Referenced (Config, References, MD5),
                "unreadable account keeps " & MD5);
      end loop;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("purge references selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Purge_References_Selftest;
