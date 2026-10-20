with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Hashed_Sets;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.OS_Lib;

package body Stabbypossum_Stats is
   use type Ada.Calendar.Time;

   --  Bounds on what one hour may hold, whatever the remote side sends:
   --  past them everything new is counted under Other.
   Max_Event_Keys : constant := 4_000;
   Max_Host_Keys  : constant := 1_000;
   Seen_Size      : constant := 5_000;
   Other          : constant String := "(other)";

   Kind_Tag : constant array (Host_Kind) of String (1 .. 3) :=
     [Inbound => "inb", Duplicate => "dup", Outbound_Failed => "out"];

   package Seen_Sets is new Ada.Containers.Indefinite_Hashed_Sets
     (Element_Type        => String,
      Hash                => Ada.Strings.Hash,
      Equivalent_Elements => "=");

   type Seen_Ring is array (1 .. Seen_Size) of Unbounded_String;

   Start : constant Ada.Calendar.Time := Ada.Calendar.Clock;

   procedure Add
     (Map : in out Count_Maps.Map;
      Key : String;
      Cap : Positive;
      By  : Natural := 1)
   is
      Position : constant Count_Maps.Cursor := Map.Find (Key);
   begin
      if Count_Maps.Has_Element (Position) then
         Map.Replace_Element (Position, Count_Maps.Element (Position) + By);
      elsif Natural (Map.Length) < Cap then
         Map.Insert (Key, By);
      elsif Map.Contains (Other) then
         Map.Replace (Other, Map.Element (Other) + By);
      else
         Map.Insert (Other, By);
      end if;
   end Add;

   --  A key is one field of a line: no tab, no line break.
   function Clean (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         if C = ASCII.HT or else C = ASCII.LF or else C = ASCII.CR then
            C := ' ';
         end if;
      end loop;
      return Result;
   end Clean;

   protected Store is
      procedure Set (Root_Dir, Stamp : String; Loaded : Hour_Counts);
      function Root return String;
      procedure Event (Stamp, Key : String);
      procedure Host (Stamp : String; Kind : Host_Kind; Name : String);
      procedure Inbound (Stamp, Name, Seen_Key : String);
      procedure Get
        (Stamp : String; Found : out Boolean; Counts : out Hour_Counts);
      procedure Take
        (Current_Stamp  : out Unbounded_String;
         Current_Hour   : out Hour_Counts;
         Previous_Stamp : out Unbounded_String;
         Previous_Hour  : out Hour_Counts);
      procedure Written (Stamp : String);
   private
      procedure Roll (Stamp : String);
      Base_Dir   : Unbounded_String;
      This_Stamp : Unbounded_String;
      This_Hour  : Hour_Counts;
      --  The hour before, until it is on disk.
      Last_Stamp : Unbounded_String;
      Last_Hour  : Hour_Counts;
      Seen       : Seen_Sets.Set;
      Ring       : Seen_Ring;
      Next       : Positive := 1;
   end Store;

   protected body Store is
      procedure Set (Root_Dir, Stamp : String; Loaded : Hour_Counts) is
      begin
         Base_Dir := To_Unbounded_String (Root_Dir);
         This_Stamp := To_Unbounded_String (Stamp);
         This_Hour := Loaded;
      end Set;

      function Root return String is (To_String (Base_Dir));

      procedure Roll (Stamp : String) is
      begin
         if To_String (This_Stamp) /= Stamp then
            if Length (This_Stamp) > 0 then
               Last_Stamp := This_Stamp;
               Last_Hour := This_Hour;
            end if;
            This_Stamp := To_Unbounded_String (Stamp);
            This_Hour := (others => <>);
         end if;
      end Roll;

      procedure Event (Stamp, Key : String) is
      begin
         if Length (Base_Dir) = 0 then
            return;
         end if;
         Roll (Stamp);
         Add (This_Hour.Events, Key, Max_Event_Keys);
      end Event;

      procedure Host (Stamp : String; Kind : Host_Kind; Name : String) is
      begin
         if Length (Base_Dir) = 0 then
            return;
         end if;
         Roll (Stamp);
         Add (This_Hour.Hosts (Kind), Name, Max_Host_Keys);
      end Host;

      procedure Inbound (Stamp, Name, Seen_Key : String) is
      begin
         if Length (Base_Dir) = 0 then
            return;
         end if;
         Roll (Stamp);
         Add (This_Hour.Hosts (Inbound), Name, Max_Host_Keys);
         if Seen.Contains (Seen_Key) then
            Add (This_Hour.Hosts (Duplicate), Name, Max_Host_Keys);
         else
            if Length (Ring (Next)) > 0 then
               Seen.Exclude (To_String (Ring (Next)));
            end if;
            Ring (Next) := To_Unbounded_String (Seen_Key);
            Seen.Include (Seen_Key);
            Next := Next mod Seen_Size + 1;
         end if;
      end Inbound;

      procedure Get
        (Stamp : String; Found : out Boolean; Counts : out Hour_Counts) is
      begin
         Found := True;
         if To_String (This_Stamp) = Stamp then
            Counts := This_Hour;
         elsif To_String (Last_Stamp) = Stamp then
            Counts := Last_Hour;
         else
            Found := False;
            Counts := (others => <>);
         end if;
      end Get;

      procedure Take
        (Current_Stamp  : out Unbounded_String;
         Current_Hour   : out Hour_Counts;
         Previous_Stamp : out Unbounded_String;
         Previous_Hour  : out Hour_Counts) is
      begin
         Current_Stamp := This_Stamp;
         Current_Hour := This_Hour;
         Previous_Stamp := Last_Stamp;
         Previous_Hour := Last_Hour;
      end Take;

      procedure Written (Stamp : String) is
      begin
         if To_String (Last_Stamp) = Stamp then
            Last_Stamp := Null_Unbounded_String;
            Last_Hour := (others => <>);
         end if;
      end Written;
   end Store;

   function Hour_Stamp (T : Ada.Calendar.Time) return String is
      Image : constant String := Ada.Calendar.Formatting.Image (T);
   begin
      --  "YYYY-MM-DD HH:MM:SS", UTC.
      return Image (Image'First .. Image'First + 3)
        & Image (Image'First + 5 .. Image'First + 6)
        & Image (Image'First + 8 .. Image'First + 9)
        & Image (Image'First + 11 .. Image'First + 12);
   end Hour_Stamp;

   function Event_Key (Level, Context, Event, Reason : String) return String is
     (Clean (Level & "|" & Context & "|" & Event & "|" & Reason));

   function Hour_Path (Base, Stamp : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose
           (Ada.Directories.Compose (Base, "stats"),
            Stamp (Stamp'First .. Stamp'First + 7)),
         Stamp (Stamp'First + 8 .. Stamp'First + 9) & ".txt"));

   function Image (Counts : Hour_Counts) return String is
      Result : Unbounded_String;
      function Number (N : Natural) return String is
        (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Left));
   begin
      for Position in Counts.Events.Iterate loop
         Append
           (Result,
            "E" & ASCII.HT & Count_Maps.Key (Position) & ASCII.HT
            & Number (Count_Maps.Element (Position)) & ASCII.LF);
      end loop;
      for Kind in Host_Kind loop
         for Position in Counts.Hosts (Kind).Iterate loop
            Append
              (Result,
               "H" & ASCII.HT & Kind_Tag (Kind) & ASCII.HT
               & Count_Maps.Key (Position) & ASCII.HT
               & Number (Count_Maps.Element (Position)) & ASCII.LF);
         end loop;
      end loop;
      return To_String (Result);
   end Image;

   function Parse (Text : String) return Hour_Counts is
      Result : Hour_Counts;
      First  : Positive := Text'First;

      procedure Line (Item : String) is
         Tab_1 : constant Natural :=
           Ada.Strings.Fixed.Index (Item, [ASCII.HT]);
         Tab_2 : constant Natural :=
           (if Tab_1 = 0 then 0
            else Ada.Strings.Fixed.Index
              (Item (Tab_1 + 1 .. Item'Last), [ASCII.HT]));
         Tab_3 : constant Natural :=
           (if Tab_2 = 0 then 0
            else Ada.Strings.Fixed.Index
              (Item (Tab_2 + 1 .. Item'Last), [ASCII.HT]));
      begin
         if Tab_2 = 0 then
            return;
         elsif Item (Item'First .. Tab_1 - 1) = "E" then
            Add (Result.Events, Item (Tab_1 + 1 .. Tab_2 - 1),
                 Max_Event_Keys,
                 Natural'Value (Item (Tab_2 + 1 .. Item'Last)));
         elsif Item (Item'First .. Tab_1 - 1) = "H" and then Tab_3 /= 0 then
            for Kind in Host_Kind loop
               if Item (Tab_1 + 1 .. Tab_2 - 1) = Kind_Tag (Kind) then
                  Add (Result.Hosts (Kind), Item (Tab_2 + 1 .. Tab_3 - 1),
                       Max_Host_Keys,
                       Natural'Value (Item (Tab_3 + 1 .. Item'Last)));
               end if;
            end loop;
         end if;
      exception
         when Constraint_Error =>
            null;   --  a damaged line is one count less, not the hour
      end Line;
   begin
      for Index in Text'Range loop
         if Text (Index) = ASCII.LF then
            Line (Text (First .. Index - 1));
            First := Index + 1;
         end if;
      end loop;
      if First <= Text'Last then
         Line (Text (First .. Text'Last));
      end if;
      return Result;
   end Parse;

   function Read_File (Path : String) return String is
      File   : Ada.Text_IO.File_Type;
      Result : Unbounded_String;
   begin
      if not Ada.Directories.Exists (Path) then
         return "";
      end if;
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (File) loop
         Append (Result, Ada.Text_IO.Get_Line (File) & ASCII.LF);
      end loop;
      Ada.Text_IO.Close (File);
      return To_String (Result);
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return "";
   end Read_File;

   --  Replaced whole: written beside it, then renamed over it.
   function Write (Base, Stamp : String; Counts : Hour_Counts) return Boolean
   is
      Path : constant String := Hour_Path (Base, Stamp);
      Temp : constant String := Path & ".tmp";
      File : Ada.Text_IO.File_Type;
      Done : Boolean := False;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Temp);
      Ada.Text_IO.Put (File, Image (Counts));
      Ada.Text_IO.Close (File);
      GNAT.OS_Lib.Rename_File (Temp, Path, Done);
      return Done;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return False;
   end Write;

   procedure Prune (Base : String) is
      Root   : constant String := Ada.Directories.Compose (Base, "stats");
      Cutoff : constant String :=
        Hour_Stamp
          (Ada.Calendar.Clock - Duration (Retention_Days) * 86_400.0)
          (1 .. 8);
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      Ada.Directories.Start_Search
        (Search, Root, "",
         [Ada.Directories.Directory => True, others => False]);
      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Item);
         begin
            if Name'Length = 8 and then Name < Cutoff then
               Ada.Directories.Delete_Tree (Ada.Directories.Full_Name (Item));
            end if;
         end;
      end loop;
      Ada.Directories.End_Search (Search);
   end Prune;

   procedure Configure (Base : String) is
      Stamp : constant String := Hour_Stamp (Ada.Calendar.Clock);
   begin
      Store.Set (Base, Stamp, Parse (Read_File (Hour_Path (Base, Stamp))));
   exception
      when others =>
         Store.Set (Base, Stamp, (others => <>));
   end Configure;

   procedure Count_Event (Level, Context, Event, Reason : String) is
   begin
      Store.Event
        (Hour_Stamp (Ada.Calendar.Clock),
         Event_Key (Level, Context, Event, Reason));
   exception
      when others =>
         null;
   end Count_Event;

   procedure Count_Inbound (Host, Activity_ID, Inbox : String) is
   begin
      Store.Inbound
        (Hour_Stamp (Ada.Calendar.Clock),
         Clean (if Host = "" then "unknown" else Host),
         Activity_ID & " " & Inbox);
   exception
      when others =>
         null;
   end Count_Inbound;

   procedure Count_Host (Kind : Host_Kind; Host : String) is
   begin
      Store.Host
        (Hour_Stamp (Ada.Calendar.Clock), Kind,
         Clean (if Host = "" then "unknown" else Host));
   exception
      when others =>
         null;
   end Count_Host;

   function Flush return Boolean is
      Base : constant String := Store.Root;
      This_Stamp, Last_Stamp : Unbounded_String;
      This_Hour, Last_Hour   : Hour_Counts;
      Done : Boolean := True;
   begin
      if Base = "" then
         return True;
      end if;
      Store.Take (This_Stamp, This_Hour, Last_Stamp, Last_Hour);
      if Length (Last_Stamp) > 0 then
         if Write (Base, To_String (Last_Stamp), Last_Hour) then
            Store.Written (To_String (Last_Stamp));
         else
            Done := False;
         end if;
      end if;
      if Length (This_Stamp) > 0
        and then not Write (Base, To_String (This_Stamp), This_Hour)
      then
         Done := False;
      end if;
      Prune (Base);
      return Done;
   exception
      when others =>
         return False;
   end Flush;

   function Read_Hour (Stamp : String) return Hour_Counts is
      Found  : Boolean;
      Counts : Hour_Counts;
      Base   : constant String := Store.Root;
   begin
      Store.Get (Stamp, Found, Counts);
      if Found or else Base = "" then
         return Counts;
      end if;
      return Parse (Read_File (Hour_Path (Base, Stamp)));
   exception
      when others =>
         return (others => <>);
   end Read_Hour;

   function Started_At return Ada.Calendar.Time is (Start);

end Stabbypossum_Stats;
