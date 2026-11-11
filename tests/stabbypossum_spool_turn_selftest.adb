--  One worker walks every partition of the local folder.  A Home with
--  forty purge deletes waiting does not hold another user's Home: one
--  pass takes the other's only job, and a turn of the first, not all of
--  it.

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
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Queue;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Spool_V2_Runtime;
with Stabbypossum_Spool_Validator;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Storage;

procedure Stabbypossum_Spool_Turn_Selftest is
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

   --  Purge deletes still waiting in a local folder under Base.
   function Deletes_Waiting (Base : String) return Natural is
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
                  elsif Ada.Strings.Fixed.Index (Name, ".json") > 0
                    and then Ada.Strings.Fixed.Index
                      (Ada.Directories.Full_Name (Item), "/local/") > 0
                  then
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
      Spool : constant String := Base;
   begin
      if Ada.Directories.Exists (Spool) then
         Walk (Spool);
      end if;
      return Count;
   end Deletes_Waiting;

   procedure Make_User (UID : String; Old_Entries : Positive) is
      User     : Stabbypossum_Storage.User;
      Password : Stabbypossum_Storage.Text;
      Path     : Unbounded_String;
      Data     : Stabbypossum_JSON.Value;
      F        : Ada.Text_IO.File_Type;
      Raw      : Unbounded_String;
   begin
      Check (Stabbypossum_Storage.Create_User (Config, UID, Password), "create " & UID);
      Check (Stabbypossum_Storage.Open_User (Config, UID, User), "open " & UID);
      Path := To_Unbounded_String
        (Ada.Directories.Compose (To_String (User.Basedir), "user.json"));
      Ada.Text_IO.Open (F, Ada.Text_IO.In_File, To_String (Path));
      while not Ada.Text_IO.End_Of_File (F) loop
         Append (Raw, Ada.Text_IO.Get_Line (F));
      end loop;
      Ada.Text_IO.Close (F);
      Data := Read (To_String (Raw));
      Set_Field (Data, "purge_days", Integer'(45));
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, To_String (Path));
      Ada.Text_IO.Put (F, Write (Data));
      Ada.Text_IO.Close (F);
      declare
         Home     : constant Delivery_Target := User_Target (User, Home_Timeline);
         Records  : Natural;
         Recovery : Journal_Recovery_Status;
      begin
         Recover_Journal (Home, Records, Recovery);
         for N in 1 .. Old_Entries loop
            Put (Home, "https://remote.example/" & UID & "/post/"
                 & Ada.Strings.Fixed.Trim (Positive'Image (N), Ada.Strings.Both),
                 50, 50, N);
         end loop;
      end;
   end Make_User;

   Base : constant String := Ada.Command_Line.Argument (1);

   Before, After : Natural;
   Processed     : Natural;
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   Make_User ("alice", 40);
   Make_User ("bob", 1);
   Check (Stabbypossum_Storage.Purge_All (Config), "purge completes");
   --  The deletes enter by tmp: route and validate them as the folders'
   --  threads do, and let ready hand them to local.
   declare
      Router    : Stabbypossum_Sanitizer_Session.Session;
      Cycle     : Stabbypossum_Sanitizer_Session.Cycle_Status;
      Validated : Stabbypossum_Spool_Validator.Validator_Result;
   begin
      Stabbypossum_Sanitizer_Session.Open
        (Router, Base, Stabbypossum_Spool_V2_Runtime.Generation);
      for Pass in 1 .. 200 loop
         Stabbypossum_Sanitizer_Session.Route_One
           (Router, Config, Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds, Cycle);
         Stabbypossum_Sanitizer_Session.Validate_One
           (Router, Config, Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
            Cycle, Validated);
      end loop;
      --  A pass of ready hands on a turn; one that ends at the turn
      --  says there is more, so the loop ends when ready is empty.
      while Stabbypossum_Queue.Process_Users (Config, Stabbypossum_Spool_Helpers.V2_Ready) > 0 loop
         null;
      end loop;
   end;
   Before := Deletes_Waiting (Ada.Directories.Compose (Base, "spool"));
   Check (Before = 41, "41 deletes wait in the local folder:" & Natural'Image (Before));
   Processed := Stabbypossum_Queue.Process_Users (Config, Stabbypossum_Spool_Helpers.V2_Local);
   After := Deletes_Waiting (Ada.Directories.Compose (Base, "spool"));
   --  One pass: bob's one job and a turn of alice's, not alice's forty.
   Check (Before - After = 17,
          "one pass takes a turn of each Home:" & Natural'Image (Before - After)
          & " processed" & Natural'Image (Processed));

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool turn selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_Turn_Selftest;
