with Ada.Calendar;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Dasyure_Block_Rules;
with Dasyure_FS;
with Dasyure_Local_Delivery;
with Dasyure_Log;
with Dasyure_Storage;

package body Dasyure_Federated_View is

   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   package Time_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, Ada.Calendar.Time);

   Folder : constant String := "federated-view";

   --  A ceiling on the active users remembered between passes; an
   --  attacker naming many accounts cannot grow the map without bound.
   Max_Active : constant := 256;

   --  Requests and logouts come from the HTTP tasks; the worker reads.
   protected Registry is
      procedure Touch (UID : String; Now : Ada.Calendar.Time);
      procedure Forget (UID : String);
      function Active (Now : Ada.Calendar.Time) return Key_Vectors.Vector;
   private
      Seen : Time_Maps.Map;
   end Registry;

   protected body Registry is
      procedure Touch (UID : String; Now : Ada.Calendar.Time) is
         Stale      : Key_Vectors.Vector;
         Oldest_Pos : Time_Maps.Cursor;
      begin
         if Seen.Contains (UID) then
            Seen.Replace (UID, Now);
            return;
         end if;
         if Natural (Seen.Length) >= Max_Active then
            for Position in Seen.Iterate loop
               if Now - Time_Maps.Element (Position) > Active_For then
                  Stale.Append (Time_Maps.Key (Position));
               end if;
            end loop;
            for Index in 1 .. Natural (Stale.Length) loop
               Seen.Exclude (Stale.Element (Index));
            end loop;
         end if;
         if Natural (Seen.Length) >= Max_Active then
            Oldest_Pos := Seen.First;
            for Position in Seen.Iterate loop
               if Time_Maps.Element (Position)
                 < Time_Maps.Element (Oldest_Pos)
               then
                  Oldest_Pos := Position;
               end if;
            end loop;
            Seen.Exclude (Time_Maps.Key (Oldest_Pos));
         end if;
         Seen.Include (UID, Now);
      end Touch;

      procedure Forget (UID : String) is
      begin
         Seen.Exclude (UID);
      end Forget;

      function Active (Now : Ada.Calendar.Time) return Key_Vectors.Vector is
         Result : Key_Vectors.Vector;
      begin
         for Position in Seen.Iterate loop
            if Now - Time_Maps.Element (Position) <= Active_For then
               Result.Append (Time_Maps.Key (Position));
            end if;
         end loop;
         return Result;
      end Active;
   end Registry;

   procedure Touch (UID : String) is
   begin
      if UID /= "" then
         Registry.Touch (UID, Ada.Calendar.Clock);
      end if;
   end Touch;

   procedure Forget (UID : String) is
   begin
      if UID /= "" then
         Registry.Forget (UID);
      end if;
   end Forget;

   function User_Dir
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "user"), UID));

   --  The name of an entry's mark: the id it is served with.
   function Key (Item : Dasyure_JSON.Value) return String is
     (GNAT.MD5.Digest (Dasyure_JSON.String_Field (Item, "id")));

   --  The folder of UID's marks, and the path of one: absolute, as the
   --  _Under calls want them.
   function View_Dir
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String is
     (Ada.Directories.Compose (User_Dir (Config, UID), Folder));

   function Mark_Path
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Name   : String) return String is
     (Ada.Directories.Compose (View_Dir (Config, UID), Name));

   function Marked
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Item   : Dasyure_JSON.Value) return Boolean is
   begin
      return UID /= ""
        and then Dasyure_JSON.String_Field (Item, "id") /= ""
        and then Dasyure_FS.Exists_Under
          (View_Dir (Config, UID), Mark_Path (Config, UID, Key (Item)));
   exception
      when others =>
         return False;
   end Marked;

   --  Room past the timeline's length for entries a Delete took out, so
   --  that the oldest live ones keep their marks.
   Slack : constant := 64;

   procedure Failed (UID, Reason : String; Extra : String := "") is
   begin
      Dasyure_Log.Error_XULF
        (Context => "federated-view",
         Event   => "update-failed",
         Reason  => Reason,
         File    => "src/storage/dasyure_federated_view.adb",
         Line    => 1,
         Site    => "xulf-6b2e9d41-3f7a-4c58-a1e0-8d5c2b9f4e73",
         Extra   =>
           Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
           & Extra
           & Dasyure_Log.Field ("retry", "next-pass"),
         Required_Fields => "uid,retry");
   end Failed;

   --  When the user's rows last changed: the folder of their table.
   function Stamp_Of
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Ada.Calendar.Time
   is
      Table : constant String :=
        Ada.Directories.Compose (User_Dir (Config, UID), "policy");
   begin
      if Dasyure_FS.Exists (Table) then
         return Dasyure_FS.Modification_Time (Table);
      end if;
      return Ada.Calendar.Time_Of (1970, 1, 1);
   end Stamp_Of;

   --  Every mark of UID removed, before the view is built again.
   function Clear
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean
   is
      Root : constant String := View_Dir (Config, UID);
      All_OK : Boolean := True;

      procedure One (Name : String) is
      begin
         if not Dasyure_FS.Delete_File_Under
           (Root, Ada.Directories.Compose (Root, Name))
         then
            All_OK := False;
         end if;
      end One;
   begin
      if not Dasyure_FS.Exists (Root) then
         return True;
      end if;
      return Dasyure_FS.Scan_Names_Under (Root, One'Access) and then All_OK;
   end Clear;

   procedure Update
     (Config : Dasyure_Server_Config.Server_Config;
      Known  : in out Views)
   is
      States   : State_Maps.Map renames Known.States;
      Now      : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      Users    : constant Key_Vectors.Vector := Registry.Active (Now);
      Target   : constant Dasyure_Local_Delivery.Delivery_Target :=
        Dasyure_Local_Delivery.Federated_Target (Config);
      Complete : Boolean;
      Names    : constant Dasyure_Local_Delivery.Live_Name_Array :=
        (if Users.Is_Empty
         then Dasyure_Local_Delivery.Live_Name_Array'(1 .. 0 => <>)
         else Dasyure_Local_Delivery.Live_Names (Target, Complete));
      Newest   : constant String :=
        (if Names'Length = 0 then ""
         else To_String (Names (Names'First).Arrival)
              & To_String (Names (Names'First).Object_MD5));
      Readers  : Key_Vectors.Vector;   --  the users walking this pass
      Locals   : array (1 .. Natural (Users.Length))
        of Dasyure_Storage.User;
   begin
      if Users.Is_Empty then
         return;
      elsif not Complete then
         Failed ("", "federated-timeline-unreadable");
         return;
      end if;

      --  Who has something to do: a view not built or whose rows
      --  changed starts over; one behind the timeline catches up.
      for Index in 1 .. Natural (Users.Length) loop
         declare
            UID   : constant String := Users (Index);
            State : View_State;
            Stamp : Ada.Calendar.Time;
         begin
            if not Dasyure_Storage.Open_User (Config, UID, Locals (Index))
            then
               goto Next;
            end if;
            if States.Contains (UID) then
               State := States (UID);
            end if;
            Stamp := Stamp_Of (Config, UID);
            if not State.Built or else Stamp /= State.Stamp then
               if not Clear (Config, UID) then
                  Failed (UID, "marks-not-cleared");
                  goto Next;
               end if;
               --  A second build with the stamp of the first confirms it;
               --  any other build is confirmed by the next pass.  The
               --  folder's time is the file server's, so it is compared
               --  only with itself, never with this clock.
               State :=
                 (Stamp   => Stamp,
                  Recheck => not (State.Recheck and then Stamp = State.Stamp),
                  others  => <>);
            end if;
            State.Walking := State.Newest /= Newest or else not State.Built;
            State.Found.Clear;
            States.Include (UID, State);
            if State.Walking then
               Readers.Append (UID);
            end if;
         end;
         <<Next>>
      end loop;

      if Readers.Is_Empty then
         return;
      end if;

      --  The timeline read once for all of them, newest first, until
      --  each has reached what it saw last time.
      declare
         Cursor   : Dasyure_Local_Delivery.Timeline_Cursor :=
           Dasyure_Local_Delivery.First_Cursor (Target);
         Items    : Dasyure_JSON.Value;
         Next     : Dasyure_Local_Delivery.Timeline_Cursor;
         Has_More : Boolean := True;
         ETag     : Unbounded_String;
         Gen      : Natural;
         Status   : Dasyure_Local_Delivery.Window_Status;
         Pending  : Natural := Natural (Readers.Length);
         use type Dasyure_Local_Delivery.Window_Status;

         function Local_Of (UID : String) return Dasyure_Storage.User is
         begin
            for Index in 1 .. Natural (Users.Length) loop
               if Users (Index) = UID then
                  return Locals (Index);
               end if;
            end loop;
            raise Program_Error;
         end Local_Of;

         procedure Mark (UID : String; Item : Dasyure_JSON.Value) is
            use Dasyure_JSON;
            Reader : constant Dasyure_Storage.User := Local_Of (UID);
            Author : constant String :=
              String_Field (Object_Field (Item, "account"), "uri");
            Booster : constant String :=
              String_Field
                (Object_Field (Object_Field (Item, "reblog"), "account"),
                 "uri");
            Home : constant String := User_Dir (Config, UID);
            Root : constant String := View_Dir (Config, UID);
         begin
            if Dasyure_Block_Rules.Marked_For_Reader
                 (Author_Blocked  =>
                    Author /= ""
                    and then Dasyure_Storage.Is_Blocked (Reader, Author),
                  Booster_Blocked =>
                    Booster /= ""
                    and then Dasyure_Storage.Is_Blocked (Reader, Booster))
            then
               --  Only under a user that is still there: a user deleted
               --  meanwhile must not come back as a folder of marks.
               if not Dasyure_FS.Exists
                   (Ada.Directories.Compose (Home, "user.json"))
               then
                  return;
               elsif not Dasyure_FS.Exists (Root) then
                  --  One level only: when the user's folder went away
                  --  meanwhile, this fails and nothing comes back.
                  begin
                     Ada.Directories.Create_Directory (Root);
                  exception
                     when Ada.Directories.Name_Error
                        | Ada.Directories.Use_Error =>
                        if not Dasyure_FS.Exists (Home) then
                           return;
                        end if;
                        raise;
                  end;
               end if;
               if not Dasyure_FS.Write_Text_File_Under
                   (Root, Mark_Path (Config, UID, Key (Item)), "")
               then
                  Failed (UID, "mark-not-written",
                          Dasyure_Log.Field
                            ("id", String_Field (Item, "id")));
                  declare
                     State : View_State := States (UID);
                  begin
                     State.Broken := True;
                     States.Replace (UID, State);
                  end;
               end if;
            end if;
         end Mark;
      begin
         while Pending > 0 and then Has_More loop
            Dasyure_Local_Delivery.Read_Window
              (Target, Cursor, Dasyure_Local_Delivery.Max_Window_Items,
               Items, Next, Has_More, ETag, Gen, Status);
            if Status = Dasyure_Local_Delivery.Window_Empty then
               exit;
            elsif Status /= Dasyure_Local_Delivery.Window_Read then
               Failed ("", "federated-window-unreadable",
                       Dasyure_Log.Field
                         ("status",
                          Dasyure_Local_Delivery.Window_Status'Image
                            (Status)));
               return;
            end if;
            for Index in 1 .. Dasyure_JSON.Length (Items) loop
               declare
                  Item : constant Dasyure_JSON.Value :=
                    Dasyure_JSON.Get (Items, Index);
                  K    : constant String := Key (Item);
               begin
                  for UID of Readers loop
                     declare
                        State : View_State := States (UID);
                     begin
                        if State.Walking then
                           if State.Seen.Contains (K) then
                              State.Walking := False;
                              Pending := Pending - 1;
                           else
                              States.Replace (UID, State);
                              Mark (UID, Item);
                              State := States (UID);
                              if not State.Found.Contains (K) then
                                 State.Found.Append (K);
                              end if;
                           end if;
                           States.Replace (UID, State);
                        end if;
                     end;
                  end loop;
               end;
            end loop;
            Cursor := Next;
         end loop;
      end;

      --  What was found goes before what was seen; past the timeline's
      --  length the oldest are forgotten, and their marks removed.
      for UID of Readers loop
         declare
            State : View_State := States (UID);
            Root  : constant String := View_Dir (Config, UID);
         begin
            State.Seen.Prepend_Vector (State.Found);
            State.Found.Clear;
            while Natural (State.Seen.Length) > Names'Length + Slack loop
               if Dasyure_FS.Exists (Root)
                 and then Dasyure_FS.Exists_Under
                   (Root, Mark_Path (Config, UID, State.Seen.Last_Element))
                 and then not Dasyure_FS.Delete_File_Under
                   (Root, Mark_Path (Config, UID, State.Seen.Last_Element))
               then
                  Failed (UID, "mark-not-removed");
               end if;
               State.Seen.Delete_Last;
            end loop;
            State.Newest  := To_Unbounded_String (Newest);
            --  A mark not written is tried again, by building it all.
            State.Built   := not State.Recheck and then not State.Broken;
            State.Broken  := False;
            State.Walking := False;
            States.Replace (UID, State);
         end;
      end loop;
   exception
      when Error : others =>
         Failed ("", "exception",
                 Dasyure_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error)));
   end Update;

end Dasyure_Federated_View;
