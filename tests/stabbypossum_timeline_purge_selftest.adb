--  The days a user keeps posts: an entry is taken out by the purge once
--  the earlier of its post's date and the moment it came into Home is
--  older than the user's purge_days.  Every entry stored counts, shown in
--  the timeline's pages or not: the pages are removed here, and the old
--  entries still go.

with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Local_Delivery; use Stabbypossum_Local_Delivery;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Timeline_Purge_Selftest is
   use type Ada.Calendar.Time;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   --  Read once: a key read from the clock at every call changed when a
   --  second ticked between two calls meant to name the same moment.
   Now_Seconds : constant Long_Long_Integer :=
     Long_Long_Integer
       (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

   --  A queue id of the moment Days_Ago days ago, as entry keys are.
   function Key (Days_Ago : Natural; Sequence : Natural) return String is
      Micros : constant Long_Long_Integer :=
        (Now_Seconds - Long_Long_Integer (Days_Ago) * 86_400) * 1_000_000
        + Long_Long_Integer (Sequence);
      Image : constant String :=
        Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Micros), Ada.Strings.Both);
   begin
      return Ada.Strings.Fixed.Tail (Image, 16, '0') & "-000";
   end Key;

   Config : Stabbypossum_Server_Config.Server_Config;
   User   : Stabbypossum_Storage.User;

   function ISO (Days_Ago : Natural) return String is
     (Ada.Calendar.Formatting.Image
        (Ada.Calendar.Clock - Duration (Days_Ago) * 86_400.0)
      (1 .. 10) & "T00:00:00.000Z");

   procedure Put
     (Target : Delivery_Target; ID : String;
      Days_Ago, Post_Days_Ago, Sequence : Natural) is
      Projection : Stabbypossum_JSON.Value := Create_Object;
      Object     : Stabbypossum_JSON.Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      Set_Field (Projection, "id", ID);
      Set_Field (Projection, "uri", ID);
      Set_Field (Projection, "created_at", ISO (Post_Days_Ago));
      Set_Field (Object, "id", ID);
      Set_Field (Object, "type", "Note");
      Set_Field (Object, "attributedTo", "https://remote.example/users/bob");
      Set_Field (Object, "content", "old");
      Check (Stabbypossum_Storage.Overwrite_Object (Config, ID, Object),
             "store " & ID);
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Key (Days_Ago, Sequence),
         Mutation_Key    => Key (Days_Ago, Sequence),
         Entry_ID        => ID,
         Object_ID       => ID,
         Revision        => String'(GNAT.SHA256.Digest (Write (Projection))),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "decode " & ID);
      Apply (Target, Mutation, Applied);
      Check (Applied = Mutation_Applied, "apply " & ID & " " & Apply_Status'Image (Applied));
   end Put;

   function Deletes_Published (Base : String) return Natural is
      Count : Natural := 0;
      procedure Walk (Path : String) is
         Search : Ada.Directories.Search_Type;
         Item   : Ada.Directories.Directory_Entry_Type;
         use type Ada.Directories.File_Kind;
      begin
         Ada.Directories.Start_Search (Search, Path, "*");
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Ada.Directories.Simple_Name (Item);
            begin
               if Name /= "." and then Name /= ".." then
                  if Ada.Directories.Kind (Item) = Ada.Directories.Directory then
                     Walk (Ada.Directories.Full_Name (Item));
                  elsif Ada.Strings.Fixed.Index (Name, ".json") > 0 then
                     declare
                        F    : Ada.Text_IO.File_Type;
                        Line : Unbounded_String;
                     begin
                        Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Ada.Directories.Full_Name (Item));
                        while not Ada.Text_IO.End_Of_File (F) loop
                           Append (Line, Ada.Text_IO.Get_Line (F));
                        end loop;
                        Ada.Text_IO.Close (F);
                        if Ada.Strings.Fixed.Index (To_String (Line), """delete""") > 0 then
                           Count := Count + 1;
                        end if;
                     end;
                  end if;
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
      end Walk;
      Spool : constant String := Ada.Directories.Compose (Base, "spool");
   begin
      if Ada.Directories.Exists (Spool) then
         Walk (Spool);
      end if;
      return Count;
   end Deletes_Published;

   Base : constant String := Ada.Command_Line.Argument (1);
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   declare
      Password : Stabbypossum_Storage.Text;
   begin
      Check (Stabbypossum_Storage.Create_User (Config, "alice", Password),
             "create alice");
   end;
   Check (Stabbypossum_Storage.Open_User (Config, "alice", User), "open alice");
   declare
      Path : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "user.json");
      Data : Stabbypossum_JSON.Value;
      F    : Ada.Text_IO.File_Type;
      Raw  : Unbounded_String;
   begin
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Raw, Ada.Text_IO.Get_Line (F));
      end loop;
      Ada.Text_IO.Close (F);
      Data := Read (To_String (Raw));
      Set_Field (Data, "purge_days", Integer'(45));
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (F, Write (Data));
      Ada.Text_IO.Close (F);
   end;

   declare
      Home : constant Delivery_Target := User_Target (User, Home_Timeline);
      Records  : Natural;
      Recovery : Journal_Recovery_Status;
   begin
      Recover_Journal (Home, Records, Recovery);
      Put (Home, "https://remote.example/post/old", 50, 50, 1);
      Put (Home, "https://remote.example/post/fetched-late", 3, 60, 2);
      Put (Home, "https://remote.example/post/new", 3, 3, 3);
   end;
   --  The pages gone, the entries stay stored: what the purge must find.
   declare
      Pages : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "timeline-v1");
   begin
      if Ada.Directories.Exists (Pages) then
         Ada.Directories.Delete_Tree (Pages);
      end if;
   end;

   Check (Stabbypossum_Storage.Purge_All (Config), "purge completes");
   Check (Deletes_Published (Base) = 2,
          "the old entry and the old post are taken out, the new one kept:"
          & Natural'Image (Deletes_Published (Base)));

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("timeline purge selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Timeline_Purge_Selftest;
