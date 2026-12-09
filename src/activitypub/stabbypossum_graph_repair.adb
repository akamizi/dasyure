with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Characters.Latin_1;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Stabbypossum_Account_Tarpit;
with Stabbypossum_Dead_Instances;
with Stabbypossum_FS;
with Stabbypossum_Log;
with Stabbypossum_Queue;
with Stabbypossum_Queue_Common;
with Stabbypossum_Remote_Policy_Rows;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_Stats;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_Graph_Repair is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Stabbypossum_JSON.Value_Kind;

   Here : constant String := "src/activitypub/stabbypossum_graph_repair.adb";
   LF   : constant Character := Ada.Characters.Latin_1.LF;
   Day  : constant Duration := 86_400.0;

   --  stranger: who writes to us as to a follower, and on which days;
   --  heard: the last time someone we follow, or who follows us, was
   --  heard from (its mtime); checked: the last time their outbox was
   --  read (its mtime); tried: a Follow was sent from here; unfollowed:
   --  by the user; accepted: a follower was sent its Accept again.
   type Record_Kind is
     (Stranger, Heard_From, Checked, Tried, Unfollowed_By, Accepted);

   function Name (Kind : Record_Kind) return String is
     (case Kind is
         when Stranger     => "stranger",
         when Heard_From   => "heard",
         when Checked      => "checked",
         when Tried        => "tried",
         when Unfollowed_By => "unfollowed",
         when Accepted     => "accepted");

   function Folder
     (User : Stabbypossum_Storage.User; Kind : Record_Kind) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), "graph-repair"),
         Name (Kind)));

   function Path
     (User : Stabbypossum_Storage.User;
      Kind : Record_Kind;
      Actor : String) return String is
     (Ada.Directories.Compose (Folder (User, Kind), GNAT.MD5.Digest (Actor)));

   function Has
     (User : Stabbypossum_Storage.User;
      Kind : Record_Kind;
      Actor : String) return Boolean is
     (Stabbypossum_FS.Exists (Path (User, Kind, Actor)));

   function Age
     (User : Stabbypossum_Storage.User;
      Kind : Record_Kind;
      Actor : String) return Duration is
     (Ada.Calendar.Clock
      - Stabbypossum_FS.Modification_Time (Path (User, Kind, Actor)));

   function Mark
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Kind   : Record_Kind;
      Actor  : String;
      Text   : String) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
   begin
      return Stabbypossum_FS.Create_Path_Under (Base, Folder (User, Kind))
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Path (User, Kind, Actor), Text);
   end Mark;

   function Today return String is
     (Stabbypossum_Stats.Hour_Stamp (Ada.Calendar.Clock) (1 .. 8));

   function Epoch_Image return String is
     (Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image
           (Long_Long_Integer
              (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock))),
         Ada.Strings.Both));

   procedure Failed (Event, Reason, UID, Actor : String; Error : String := "")
   is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "graph.repair",
         Event   => Event,
         Reason  => Reason,
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("uid", UID)
           & Stabbypossum_Log.Field ("actor", (if Actor = "" then "n/a" else Actor))
           & Stabbypossum_Log.Field ("error", (if Error = "" then "n/a" else Error))
           & Stabbypossum_Log.Field ("retry", "true"),
         Required_Fields => "uid,actor,error,retry");
   end Failed;

   --  On unless the user turned it off; settings that cannot be read
   --  leave it on.
   function Enabled (User : Stabbypossum_Storage.User) return Boolean is
   begin
      return Stabbypossum_JSON.Boolean_Field
        (Stabbypossum_JSON.Read
           (Stabbypossum_Queue_Common.Read_File
              (Ada.Directories.Compose
                 (To_String (User.Basedir), "user.json"))),
         "repair_follows", True);
   exception
      when others =>
         return True;
   end Enabled;

   --  Whether an address list ("to" or "cc", one string or several)
   --  holds Actor's followers: Followers when the actor is stored, else
   --  any collection named followers on the actor's own host.
   function Addressed
     (Message   : Stabbypossum_JSON.Value;
      Field     : String;
      Actor     : String;
      Followers : String) return Boolean
   is
      List : constant Stabbypossum_JSON.Value :=
        Stabbypossum_Queue_Common.Object_Field (Message, Field);

      function Theirs (Address : String) return Boolean is
        (if Followers /= "" then Address = Followers
         else Ada.Strings.Fixed.Index (Address, "followers") > 0
           and then Stabbypossum_URL_Helpers.Hostname_From_URL (Address)
             = Stabbypossum_URL_Helpers.Hostname_From_URL (Actor));
   begin
      if Stabbypossum_JSON.Kind (List) = Stabbypossum_JSON.String_Value then
         return Theirs (Stabbypossum_JSON.Get (List));
      elsif Stabbypossum_JSON.Kind (List) = Stabbypossum_JSON.Array_Value then
         for Index in 1 .. Stabbypossum_JSON.Length (List) loop
            declare
               Item : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Get (List, Index);
            begin
               if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value
                 and then Theirs (Stabbypossum_JSON.Get (Item))
               then
                  return True;
               end if;
            end;
         end loop;
      end if;
      return False;
   end Addressed;

   --  A row on the actor or on its instance that is not resurrected:
   --  somebody, or something, has decided about them.
   function Has_Row
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      Home : constant String := To_String (User.Basedir);
      Item : Stabbypossum_Remote_Policy_Rows.Row;
   begin
      return Stabbypossum_Remote_Policy_Rows.Active
          (Home, Ada.Directories.Compose (Home, "policy"), Actor, Item)
        or else Stabbypossum_Remote_Policy_Rows.Active
          (Base, Stabbypossum_Remote_Policy_Rows.Instance_Table (Base),
           Stabbypossum_Dead_Instances.Host_Of (Actor), Item);
   exception
      when others =>
         return True;
   end Has_Row;

   --  Someone not to follow from here, whatever they send.
   function Barred
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean is
     (Has (User, Tried, Actor)
      or else Has (User, Unfollowed_By, Actor)
      or else Has_Row (Config, User, Actor));

   procedure Count_Stranger
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      Message : Stabbypossum_JSON.Value;
      Key_ID  : String)
   is
      Base  : constant String := To_String (Config.Basedir);
      Actor : constant String :=
        Stabbypossum_Queue_Common.String_Field (Message, "actor");
      Kind  : constant String :=
        Stabbypossum_Queue_Common.String_Field (Message, "type");
      Known : Stabbypossum_JSON.Value;
   begin
      --  Counting what someone else signed in Actor's name would let
      --  anyone make us follow anyone.
      if Actor = ""
        or else Ada.Strings.Fixed.Head (Key_ID, Actor'Length) /= Actor
        or else Kind not in "Create" | "Announce"
        or else not Enabled (User)
        or else Stabbypossum_Storage.Is_Following (User, Actor)
        or else Barred (Config, User, Actor)
      then
         return;
      end if;
      declare
         Followers : constant String :=
           (if Stabbypossum_Storage.Get_Object (Config, Actor, Known)
            then Stabbypossum_Queue_Common.String_Field (Known, "followers")
            else "");
         Record_Path : constant String := Path (User, Stranger, Actor);
      begin
         if not Addressed (Message, "to", Actor, Followers)
           and then not Addressed (Message, "cc", Actor, Followers)
         then
            return;
         end if;
         if not
           (if Stabbypossum_FS.Exists (Record_Path)
            then Stabbypossum_FS.Append_Line_Under (Base, Record_Path, Today)
            else Mark (Config, User, Stranger, Actor,
                       Actor & LF & Today & LF))
         then
            Failed ("stranger-not-counted", "graph-repair-record-not-written",
                    To_String (User.UID), Actor);
         end if;
      end;
   exception
      when E : others =>
         Failed ("stranger-not-counted", "graph-repair-exception",
                 To_String (User.UID), Actor,
                 Ada.Exceptions.Exception_Information (E));
   end Count_Stranger;

   procedure Heard
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) is
   begin
      --  Once an hour is enough to tell fourteen days of silence.
      if Actor /= ""
        and then (not Has (User, Heard_From, Actor)
                  or else Age (User, Heard_From, Actor) > 3_600.0)
        and then not Mark (Config, User, Heard_From, Actor, Epoch_Image)
      then
         Failed ("heard-not-written", "graph-repair-record-not-written",
                 To_String (User.UID), Actor);
      end if;
   exception
      when E : others =>
         Failed ("heard-not-written", "graph-repair-exception",
                 To_String (User.UID), Actor,
                 Ada.Exceptions.Exception_Information (E));
   end Heard;

   procedure Unfollowed
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) is
   begin
      if Actor /= ""
        and then not Mark (Config, User, Unfollowed_By, Actor, Actor)
      then
         Failed ("unfollow-not-written", "graph-repair-record-not-written",
                 To_String (User.UID), Actor);
      end if;
   exception
      when E : others =>
         Failed ("unfollow-not-written", "graph-repair-exception",
                 To_String (User.UID), Actor,
                 Ada.Exceptions.Exception_Information (E));
   end Unfollowed;

   function Was_Repaired
     (User  : Stabbypossum_Storage.User;
      Actor : String) return Boolean is
   begin
      return Has (User, Tried, Actor);
   exception
      when others =>
         return False;
   end Was_Repaired;

   package Day_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (String, Ada.Strings.Hash, "=");

   function Stranger_Due (Days : String) return Boolean is
      Seen  : Day_Sets.Set;
      Count : Natural := 0;
      Start : Positive := Days'First;
   begin
      while Start <= Days'Last loop
         declare
            Stop : constant Natural :=
              Ada.Strings.Fixed.Index (Days (Start .. Days'Last), (1 => LF));
            Line : constant String :=
              (if Stop = 0 then Days (Start .. Days'Last)
               else Days (Start .. Stop - 1));
         begin
            if Line'Length = 8 then
               Count := Count + 1;
               Seen.Include (Line);
            end if;
            exit when Stop = 0;
            Start := Stop + 1;
         end;
      end loop;
      return Count >= Stranger_Activities
        and then Natural (Seen.Length) >= Stranger_Days;
   end Stranger_Due;

   --  The newest post in Actor's outbox, read as User; the epoch when
   --  there is none or it cannot be read.
   function Newest_Post
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Ada.Calendar.Time
   is
      Epoch  : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Newest : Ada.Calendar.Time := Epoch;
      Person : Stabbypossum_JSON.Value;
      Outbox : Stabbypossum_JSON.Value;
      Page   : Stabbypossum_JSON.Value;
   begin
      if Stabbypossum_S2S_HTTP.Actor_Request (Config, User, Actor, Person)
           not in 200 .. 299
        or else Stabbypossum_S2S_HTTP.ActivityPub_Request
          (Config, User,
           Stabbypossum_Queue_Common.String_Field (Person, "outbox"), Outbox)
           not in 200 .. 299
      then
         return Epoch;
      end if;
      declare
         First : constant Stabbypossum_JSON.Value :=
           Stabbypossum_Queue_Common.Object_Field (Outbox, "first");
      begin
         if Stabbypossum_JSON.Kind (First) = Stabbypossum_JSON.String_Value then
            if Stabbypossum_S2S_HTTP.ActivityPub_Request
              (Config, User, String'(Stabbypossum_JSON.Get (First)), Page)
                not in 200 .. 299
            then
               return Epoch;
            end if;
         elsif Stabbypossum_JSON.Kind (First) = Stabbypossum_JSON.Object_Value then
            Page := First;
         else
            Page := Outbox;
         end if;
      end;
      declare
         Items : constant Stabbypossum_JSON.Value :=
           (if Stabbypossum_JSON.Kind
                 (Stabbypossum_Queue_Common.Object_Field (Page, "orderedItems"))
               = Stabbypossum_JSON.Array_Value
            then Stabbypossum_Queue_Common.Object_Field (Page, "orderedItems")
            else Stabbypossum_Queue_Common.Object_Field (Page, "items"));
      begin
         if Stabbypossum_JSON.Kind (Items) /= Stabbypossum_JSON.Array_Value then
            return Epoch;
         end if;
         for Index in 1 .. Stabbypossum_JSON.Length (Items) loop
            declare
               Item : constant Stabbypossum_JSON.Value :=
                 Stabbypossum_JSON.Get (Items, Index);
               Stamp : constant String :=
                 (if Stabbypossum_Queue_Common.String_Field (Item, "published")
                       /= ""
                  then Stabbypossum_Queue_Common.String_Field (Item, "published")
                  else Stabbypossum_Queue_Common.String_Field
                         (Stabbypossum_Queue_Common.Object_Field (Item, "object"),
                          "published"));
            begin
               if Stamp'Length >= 19 then
                  declare
                     At_Time : constant Ada.Calendar.Time :=
                       Stabbypossum_Queue_Common.Parse_ISO_UTC (Stamp);
                  begin
                     if At_Time > Newest then
                        Newest := At_Time;
                     end if;
                  end;
               end if;
            exception
               when others =>
                  null;
            end;
         end loop;
      end;
      return Newest;
   exception
      when others =>
         return Epoch;
   end Newest_Post;

   type Counts is record
      Sent      : Natural := 0;
      Withdrawn : Natural := 0;
      Accepts   : Natural := 0;
      Failures  : Natural := 0;
   end record;

   procedure Repair
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String;
      Why    : String;
      Total  : in out Counts) is
   begin
      if not Stabbypossum_Queue.Follow_Actor (Config, User, Actor) then
         Total.Failures := Total.Failures + 1;
         Stabbypossum_Log.Warn_XULF
           (Context => "graph.repair",
            Event   => "follow-failed",
            Reason  => Why,
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("retry", "true"),
            Required_Fields => "uid,actor,retry");
         return;
      end if;
      Total.Sent := Total.Sent + 1;
      if not Mark (Config, User, Tried, Actor, Actor & LF & Epoch_Image) then
         Failed ("tried-not-written", "graph-repair-record-not-written",
                 To_String (User.UID), Actor);
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "graph.repair",
         Event   => "follow-sent",
         Reason  => Why,
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("uid", To_String (User.UID))
           & Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "uid,actor,retry");
      if not Stabbypossum_Queue.Notify_Follow_Repaired (Config, User, Actor, Why)
      then
         Failed ("notification-failed", "graph-repair-notification-not-published",
                 To_String (User.UID), Actor);
      end if;
   end Repair;

   --  The strangers written down: due a Follow, or forgotten after a
   --  month without a word.
   procedure Strangers
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Total  : in out Counts)
   is
      Base   : constant String := To_String (Config.Basedir);
      Dir    : constant String := Folder (User, Stranger);
      Search : Stabbypossum_FS.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return;
      end if;
      Stabbypossum_FS.Start_Search
        (Search, Dir, "*", [Ada.Directories.Ordinary_File => True,
                            others => False]);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Item);
         --  The handler holds what the declarations read too: one file
         --  that cannot be read is skipped, not the whole run.
         begin
            declare
               File  : constant String := Ada.Directories.Full_Name (Item);
               Text  : constant String :=
                 Stabbypossum_FS.Read_Text_File_Under (Base, File);
               Cut   : constant Natural :=
                 Ada.Strings.Fixed.Index (Text, (1 => LF));
               Actor : constant String :=
                 (if Cut = 0 then Text else Text (Text'First .. Cut - 1));
               Days  : constant String :=
                 (if Cut = 0 then "" else Text (Cut + 1 .. Text'Last));
               Done  : Boolean := False;
            begin
               if Actor = ""
                 or else Ada.Calendar.Clock
                         - Stabbypossum_FS.Modification_Time (File) > 30 * Day
                 or else Stabbypossum_Storage.Is_Following (User, Actor)
                 or else Barred (Config, User, Actor)
               then
                  Done := True;
               elsif Stranger_Due (Days) then
                  Repair (Config, User, Actor, "wrote-as-follower", Total);
                  Done := Has (User, Tried, Actor);
               end if;
               if Done and then not Stabbypossum_FS.Delete_File_Under (Base, File)
               then
                  Failed ("stranger-not-removed", "graph-repair-record-not-deleted",
                          To_String (User.UID), Actor);
               end if;
            end;
         exception
            when others =>
               Total.Failures := Total.Failures + 1;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   end Strangers;

   --  The follows of User: a silent one whose outbox goes on is sent the
   --  Follow again; one sent from here and left unanswered for the
   --  tarpit's three days is withdrawn, so a pending follow never stands
   --  in for an accepted one.
   procedure Follows
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Total  : in out Counts)
   is
      Base   : constant String := To_String (Config.Basedir);
      Dir    : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "following");
      Search : Stabbypossum_FS.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      if not Stabbypossum_FS.Exists (Dir) then
         return;
      end if;
      Stabbypossum_FS.Start_Search
        (Search, Dir, "*.json", [Ada.Directories.Ordinary_File => True,
                                 others => False]);
      while Stabbypossum_FS.More_Entries (Search) loop
         Stabbypossum_FS.Get_Next_Entry (Search, Item);
         declare
            File   : constant String := Ada.Directories.Full_Name (Item);
            Simple : constant String := Ada.Directories.Simple_Name (Item);
         begin
            if not (Simple'Length > 7
                    and then Simple (Simple'Last - 6 .. Simple'Last)
                      = "_a.json")
            then
               declare
                  Follow : constant Stabbypossum_JSON.Value :=
                    Stabbypossum_JSON.Read
                      (Stabbypossum_FS.Read_Text_File_Under (Base, File));
                  Kind   : constant String :=
                    Stabbypossum_Queue_Common.String_Field (Follow, "type");
                  Actor  : constant String :=
                    (if Kind = "Accept"
                     then Stabbypossum_Queue_Common.String_Field (Follow, "actor")
                     else Stabbypossum_Queue_Common.String_Field (Follow, "object"));
               begin
                  if Actor = "" then
                     null;
                  elsif Kind = "Follow" then
                     if Has (User, Tried, Actor)
                       and then Ada.Calendar.Clock
                                - Stabbypossum_FS.Modification_Time (File)
                         > Duration (Stabbypossum_Account_Tarpit.Hold_Seconds)
                     then
                        if Stabbypossum_Queue.Unfollow_Actor (Config, User, Actor)
                        then
                           Total.Withdrawn := Total.Withdrawn + 1;
                           Stabbypossum_Log.Info_XULF
                             (Context => "graph.repair",
                              Event   => "follow-withdrawn",
                              Reason  => "repair-follow-unanswered",
                              File    => Here,
                              Line    => 1,
                              Extra   =>
                                Stabbypossum_Log.Field ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("actor", Actor)
                                & Stabbypossum_Log.Field ("retry", "false"),
                              Required_Fields => "uid,actor,retry");
                        else
                           Total.Failures := Total.Failures + 1;
                           Failed ("withdraw-failed", "unfollow-failed",
                                   To_String (User.UID), Actor);
                        end if;
                     end if;
                  elsif Kind /= "Accept" or else Barred (Config, User, Actor)
                  then
                     null;
                  elsif not Has (User, Heard_From, Actor) then
                     --  Silence is counted from the first time we look.
                     Heard (Config, User, Actor);
                  elsif Age (User, Heard_From, Actor) > Silent_Days * Day
                    and then (not Has (User, Checked, Actor)
                              or else Age (User, Checked, Actor) > Day)
                  then
                     if not Mark (Config, User, Checked, Actor, Epoch_Image)
                     then
                        Failed ("checked-not-written",
                                "graph-repair-record-not-written",
                                To_String (User.UID), Actor);
                     elsif Newest_Post (Config, User, Actor)
                       > Stabbypossum_FS.Modification_Time
                           (Path (User, Heard_From, Actor))
                     then
                        Repair (Config, User, Actor, "silent-follow", Total);
                     end if;
                  end if;
               end;
            end if;
         exception
            when others =>
               Total.Failures := Total.Failures + 1;
         end;
      end loop;
      Stabbypossum_FS.End_Search (Search);
   end Follows;

   --  The followers of User: one silent for Silent_Days may hold its
   --  follow as still asked, our Accept lost on the way; it is sent the
   --  Accept again, once.  Already following, it ignores it.
   procedure Followers
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Total  : in out Counts)
   is
      Base  : constant String := To_String (Config.Basedir);
      Index : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), "followers.idx");
      Local : constant String := To_String (Config.Baseurl) & "/";

      procedure One (Actor : String) is
      begin
         if Actor = ""
           or else Ada.Strings.Fixed.Index (Actor, Local) = Actor'First
           or else Has (User, Accepted, Actor)
           or else Has_Row (Config, User, Actor)
           or else Stabbypossum_Dead_Instances.Is_Dead (Actor)
         then
            null;
         elsif not Has (User, Heard_From, Actor) then
            --  Silence is counted from the first time we look.
            Heard (Config, User, Actor);
         elsif Age (User, Heard_From, Actor) > Silent_Days * Day then
            if not Stabbypossum_Queue.Accept_Follower (Config, User, Actor) then
               Total.Failures := Total.Failures + 1;
               Stabbypossum_Log.Warn_XULF
                 (Context => "graph.repair",
                  Event   => "accept-failed",
                  Reason  => "silent-follower",
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("retry", "true"),
                  Required_Fields => "uid,actor,retry");
            else
               Total.Accepts := Total.Accepts + 1;
               if not Mark (Config, User, Accepted, Actor,
                            Actor & LF & Epoch_Image)
               then
                  Failed ("accepted-not-written",
                          "graph-repair-record-not-written",
                          To_String (User.UID), Actor);
               end if;
               Stabbypossum_Log.Info_XULF
                 (Context => "graph.repair",
                  Event   => "accept-sent",
                  Reason  => "silent-follower",
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("actor", Actor)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,actor,retry");
            end if;
         end if;
      exception
         when others =>
            Total.Failures := Total.Failures + 1;
      end One;
   begin
      if not Stabbypossum_FS.Exists (Index) then
         return;
      end if;
      declare
         Data  : constant String := Stabbypossum_FS.Read_Text_File_Under (Base, Index);
         Start : Natural := Data'First;
         Stop  : Natural;
      begin
         while Start <= Data'Last loop
            Stop := Ada.Strings.Fixed.Index (Data, (1 => LF), Start);
            One (Data (Start .. (if Stop = 0 then Data'Last else Stop - 1)));
            exit when Stop = 0;
            Start := Stop + 1;
         end loop;
      end;
   exception
      when E : others =>
         Total.Failures := Total.Failures + 1;
         Failed ("followers-not-read", "graph-repair-exception",
                 To_String (User.UID), "",
                 Ada.Exceptions.Exception_Information (E));
   end Followers;

   function Refused
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean is
     (Has (User, Unfollowed_By, Actor) or else Has_Row (Config, User, Actor));

   function Refollow
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Actor  : String) return Boolean
   is
      Total : Counts;
   begin
      if not Enabled (User) or else Barred (Config, User, Actor) then
         return False;
      end if;
      Repair (Config, User, Actor, "followers-sync", Total);
      return Total.Sent = 1;
   end Refollow;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base      : constant String := To_String (Config.Basedir);
      User_Root : constant String := Ada.Directories.Compose (Base, "user");
      Search    : Stabbypossum_FS.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Total     : Counts;
   begin
      if Stabbypossum_FS.Exists (User_Root) then
         Stabbypossum_FS.Start_Search
           (Search, User_Root, "*",
            [Ada.Directories.Directory => True, others => False]);
         while Stabbypossum_FS.More_Entries (Search) loop
            Stabbypossum_FS.Get_Next_Entry (Search, Dir_Entry);
            declare
               UID  : constant String := Ada.Directories.Simple_Name (Dir_Entry);
               User : Stabbypossum_Storage.User;
            begin
               if UID /= "." and then UID /= ".."
                 and then Stabbypossum_Storage.Open_User (Config, UID, User)
                 --  A feed account follows nobody and asks nobody back.
                 and then not User.Feed
                 and then Enabled (User)
               then
                  Strangers (Config, User, Total);
                  Follows (Config, User, Total);
                  Followers (Config, User, Total);
               end if;
            end;
         end loop;
         Stabbypossum_FS.End_Search (Search);
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "graph.repair",
         Event   => "run-finished",
         Reason  => "follow-graph-checked",
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("sent", Total.Sent)
           & Stabbypossum_Log.Field ("withdrawn", Total.Withdrawn)
           & Stabbypossum_Log.Field ("accepted", Total.Accepts)
           & Stabbypossum_Log.Field ("failed", Total.Failures),
         Required_Fields => "sent,withdrawn,accepted,failed");
   exception
      when E : others =>
         Failed ("run-failed", "graph-repair-exception", "n/a", "",
                 Ada.Exceptions.Exception_Information (E));
   end Run;

end Stabbypossum_Graph_Repair;
