with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;

with Stabbypossum_FS;
with Stabbypossum_Instance_Health_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Queue;
with Stabbypossum_Sweep_Schedule;

package body Stabbypossum_Account_Expiry is

   use Ada.Strings.Unbounded;

   Here : constant String := "src/activitypub/stabbypossum_account_expiry.adb";

   function Now return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   function Name (Which : Rule) return String is
     (case Which is
        when Inactivity         => "inactivity",
        when Incomplete_Profile => "incomplete-profile");

   function Folder (Base : String) return String is
     (Ada.Directories.Compose (Base, "account-expiry"));

   --  "<days> <switched on, unix seconds>"
   function Setting_File (Base : String; Which : Rule) return String is
     (Ada.Directories.Compose (Folder (Base), Name (Which)));

   function Marker_File (Base : String; Which : Rule) return String is
     (Ada.Directories.Compose (Folder (Base), Name (Which) & ".last-run"));

   --  The user's last post, unix seconds.
   function Post_File (User : Stabbypossum_Storage.User) return String is
     (Ada.Directories.Compose (To_String (User.Basedir), "last-post"));

   function Image (Value : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Value), Ada.Strings.Both));

   --  The numbers in a small file of ours; Got is False when it is not
   --  there or does not read.
   procedure Read_Numbers
     (Base, Path : String;
      First, Second : out Long_Long_Integer;
      Got           : out Boolean)
   is
      Raw : Unbounded_String;
   begin
      First := 0;
      Second := 0;
      Stabbypossum_FS.Read_Exact_File_Under (Base, Path, Raw, Got);
      if not Got then
         return;
      end if;
      declare
         --  Blanks and line ends: Trim alone keeps the line feed, and
         --  'Value refuses it.
         Edge  : constant Ada.Strings.Maps.Character_Set :=
           Ada.Strings.Maps.To_Set
             (" " & ASCII.LF & ASCII.CR & ASCII.HT);
         Text  : constant String :=
           Ada.Strings.Fixed.Trim (To_String (Raw), Edge, Edge);
         Space : constant Natural := Ada.Strings.Fixed.Index (Text, " ");
      begin
         if Space = 0 then
            First := Long_Long_Integer'Value (Text);
         else
            First := Long_Long_Integer'Value (Text (Text'First .. Space - 1));
            Second := Long_Long_Integer'Value (Text (Space + 1 .. Text'Last));
         end if;
      end;
   exception
      when others =>
         Got := False;
   end Read_Numbers;

   procedure Setting
     (Base   : String;
      Which  : Rule;
      Value  : out Natural;
      Since  : out Long_Long_Integer)
   is
      Raw_Days : Long_Long_Integer;
      Got      : Boolean;
   begin
      Value := 0;
      Read_Numbers (Base, Setting_File (Base, Which), Raw_Days, Since, Got);
      if Got and then Raw_Days in 1 .. Max_Days then
         Value := Natural (Raw_Days);
      end if;
   end Setting;

   function Days (Config : Stabbypossum_Server_Config.Server_Config;
                  Which  : Rule) return Natural
   is
      Value : Natural;
      Since : Long_Long_Integer;
   begin
      Setting (To_String (Config.Basedir), Which, Value, Since);
      return Value;
   exception
      when others =>
         return 0;
   end Days;

   function Save (Config : Stabbypossum_Server_Config.Server_Config;
                  Which  : Rule;
                  Value  : Natural) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
      Old  : Natural;
      Since : Long_Long_Integer;
   begin
      Setting (Base, Which, Old, Since);
      if Value = Old then
         return True;
      elsif Value = 0 then
         return Stabbypossum_FS.Delete_File_Under (Base, Setting_File (Base, Which));
      end if;
      return Stabbypossum_FS.Create_Path_Under (Base, Folder (Base))
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Setting_File (Base, Which),
           Image (Long_Long_Integer (Value)) & " "
           & Image (if Old = 0 then Now else Since) & ASCII.LF);
   exception
      when others =>
         return False;
   end Save;

   procedure Note_Post (User : Stabbypossum_Storage.User) is
      Home : constant String := To_String (User.Basedir);
   begin
      if not Stabbypossum_FS.Write_Text_File_Under
        (Home, Post_File (User), Image (Now) & ASCII.LF)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "user.expiry",
            Event   => "last-post-not-written",
            Reason  => "write-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("retry", "next-post"),
            Required_Fields => "uid,retry");
      end if;
   exception
      when others =>
         null;
   end Note_Post;

   --  Creation date, unix seconds; Known False when it does not read.
   procedure Created
     (User  : Stabbypossum_Storage.User;
      At_Unix : out Long_Long_Integer;
      Known   : out Boolean)
   is
      Value : constant String := To_String (User.Published);
   begin
      At_Unix := 0;
      Known := False;
      if Value'Length < 19 then
         return;
      end if;
      At_Unix := Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time
           (Ada.Calendar.Formatting.Value
              (Value (Value'First .. Value'First + 9) & " "
               & Value (Value'First + 11 .. Value'First + 18),
               Time_Zone => 0)));
      Known := True;
   exception
      when others =>
         Known := False;
   end Created;

   procedure Sweep
     (Config : Stabbypossum_Server_Config.Server_Config;
      Which  : Rule;
      Limit  : Natural;
      Since  : Long_Long_Integer)
   is
      Base    : constant String := To_String (Config.Basedir);
      Seconds : constant Long_Long_Integer := Long_Long_Integer (Limit) * 86_400;
      Clock   : constant Long_Long_Integer := Now;

      procedure One (UID : String) is
         User    : Stabbypossum_Storage.User;
         Born    : Long_Long_Integer;
         Known   : Boolean;
         Floor   : Long_Long_Integer;
         Expired : Boolean;
      begin
         if UID = "relay"
           or else Stabbypossum_Instance_Health_Helpers.Is_Instance_Admin
             (UID, To_String (Config.Admin_Account))
           or else not Stabbypossum_FS.Exists
             (Ada.Directories.Compose
                (Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), UID),
                 "user.json"))
           or else not Stabbypossum_Storage.Open_User (Config, UID, User)
           or else Length (User.Moved_To) > 0
           --  A feed account goes only when the administrator removes it.
           or else User.Feed
         then
            return;
         end if;
         Created (User, Born, Known);
         if not Known then
            Stabbypossum_Log.Warn_XULF
              (Context => "user.expiry",
               Event   => "skipped",
               Reason  => "creation-date-unreadable",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("rule", Name (Which))
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "uid,rule,retry");
            return;
         end if;

         case Which is
            when Inactivity =>
               declare
                  Last, Unused : Long_Long_Integer;
                  Posted : Boolean;
               begin
                  Read_Numbers
                    (To_String (User.Basedir), Post_File (User), Last, Unused, Posted);
                  Floor := Long_Long_Integer'Max (Born, Since);
                  if Posted then
                     Floor := Long_Long_Integer'Max (Floor, Last);
                  end if;
                  Expired := Clock - Floor >= Seconds;
               end;
            when Incomplete_Profile =>
               Floor := Born;
               Expired := Clock - Floor >= Seconds
                 and then
                   (Length (User.Name) = 0
                    or else To_String (User.Name) = UID
                    or else Ada.Strings.Fixed.Trim
                      (To_String (User.Bio), Ada.Strings.Both) = ""
                    or else Length (User.Avatar) = 0);
         end case;

         if not Expired then
            return;
         end if;
         if not Stabbypossum_Queue.Delete_Local_User
           (Config, UID, Reason => Name (Which))
         then
            Stabbypossum_Log.Error_XULF
              (Context => "user.expiry",
               Event   => "remove-failed",
               Reason  => "account-not-deleted",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("rule", Name (Which))
                 & Stabbypossum_Log.Field ("retry", "next-sweep"),
               Required_Fields => "uid,rule,retry");
         end if;
      exception
         when others =>
            Stabbypossum_Log.Error_XULF
              (Context => "user.expiry",
               Event   => "check-failed",
               Reason  => "exception",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("rule", Name (Which))
                 & Stabbypossum_Log.Field ("retry", "next-sweep"),
               Required_Fields => "uid,rule,retry");
      end One;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, One'Access);
   end Sweep;

   function Seconds_Since_Run (Base : String; Which : Rule)
     return Stabbypossum_Sweep_Schedule.Clock_Seconds
   is
      Last, Unused : Long_Long_Integer;
      Got : Boolean;
   begin
      Read_Numbers (Base, Marker_File (Base, Which), Last, Unused, Got);
      if not Got
        or else Last not in Stabbypossum_Sweep_Schedule.Epoch_Seconds
        or else Now not in Stabbypossum_Sweep_Schedule.Epoch_Seconds
      then
         return Stabbypossum_Sweep_Schedule.Clock_Seconds'Last;
      end if;
      return Stabbypossum_Sweep_Schedule.Elapsed (Last, Now);
   end Seconds_Since_Run;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);
   begin
      for Which in Rule loop
         declare
            Limit : Natural;
            Since : Long_Long_Integer;
         begin
            Setting (Base, Which, Limit, Since);
            if Limit > 0
              and then Stabbypossum_Sweep_Schedule.Is_Due
                (Seconds_Since_Run (Base, Which), Stabbypossum_Sweep_Schedule.Daily)
            then
               --  The marker goes first: a run that dies half way is
               --  not retried in a loop.
               if Stabbypossum_FS.Write_Text_File_Under
                 (Base, Marker_File (Base, Which), Image (Now) & ASCII.LF)
               then
                  Sweep (Config, Which, Limit, Since);
               else
                  Stabbypossum_Log.Error_XULF
                    (Context => "user.expiry",
                     Event   => "marker-not-written",
                     Reason  => "run-marker-write-failed",
                     File    => Here,
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("rule", Name (Which))
                       & Stabbypossum_Log.Field ("retry", "true"),
                     Required_Fields => "rule,retry");
               end if;
            end if;
         end;
      end loop;
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => "user.expiry",
            Event   => "run-failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   => Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "retry");
   end Run;

end Stabbypossum_Account_Expiry;
