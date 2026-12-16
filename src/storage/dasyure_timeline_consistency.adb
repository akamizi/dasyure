with Ada.Calendar;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Native_JSON_Values;
with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Local_Delivery;
with Dasyure_Local_Delivery_Purge;
with Dasyure_Log;
with Dasyure_Queue_Publisher;
with Dasyure_Storage;

package body Dasyure_Timeline_Consistency is

   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Native_JSON_Values.Value_Kind;
   use type Dasyure_Local_Delivery.Timeline_Kind;
   use type Dasyure_Local_Delivery.Window_Status;
   use type Dasyure_Local_Delivery_Purge.Delete_Preparation_Status;

   package String_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (Element_Type => String, Hash => Ada.Strings.Hash,
      Equivalent_Elements => "=");

   Unix_Epoch : constant Ada.Calendar.Time :=
     Ada.Calendar.Time_Of (1970, 1, 1, 0.0);

   function Now_Epoch return Dasyure_Sweep_Schedule.Epoch_Seconds is
      Raw : constant Long_Long_Integer :=
        Long_Long_Integer (Ada.Calendar.Clock - Unix_Epoch);
   begin
      if Raw <= 0 then
         return 0;
      elsif Raw >= Dasyure_Sweep_Schedule.Epoch_Seconds'Last then
         return Dasyure_Sweep_Schedule.Epoch_Seconds'Last;
      end if;
      return Dasyure_Sweep_Schedule.Epoch_Seconds (Raw);
   exception
      when others =>
         return 0;
   end Now_Epoch;

   function Root (Base : String) return String is
     (Ada.Directories.Compose (Base, "consistency"));

   function Run_Marker (Base : String) return String is
     (Ada.Directories.Compose (Root (Base), "last-run"));

   --  Seconds since the epoch stored in File, or -1.
   function Read_Stamp (Base : String; File : String) return Long_Long_Integer is
      Raw : Unbounded_String;
      Got : Boolean := False;
   begin
      Dasyure_FS.Read_Exact_File_Under (Base, File, Raw, Got);
      if not Got then
         return -1;
      end if;
      return Long_Long_Integer'Value
        (Ada.Strings.Fixed.Trim (To_String (Raw), Ada.Strings.Both));
   exception
      when others =>
         return -1;
   end Read_Stamp;

   function Write_Stamp (Base : String; File : String) return Boolean is
     (Dasyure_FS.Create_Path_Under
        (Base, Ada.Directories.Containing_Directory (File))
      and then Dasyure_FS.Write_Text_File_Under
        (Base, File,
         Ada.Strings.Fixed.Trim
           (Long_Long_Integer'Image (Long_Long_Integer (Now_Epoch)),
            Ada.Strings.Both)));

   function Seconds_Since_Run
     (Base : String) return Dasyure_Sweep_Schedule.Clock_Seconds
   is
      Then_At : constant Long_Long_Integer := Read_Stamp (Base, Run_Marker (Base));
   begin
      if Then_At < 0
        or else Then_At > Dasyure_Sweep_Schedule.Epoch_Seconds'Last
      then
         return Dasyure_Sweep_Schedule.Clock_Seconds'Last;
      end if;
      return Dasyure_Sweep_Schedule.Elapsed
        (Dasyure_Sweep_Schedule.Epoch_Seconds (Then_At), Now_Epoch);
   end Seconds_Since_Run;

   procedure Note_Run (Base : String) is
   begin
      if not Write_Stamp (Base, Run_Marker (Base)) then
         Dasyure_Log.Error_XULF
           (Context => "timeline.consistency",
            Event   => "marker-not-written",
            Reason  => "run-marker-write-failed",
            File    => "src/storage/dasyure_timeline_consistency.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("path", Run_Marker (Base))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "path,retry");
      end if;
   end Note_Run;

   --  The author of an object: attributedTo as a string, or the first one
   --  when it is a list.
   function Author (Object : Dasyure_JSON.Value) return String is
      Field : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Field (Object, "attributedTo");
   begin
      if Dasyure_JSON.Kind (Field) = Dasyure_JSON.String_Value then
         return Dasyure_JSON.Get (Field);
      elsif Dasyure_JSON.Kind (Field) = Dasyure_JSON.Array_Value then
         for Index in 1 .. Dasyure_JSON.Length (Field) loop
            declare
               Item : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (Field, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
                  return Dasyure_JSON.Get (Item);
               elsif Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                 and then Dasyure_JSON.String_Field (Item, "id") /= ""
               then
                  return Dasyure_JSON.String_Field (Item, "id");
               end if;
            end;
         end loop;
      end if;
      return "";
   end Author;

   type Counts is record
      Checked, Objects_Asked, Actors_Asked, Waiting, Removed, Failed : Natural := 0;
   end record;

   procedure Run (Config : Dasyure_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);
      Ours : constant String := To_String (Config.Baseurl) & "/";

      function Is_Ours (ID : String) return Boolean is
        (Ours'Length > 1
         and then ID'Length > Ours'Length
         and then ID (ID'First .. ID'First + Ours'Length - 1) = Ours);
      Total : Counts;
      Asked : String_Sets.Set;  --  one request per object or actor per run

      procedure Check_Timeline
        (Target    : Dasyure_Local_Delivery.Delivery_Target;
         Owner     : String;
         Timeline  : Dasyure_Local_Delivery.Timeline_Kind;
         Tag       : String;
         Requester : Dasyure_Storage.User;
         May_Ask   : Boolean;
         May_Remove : Boolean)
      is
         Cursor : Dasyure_Local_Delivery.Timeline_Cursor :=
           Dasyure_Local_Delivery.First_Cursor (Target);
         Seen : Natural := 0;

         procedure Ask_Object (ID : String) is
         begin
            if May_Ask and then not Asked.Contains ("o " & ID) then
               Asked.Include ("o " & ID);
               if Dasyure_Storage.Enqueue_Object_Request (Requester, ID) then
                  Total.Objects_Asked := Total.Objects_Asked + 1;
               end if;
            end if;
         end Ask_Object;

         procedure Ask_Actor (Actor : String) is
         begin
            if May_Ask and then not Asked.Contains ("a " & Actor) then
               Asked.Include ("a " & Actor);
               if Dasyure_Storage.Enqueue_Actor_Refresh (Requester, Actor) then
                  Total.Actors_Asked := Total.Actors_Asked + 1;
               end if;
            end if;
         end Ask_Actor;

         --  Remove an entry the way the purge does: the newest mutation key
         --  for it, then a delete through the same publisher.
         procedure Remove (Entry_ID : String; Why : String) is
            Entry_Key    : Unbounded_String;
            Mutation_Key : Unbounded_String;
            Prepared     : Dasyure_Local_Delivery_Purge.Delete_Preparation_Status;
         begin
            Dasyure_Local_Delivery_Purge.Prepare_Delete
              (Target, Entry_ID, Entry_Key, Mutation_Key, Prepared);
            if Prepared = Dasyure_Local_Delivery_Purge.Delete_Not_Found then
               return;
            elsif Prepared = Dasyure_Local_Delivery_Purge.Delete_Ready
              and then Dasyure_Queue_Publisher.Publish_Local_Delivery
                (Base            => Base,
                 UID             => Owner,
                 Parent_Job_ID   =>
                   "consistency:" & Tag & ":" & GNAT.MD5.Digest (Entry_ID)
                   & ":" & To_String (Mutation_Key),
                 Timeline        => Timeline,
                 Operation       => Dasyure_Local_Delivery.Delete_Operation,
                 Entry_Key       => To_String (Entry_Key),
                 Mutation_Key    => To_String (Mutation_Key),
                 Entry_ID        => Entry_ID,
                 Object_ID       => Entry_ID,
                 Revision        => "",
                 Projection_Type =>
                   (if Timeline = Dasyure_Local_Delivery.Notifications_Timeline
                    then Dasyure_Local_Delivery.Notification_Projection
                    else Dasyure_Local_Delivery.Status_Projection),
                 Projection      => Dasyure_JSON.Create_Object)
            then
               Total.Removed := Total.Removed + 1;
               Dasyure_Log.Warn_XULF
                 (Context => "timeline.consistency",
                  Event   => "entry-removed",
                  Reason  => Why,
                  File    => "src/storage/dasyure_timeline_consistency.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("timeline", Tag)
                    & Dasyure_Log.Field ("entry", Entry_ID)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "timeline,entry,retry");
            else
               Total.Failed := Total.Failed + 1;
               Dasyure_Log.Error_XULF
                 (Context => "timeline.consistency",
                  Event   => "entry-not-removed",
                  Reason  =>
                    Dasyure_Local_Delivery_Purge.Delete_Preparation_Status'Image
                      (Prepared),
                  File    => "src/storage/dasyure_timeline_consistency.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("timeline", Tag)
                    & Dasyure_Log.Field ("entry", Entry_ID)
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "timeline,entry,retry");
            end if;
         end Remove;

         --  A notification is shown by its id and stored by the activity it
         --  is about; any other entry is shown and stored by its post.
         procedure Remove_Shown (Shown_ID : String; Why : String) is
            Stored : Unbounded_String;
            Found  : Dasyure_Local_Delivery.Window_Status;
         begin
            if Timeline /= Dasyure_Local_Delivery.Notifications_Timeline then
               Remove (Shown_ID, Why);
               return;
            end if;
            Dasyure_Local_Delivery.Find_Notification
              (Target, Shown_ID, Stored, Found);
            if Found = Dasyure_Local_Delivery.Window_Read then
               Remove (To_String (Stored), Why);
            elsif Found /= Dasyure_Local_Delivery.Window_Empty then
               Total.Failed := Total.Failed + 1;
               Dasyure_Log.Error_XULF
                 (Context => "timeline.consistency",
                  Event   => "entry-not-removed",
                  Reason  => "notification-not-found",
                  File    => "src/storage/dasyure_timeline_consistency.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("timeline", Tag)
                    & Dasyure_Log.Field ("entry", Shown_ID)
                    & Dasyure_Log.Field
                      ("status",
                       Dasyure_Local_Delivery.Window_Status'Image (Found))
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "timeline,entry,status,retry");
            end if;
         end Remove_Shown;

         --  One shown status: does its post open, and its author?
         procedure Check_Status (Entry_ID : String; Status : Dasyure_JSON.Value) is
            URI    : constant String := Dasyure_JSON.String_Field (Status, "uri");
            Object : Dasyure_JSON.Value;
            Broken : Boolean := False;
            Gone   : Boolean := False;
            Mark   : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose (Root (Base), Tag),
                 GNAT.MD5.Digest (Entry_ID));
         begin
            if URI = "" then
               return;
            end if;
            Total.Checked := Total.Checked + 1;

            if not Dasyure_Storage.Get_Object (Config, URI, Object) then
               --  A post of this instance that is not stored was deleted
               --  here, by its author or by the purge: there is nobody to
               --  ask -- it was asked of this very server, which answered
               --  404 -- and the entry, a notification above all, still
               --  holds its copy.
               if Is_Ours (URI)
                 and then not Dasyure_Storage.Object_Exists (Config, URI)
               then
                  Gone := True;
               else
                  Ask_Object (URI);
                  Broken := True;
               end if;
            elsif Dasyure_JSON.String_Field (Object, "type") = "Tombstone" then
               Gone := True;
            else
               declare
                  Actor : constant String := Author (Object);
               begin
                  if Actor /= ""
                    and then (not Dasyure_Storage.Object_Exists (Config, Actor)
                              or else Dasyure_Storage.Is_Placeholder_Actor
                                (Config, Actor))
                  then
                     Ask_Actor (Actor);
                     Broken := True;
                     Gone := Dasyure_Storage.Actor_Failure (Config, Actor, 0) = -1;
                  end if;
               end;
            end if;

            if not May_Remove or else Entry_ID = "" then
               return;
            elsif Gone then
               Remove_Shown (Entry_ID, "gone-for-good");
               if Dasyure_FS.Exists (Mark) then
                  Ada.Directories.Delete_File (Mark);
               end if;
            elsif Broken then
               declare
                  First_Seen : constant Long_Long_Integer := Read_Stamp (Base, Mark);
               begin
                  if First_Seen < 0 then
                     if Write_Stamp (Base, Mark) then
                        Total.Waiting := Total.Waiting + 1;
                     end if;
                  elsif Long_Long_Integer (Now_Epoch) - First_Seen >= Grace_Seconds then
                     Remove_Shown (Entry_ID, "broken-three-days");
                     Ada.Directories.Delete_File (Mark);
                  else
                     Total.Waiting := Total.Waiting + 1;
                  end if;
               end;
            elsif Dasyure_FS.Exists (Mark) then
               Ada.Directories.Delete_File (Mark);
            end if;
         end Check_Status;
      begin
         loop
            declare
               Items       : Dasyure_JSON.Value;
               Next_Cursor : Dasyure_Local_Delivery.Timeline_Cursor;
               Has_More    : Boolean := False;
               ETag        : Unbounded_String;
               Generation  : Natural;
               State       : Dasyure_Local_Delivery.Window_Status;
            begin
               Dasyure_Local_Delivery.Read_Window
                 (Target, Cursor, 40, Items, Next_Cursor, Has_More, ETag,
                  Generation, State);
               exit when State /= Dasyure_Local_Delivery.Window_Read;
               for Index in 1 .. Dasyure_JSON.Length (Items) loop
                  Seen := Seen + 1;
                  exit when Seen > Max_Per_Timeline;
                  declare
                     Item : constant Dasyure_JSON.Value :=
                       Dasyure_JSON.Get (Items, Index);
                     Reblog : constant Dasyure_JSON.Value :=
                       Dasyure_JSON.Field (Item, "reblog");
                     Shown : constant Dasyure_JSON.Value :=
                       Dasyure_JSON.Field (Item, "status");
                  begin
                     if Timeline = Dasyure_Local_Delivery.Notifications_Timeline then
                        if Dasyure_JSON.Kind (Shown) = Dasyure_JSON.Object_Value then
                           Check_Status
                             (Dasyure_JSON.String_Field (Item, "id"), Shown);
                        end if;
                     elsif Dasyure_JSON.Kind (Reblog) = Dasyure_JSON.Object_Value then
                        Check_Status
                          (Dasyure_JSON.String_Field (Item, "uri"), Reblog);
                     else
                        Check_Status
                          (Dasyure_JSON.String_Field (Item, "uri"), Item);
                     end if;
                  end;
               end loop;
               exit when not Has_More or else Seen > Max_Per_Timeline;
               Cursor := Next_Cursor;
            end;
         end loop;
      exception
         when Error : others =>
            Total.Failed := Total.Failed + 1;
            Dasyure_Log.Error_XULF
              (Context => "timeline.consistency",
               Event   => "timeline-failed",
               Reason  => "unexpected-exception",
               File    => "src/storage/dasyure_timeline_consistency.adb",
               Line    => 1,
               Extra   =>
                 Dasyure_Log.Field ("timeline", Tag)
                 & Dasyure_Log.Field
                   ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "timeline,exception,retry");
      end Check_Timeline;

      Admin : Dasyure_Storage.User;
      Has_Admin : constant Boolean :=
        Dasyure_Storage.Open_User
          (Config, To_String (Config.Admin_Account), Admin);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search : Dasyure_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
   begin
      --  The federated timeline is nobody's; what it lacks is asked for
      --  in the administrator's name.
      Check_Timeline
        (Dasyure_Local_Delivery.Federated_Target (Config), "",
         Dasyure_Local_Delivery.Federated_Timeline, "federated",
         Admin, Has_Admin, May_Remove => True);

      if Dasyure_FS.Exists (User_Root) then
         Dasyure_FS.Start_Search
           (Search, User_Root, "*",
            [Ada.Directories.Directory => True, others => False]);
         while Dasyure_FS.More_Entries (Search) loop
            Dasyure_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID  : constant String := Ada.Directories.Simple_Name (Dir_Entry);
               User : Dasyure_Storage.User;
            begin
               if UID /= "." and then UID /= ".."
                 and then Dasyure_Storage.Open_User (Config, UID, User)
               then
                  Check_Timeline
                    (Dasyure_Local_Delivery.User_Target
                       (User, Dasyure_Local_Delivery.Home_Timeline),
                     UID, Dasyure_Local_Delivery.Home_Timeline,
                     UID & "-home", User, True, May_Remove => True);
                  Check_Timeline
                    (Dasyure_Local_Delivery.User_Target
                       (User, Dasyure_Local_Delivery.Groups_Timeline),
                     UID, Dasyure_Local_Delivery.Groups_Timeline,
                     UID & "-groups", User, True, May_Remove => True);
                  Check_Timeline
                    (Dasyure_Local_Delivery.User_Target
                       (User, Dasyure_Local_Delivery.Notifications_Timeline),
                     UID, Dasyure_Local_Delivery.Notifications_Timeline,
                     UID & "-notifications", User, True, May_Remove => True);
               end if;
            end;
         end loop;
         Dasyure_FS.End_Search (Search);
      end if;

      Dasyure_Log.Info_XULF
        (Context => "timeline.consistency",
         Event   => "run-finished",
         Reason  => "timelines-checked",
         File    => "src/storage/dasyure_timeline_consistency.adb",
         Line    => 1,
         Extra   =>
           Dasyure_Log.Field ("checked", Total.Checked)
           & Dasyure_Log.Field ("objects-asked", Total.Objects_Asked)
           & Dasyure_Log.Field ("actors-asked", Total.Actors_Asked)
           & Dasyure_Log.Field ("waiting", Total.Waiting)
           & Dasyure_Log.Field ("removed", Total.Removed)
           & Dasyure_Log.Field ("failed", Total.Failed),
         Required_Fields =>
           "checked,objects-asked,actors-asked,waiting,removed,failed");
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "timeline.consistency",
            Event   => "run-failed",
            Reason  => "unexpected-exception",
            File    => "src/storage/dasyure_timeline_consistency.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Name (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "exception,retry");
   end Run;

end Dasyure_Timeline_Consistency;
