with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with Interfaces;
with Interfaces.C;

with GNAT.MD5;

with Dasyure_Dead_Instances;
with Dasyure_FS;
with Dasyure_JSON;
with Dasyure_Log;
with Dasyure_Policy_Levels;
with Dasyure_Protocol_Health_Helpers;
with Dasyure_Remote_Policy_Follows;
with Dasyure_Remote_Policy_Rows;

package body Dasyure_Protocol_Health is

   use Ada.Strings.Unbounded;

   package Helpers renames Dasyure_Protocol_Health_Helpers;
   package Rows renames Dasyure_Remote_Policy_Rows;
   package Levels renames Dasyure_Policy_Levels;
   use type Helpers.Outcome;
   use type Helpers.Class;

   Here : constant String := "src/activitypub/dasyure_protocol_health.adb";

   --  A day's outcomes: the day is days since 1970.
   type Day_Count is record
      Day       : Natural := 0;
      Good, Bad : Helpers.Count := 0;
   end record;
   type Days is array (1 .. Helpers.Window_Days) of Day_Count;

   package Host_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type => String, Element_Type => Days, Hash => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   type Noted is record
      Host : Unbounded_String;
      Kept : Days;
   end record;
   package Noted_Lists is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Noted);

   function Today return Natural is
     (Natural (Interfaces.C.long'Max
        (0, Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)))
      / 86_400);

   --  Adds Good and Bad to Day in Kept, in its slot or in the oldest one.
   procedure Add
     (Kept : in out Days; Day : Natural; Good, Bad : Helpers.Count)
   is
      Oldest : Positive := Kept'First;
   begin
      for I in Kept'Range loop
         if Kept (I).Day = Day then
            Kept (I).Good := Helpers.Count'Min
              (Helpers.Count'Last, Kept (I).Good + Good);
            Kept (I).Bad := Helpers.Count'Min
              (Helpers.Count'Last, Kept (I).Bad + Bad);
            return;
         elsif Kept (I).Day < Kept (Oldest).Day then
            Oldest := I;
         end if;
      end loop;
      if Kept (Oldest).Day < Day then
         Kept (Oldest) := (Day, Good, Bad);
      end if;
   end Add;

   --  A ceiling on hosts remembered until the next Run.  Notes for
   --  new hosts past it are dropped rather than letting a flood of
   --  names grow the map without bound.
   Max_Pending_Hosts : constant := 2_048;

   --  What was noted since the last Run, taken whole by it.
   protected Pending is
      procedure Note (Host : String; Result : Helpers.Outcome);
      procedure Take (Into : out Noted_Lists.Vector);
   private
      Hosts : Host_Maps.Map;
   end Pending;

   protected body Pending is
      procedure Note (Host : String; Result : Helpers.Outcome) is
         Kept : Days;
      begin
         if not Hosts.Contains (Host)
           and then Natural (Hosts.Length) >= Max_Pending_Hosts
         then
            return;
         end if;
         if Hosts.Contains (Host) then
            Kept := Hosts.Element (Host);
         end if;
         Add (Kept, Today,
              (if Result = Helpers.Good then 1 else 0),
              (if Result = Helpers.Bad then 1 else 0));
         Hosts.Include (Host, Kept);
      end Note;

      procedure Take (Into : out Noted_Lists.Vector) is
      begin
         Into := Noted_Lists.Empty_Vector;
         for C in Hosts.Iterate loop
            Into.Append
              (Noted'(Host => To_Unbounded_String (Host_Maps.Key (C)),
                      Kept => Host_Maps.Element (C)));
         end loop;
         Hosts.Clear;
      end Take;
   end Pending;

   procedure Note (URL : String; Result : Helpers.Outcome) is
      Host : constant String := Dasyure_Dead_Instances.Host_Of (URL);
   begin
      if Result /= Helpers.Neutral and then Host /= "" then
         Pending.Note (Host, Result);
      end if;
   exception
      --  A note that cannot be taken is one outcome fewer: never a
      --  failed request.
      when others =>
         null;
   end Note;

   procedure Note_Fetch (URL : String; Status : Integer; Garbage : Boolean) is
   begin
      Note (URL, Helpers.Fetch_Outcome (Status, Garbage));
   end Note_Fetch;

   procedure Note_Delivery (Inbox : String; Status : Integer) is
   begin
      Note (Inbox, Helpers.Delivery_Outcome (Status));
   end Note_Delivery;

   function Folder (Base : String) return String is
     (Ada.Directories.Compose (Base, "protocol-health"));

   function File_Of (Base, Host : String) return String is
     (Ada.Directories.Compose (Folder (Base), GNAT.MD5.Digest (Host) & ".json"));

   --  The days kept in the domain's file, inside the window.
   procedure Load (Base, Host : String; Kept : in out Days) is
      use Dasyure_JSON;
      Path : constant String := File_Of (Base, Host);
   begin
      if not Dasyure_FS.Exists (Path) then
         return;
      end if;
      declare
         Doc  : constant Value :=
           Read (Dasyure_FS.Read_Text_File_Under (Base, Path));
         List : constant Value := Get (Doc, "days");
      begin
         for I in 1 .. Length (List) loop
            declare
               Item : constant Value := Get (List, I);
               Day  : constant Integer := Get (Get (Item, 1));
               Good : constant Integer := Get (Get (Item, 2));
               Bad  : constant Integer := Get (Get (Item, 3));
            begin
               if Day > Today - Helpers.Window_Days
                 and then Good in Helpers.Count and then Bad in Helpers.Count
               then
                  Add (Kept, Day, Good, Bad);
               end if;
            end;
         end loop;
      end;
   exception
      --  A file that cannot be read starts the domain again from what
      --  was noted since: a week at most is lost, nothing is judged on it.
      when others =>
         Dasyure_Log.Warn_XULF
           (Context => "protocol.health",
            Event   => "history-unreadable",
            Reason  => "started-again",
            File    => Here,
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("host", Host)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "host,retry");
   end Load;

   function Save (Base, Host : String; Kept : Days) return Boolean is
      use Dasyure_JSON;
      Doc  : Value := Create_Object;
      List : Value := Create_Array;
   begin
      for Item of Kept loop
         if Item.Day > Today - Helpers.Window_Days
           and then Item.Good + Item.Bad > 0
         then
            declare
               Row : Value := Create_Array;
            begin
               Append (Row, Create (Interfaces.Integer_64 (Item.Day)));
               Append (Row, Create (Interfaces.Integer_64 (Item.Good)));
               Append (Row, Create (Interfaces.Integer_64 (Item.Bad)));
               Append (List, Row);
            end;
         end if;
      end loop;
      Set_Field (Doc, "host", Host);
      Set_Field (Doc, "days", List);
      return Dasyure_FS.Create_Path_Under (Base, Folder (Base))
        and then Dasyure_FS.Write_Text_File_Under
          (Base, File_Of (Base, Host), Write (Doc));
   end Save;

   --  The row a domain earns, written as the administrator would.
   procedure Flag
     (Config : Dasyure_Server_Config.Server_Config;
      Host   : String;
      Level  : Levels.Level;
      What   : String)
   is
      Base  : constant String := To_String (Config.Basedir);
      Table : constant String := Rows.Instance_Table (Base);
      Item  : Rows.Row;
   begin
      if Rows.Find (Base, Table, Host, Item) then
         return;
      end if;
      if not Rows.Put
          (Base, Table, Host,
           Level    => Level,
           Origin   => Rows.Origin_Protocol_Check,
           Instance => True)
        or else not Rows.Find (Base, Table, Host, Item)
      then
         Dasyure_Log.Error_XULF
           (Context => "protocol.health",
            Event   => "not-flagged",
            Reason  => "row-not-written",
            File    => Here,
            Line    => 2,
            Extra   =>
              Dasyure_Log.Field ("host", Host)
              & Dasyure_Log.Field ("flag", Levels.Name (Level))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "host,flag,retry");
         return;
      end if;
      Dasyure_Log.Warn_XULF
        (Context => "protocol.health",
         Event   => "flagged",
         Reason  => What,
         File    => Here,
         Line    => 3,
         Extra   =>
           Dasyure_Log.Field ("host", Host)
           & Dasyure_Log.Field ("flag", Levels.Name (Level))
           & Dasyure_Log.Field ("origin", Rows.Origin_Protocol_Check)
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "host,flag,origin,retry");
      if Rows.Is_Block (Item, Instance => True) then
         Dasyure_Remote_Policy_Follows.Sever (Config, "", Item);
      end if;
   end Flag;

   procedure Run (Config : Dasyure_Server_Config.Server_Config) is
      Base  : constant String := To_String (Config.Basedir);
      Taken : Noted_Lists.Vector;
   begin
      Pending.Take (Taken);
      for Each of Taken loop
         declare
            Host : constant String := To_String (Each.Host);
            Kept : Days := Each.Kept;
            Good, Bad : Helpers.Count := 0;
            Seen : Natural := 0;
         begin
            Load (Base, Host, Kept);
            if not Save (Base, Host, Kept) then
               Dasyure_Log.Error_XULF
                 (Context => "protocol.health",
                  Event   => "not-saved",
                  Reason  => "write-failed",
                  File    => Here,
                  Line    => 4,
                  Extra   =>
                    Dasyure_Log.Field ("host", Host)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "host,retry");
            end if;
            for Item of Kept loop
               if Item.Day > Today - Helpers.Window_Days
                 and then Item.Good + Item.Bad > 0
               then
                  Good := Helpers.Count'Min (Helpers.Count'Last, Good + Item.Good);
                  Bad := Helpers.Count'Min (Helpers.Count'Last, Bad + Item.Bad);
                  Seen := Seen + 1;
               end if;
            end loop;
            case Helpers.Classify (Good, Bad, Seen) is
               when Helpers.Not_ActivityPub =>
                  Flag (Config, Host, Levels.None, "not-activitypub");
               when Helpers.Malformed =>
                  Flag (Config, Host, Levels.Slow, "malformed-activitypub");
               when Helpers.Healthy | Helpers.Undecided =>
                  null;
            end case;
         exception
            when others =>
               Dasyure_Log.Error_XULF
                 (Context => "protocol.health",
                  Event   => "not-judged",
                  Reason  => "unexpected-exception",
                  File    => Here,
                  Line    => 5,
                  Extra   =>
                    Dasyure_Log.Field ("host", Host)
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "host,retry");
         end;
      end loop;
   end Run;

end Dasyure_Protocol_Health;
