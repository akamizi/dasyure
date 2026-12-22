with Ada.Calendar;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Containers.Vectors;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with Dasyure_FS;
with Dasyure_Log;
with Dasyure_Policy_Levels;
with Dasyure_Remote_Policy_Rows;
with Dasyure_Spool_Helpers;
with Dasyure_URL_Helpers;

package body Dasyure_Audience is

   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Dasyure_Policy_Levels.Level;
   use type Dasyure_JSON.Value_Kind;

   package Host_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (String, Ada.Strings.Hash, "=");

   Active_Dir : constant String := "active";
   New_Dir    : constant String := "new";
   Failed_Dir : constant String := "failed";

   function Root (Config : Dasyure_Server_Config.Server_Config)
     return String is (To_String (Config.Basedir) & "/audience");

   --  The host as a file name: lower case letters, digits, dots and
   --  dashes, or "" for anything else.
   function Host_Of (URL : String) return String is
      Host : constant String := Dasyure_URL_Helpers.Normalize_Host
        (Dasyure_URL_Helpers.Hostname_From_URL (URL));
   begin
      if Host'Length = 0 or else Host'Length > 253
        or else Host (Host'First) = '.'
      then
         return "";
      end if;
      for C of Host loop
         if C not in 'a' .. 'z' | '0' .. '9' | '.' | '-' then
            return "";
         end if;
      end loop;
      return Host;
   end Host_Of;

   procedure Fail (Event, Host : String) is
   begin
      Dasyure_Log.Error_XULF
        (Context => "audience", Event => Event, Reason => "storage-failed",
         File => "src/storage/dasyure_audience.adb", Line => 1,
         Site => "xulf-2d7b9e40-6c15-4a83-b2f1-9e0a5c37d814",
         Extra => Dasyure_Log.Field ("host", Host)
           & Dasyure_Log.Field ("retry", "next-time"),
         Required_Fields => "host,retry");
   end Fail;

   function Where (Config : Dasyure_Server_Config.Server_Config;
                   Host   : String) return String
   is
      Base : constant String := Root (Config);
   begin
      if Dasyure_FS.Exists_Under (Base, Base & "/" & Active_Dir & "/" & Host) then
         return Active_Dir;
      elsif Dasyure_FS.Exists_Under (Base, Base & "/" & New_Dir & "/" & Host) then
         return New_Dir;
      elsif Dasyure_FS.Exists_Under (Base, Base & "/" & Failed_Dir & "/" & Host) then
         return Failed_Dir;
      end if;
      return "";
   end Where;

   --  A file of Dir, with the time it was written.
   type Entry_Info is record
      Name : Unbounded_String;
      Time : Ada.Calendar.Time;
   end record;

   function Older (Left, Right : Entry_Info) return Boolean is
     (Left.Time < Right.Time);

   package Entry_Vectors is new Ada.Containers.Vectors (Positive, Entry_Info);
   package Entry_Sort is new Entry_Vectors.Generic_Sorting (Older);

   --  The files of Dir, oldest first.  False when the listing failed.
   function List
     (Config : Dasyure_Server_Config.Server_Config;
      Dir    : String;
      Items  : out Entry_Vectors.Vector) return Boolean
   is
      Base : constant String := Root (Config);
      Found : Entry_Vectors.Vector;
      procedure Add (Name : String) is
      begin
         Found.Append
           (Entry_Info'(Name => To_Unbounded_String (Name),
                        Time => Dasyure_FS.Modification_Time
                          (Base & "/" & Dir & "/" & Name)));
      exception
         --  Gone since it was listed: another step moved it.  Still
         --  there and unreadable is a failure, said.
         when others =>
            if Dasyure_FS.Exists_Under
              (Base, Base & "/" & Dir & "/" & Name)
            then
               Fail ("stat-failed", Name);
            end if;
      end Add;
      OK : Boolean;
   begin
      Dasyure_FS.Create_Path (Base & "/" & Dir);
      OK := Dasyure_FS.Scan_Names_Under (Base & "/" & Dir, Add'Access);
      Entry_Sort.Sort (Found);
      Items := Found;
      return OK;
   exception
      when others =>
         Items := Entry_Vectors.Empty_Vector;
         return False;
   end List;

   --  Past Known_Max servers met, the one that failed longest ago goes
   --  first, then the one met longest ago.
   procedure Keep_Known_Max
     (Config : Dasyure_Server_Config.Server_Config)
   is
      New_Items, Failed_Items : Entry_Vectors.Vector;
      Total : Natural;
   begin
      if not List (Config, New_Dir, New_Items)
        or else not List (Config, Failed_Dir, Failed_Items)
      then
         Fail ("known-list-failed", "");
         return;
      end if;
      Total := Natural (New_Items.Length) + Natural (Failed_Items.Length);
      for Item of Failed_Items loop
         exit when Total < Known_Max;
         if Dasyure_FS.Delete_File_Under
              (Root (Config), Root (Config) & "/" & Failed_Dir & "/" & To_String (Item.Name))
         then
            Total := Total - 1;
         elsif Dasyure_FS.Exists_Under
           (Root (Config),
            Root (Config) & "/" & Failed_Dir & "/" & To_String (Item.Name))
         then
            Fail ("evict-failed", To_String (Item.Name));
         end if;
      end loop;
      for Item of New_Items loop
         exit when Total < Known_Max;
         if Dasyure_FS.Delete_File_Under
              (Root (Config), Root (Config) & "/" & New_Dir & "/" & To_String (Item.Name))
         then
            Total := Total - 1;
         elsif Dasyure_FS.Exists_Under
           (Root (Config),
            Root (Config) & "/" & New_Dir & "/" & To_String (Item.Name))
         then
            Fail ("evict-failed", To_String (Item.Name));
         end if;
      end loop;
   end Keep_Known_Max;

   procedure Meet
     (Config       : Dasyure_Server_Config.Server_Config;
      Fetched      : String;
      Actor        : String;
      Shared_Inbox : String)
   is
      Host : constant String := Host_Of (Shared_Inbox);
   begin
      if Host = ""
        or else Host /= Host_Of (Fetched)
        or else Host /= Host_Of (Actor)
        or else Host = Host_Of (To_String (Config.Baseurl))
        or else Where (Config, Host) /= ""
      then
         return;
      end if;
      Dasyure_FS.Create_Path (Root (Config) & "/" & New_Dir);
      if not Dasyure_FS.Write_Text_File_Under
          (Root (Config), Root (Config) & "/" & New_Dir & "/" & Host, Shared_Inbox,
           Overwrite => False)
        and then Where (Config, Host) = ""
      then
         Fail ("meet-failed", Host);
      end if;
   exception
      when others =>
         Fail ("meet-failed", Host);
   end Meet;

   function Count (Config : Dasyure_Server_Config.Server_Config;
                   Dir    : String) return Natural
   is
      N : Natural := 0;
      procedure One (Name : String) is
         pragma Unreferenced (Name);
      begin
         N := N + 1;
      end One;
   begin
      Dasyure_FS.Create_Path (Root (Config) & "/" & Dir);
      if not Dasyure_FS.Scan_Names_Under
          (Root (Config) & "/" & Dir, One'Access)
      then
         --  Unknown is full: nobody is moved in until it can be read.
         Fail ("count-failed", Dir);
         return Natural'Last;
      end if;
      return N;
   end Count;

   procedure Note_Answer
     (Config   : Dasyure_Server_Config.Server_Config;
      Inbox    : String;
      Accepted : Boolean)
   is
      Host : constant String := Host_Of (Inbox);
      Base : constant String := Root (Config);
      Dir  : constant String := (if Host = "" then "" else Where (Config, Host));
   begin
      if Dir = "" then
         return;
      elsif Accepted then
         if Dir /= Active_Dir and then Count (Config, Active_Dir) < Active_Max
         then
            Dasyure_FS.Create_Path (Base & "/" & Active_Dir);
            --  Gone in between (door 0 trimmed the known) is no failure:
            --  the server is met again at its next actor.
            if not Dasyure_FS.Rename_Under
                (Base, Base & "/" & Dir & "/" & Host, Base & "/" & Active_Dir & "/" & Host)
              and then Where (Config, Host) /= ""
            then
               Fail ("activate-failed", Host);
            end if;
         end if;
      else
         --  Written again, not renamed: the file's time is when it
         --  failed, and the next turn of failed/ goes by it.
         Dasyure_FS.Create_Path (Base & "/" & Failed_Dir);
         if Dasyure_FS.Write_Text_File_Under
             (Base, Base & "/" & Failed_Dir & "/" & Host, Inbox, Overwrite => True)
         then
            if Dir /= Failed_Dir
              and then not Dasyure_FS.Delete_File_Under
                (Base, Base & "/" & Dir & "/" & Host)
            then
               Fail ("deactivate-failed", Host);
            end if;
         else
            Fail ("deactivate-failed", Host);
         end if;
      end if;
   exception
      when others =>
         Fail ("answer-failed", Host);
   end Note_Answer;

   function Host (URL : String) return String renames Host_Of;

   function Recipients
     (Config  : Dasyure_Server_Config.Server_Config;
      Reached : Dasyure_JSON.Value;
      Door    : Integer := -1) return Dasyure_JSON.Value
   is
      Base : constant String := Root (Config);
      Own : constant String := Host_Of (To_String (Config.Baseurl));
      Table : constant String :=
        Dasyure_Remote_Policy_Rows.Instance_Table
          (To_String (Config.Basedir));
      Result : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Chosen : Natural := 0;
      Skip : Host_Sets.Set;

      function Barred (Host : String) return Boolean is
         Item : Dasyure_Remote_Policy_Rows.Row;
      begin
         return Dasyure_Remote_Policy_Rows.Active
             (To_String (Config.Basedir), Table, Host, Item)
           and then Item.Level = Dasyure_Policy_Levels.None;
      end Barred;

      procedure Take (Dir : String) is
         Items : Entry_Vectors.Vector;
      begin
         if Chosen >= Active_Max then
            return;
         end if;
         if not List (Config, Dir, Items) then
            Fail ("list-failed", Dir);
         end if;
         for Item of Items loop
            exit when Chosen >= Active_Max;
            declare
               Host : constant String := To_String (Item.Name);
            begin
               if Host_Of ("https://" & Host) = Host
                 and then Host /= Own
                 and then not Skip.Contains (Host)
               then
                  --  Once, even if a race left it in two folders.
                  Skip.Include (Host);
                  Chosen := Chosen + 1;
                  if Door < 0
                    or else Integer (Dasyure_Spool_Helpers.V2_Lane_Of_Host
                                       (Host)) / 2 = Door
                  then
                     declare
                        Inbox : constant String :=
                          Dasyure_FS.Read_Text_File_Under
                            (Base, Base & "/" & Dir & "/" & Host);
                     begin
                        if Host_Of (Inbox) = Host and then not Barred (Host)
                        then
                           Dasyure_JSON.Append
                             (Result, Dasyure_JSON.Create (Inbox));
                        end if;
                     end;
                  end if;
               end if;
            exception
               --  Gone since it was listed is no failure; still there
               --  and unreadable is.
               when others =>
                  if Dasyure_FS.Exists_Under
                    (Base, Base & "/" & Dir & "/" & To_String (Item.Name))
                  then
                     Fail ("read-failed", To_String (Item.Name));
                  end if;
            end;
         end loop;
      end Take;
   begin
      if Door <= 0 then
         Keep_Known_Max (Config);
      end if;
      for I in 1 .. Dasyure_JSON.Length (Reached) loop
         declare
            Item : constant Dasyure_JSON.Value :=
              Dasyure_JSON.Element (Reached, I);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
               Skip.Include (Dasyure_JSON.Get (Item));
            end if;
         end;
      end loop;
      Take (Active_Dir);
      Take (New_Dir);
      Take (Failed_Dir);
      return Result;
   end Recipients;

end Dasyure_Audience;
