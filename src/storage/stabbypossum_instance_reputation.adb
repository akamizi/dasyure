with Ada.Calendar.Conversions;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with Ada.Calendar;
with Ada.Directories;
with Interfaces.C;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_Storage;
with Stabbypossum_URL_Helpers;
with Native_JSON_Values;
with Stabbypossum_JSON; use Stabbypossum_JSON;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Instance_Reputation is

   Schema : constant := 1;

   --  Long enough that a burst of votes does not rescan the directory
   --  once per message, short enough that the prior follows the
   --  federation rather than lagging a day behind it.
   Cache_Seconds : constant := 60;

   function Digest (Host : String) return String is
     (GNAT.MD5.Digest (Host));

   function Directory (Base : String) return String is
     (Ada.Directories.Compose (Base, "reputation"));

   function Path (Base, Host : String) return String is
     (Ada.Directories.Compose (Directory (Base), Digest (Host) & ".json"));

   function Now_Seconds return Long_Long_Integer is
     (Long_Long_Integer
        (Interfaces.C.long'
           (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock))));

   function Field_Name (Kind : Vote_Kind) return String is
     (case Kind is
        when Liked    => "likes",
        when Disliked => "dislikes");

   --  A host's file, or an empty one.  A file we cannot read is an
   --  empty one too: a reputation that fails to load must not invent
   --  an opinion, and no opinion is the harmless answer.
   function Load (Base, Host : String) return Value is
      File : constant String := Path (Base, Host);
   begin
      if not Stabbypossum_FS.Exists_Under (Base, File) then
         return Create_Object;
      end if;
      declare
         Root : constant Value :=
           Read (Stabbypossum_FS.Read_Text_File_Under (Base, File));
      begin
         if Kind (Root) /= Object_Value then
            return Create_Object;
         end if;
         return Root;
      end;
   exception
      when others =>
         return Create_Object;
   end Load;

   --  Sum the values and count the keys of one of the two maps.  The
   --  sum is L or D; the key count is how many different people said
   --  so, which is the only place breadth can come from.
   procedure Tally
     (Root   : Value;
      Kind   : Vote_Kind;
      Total  : out Natural;
      Voters : out Natural)
   is
      Sum  : Natural := 0;
      Keys : Natural := 0;

      procedure Count (Name : String; Data : Value) is
         pragma Unreferenced (Name);
      begin
         if Stabbypossum_JSON.Kind (Data) = Integer_Value then
            declare
               N : constant Integer := Get (Data);
            begin
               if N > 0 and then Sum <= Natural'Last - N then
                  Sum := Sum + N;
                  Keys := Keys + 1;
               end if;
            end;
         end if;
      end Count;
   begin
      Total := 0;
      Voters := 0;
      if not Has_Field (Root, Field_Name (Kind)) then
         return;
      end if;
      declare
         Map : constant Value := Field (Root, Field_Name (Kind));
      begin
         if Stabbypossum_JSON.Kind (Map) /= Object_Value then
            return;
         end if;
         Iterate (Map, Count'Access);
      end;
      Total := Sum;
      Voters := Keys;
   exception
      when others =>
         Total := 0;
         Voters := 0;
   end Tally;

   function Vote
     (Base : String;
      Host : String;
      UID  : String;
      Kind : Vote_Kind;
      Undo : Boolean) return Boolean
   is
      Root : Value := Load (Base, Host);
      Map  : Value;
      Held : Natural := 0;
   begin
      if Host = "" or else UID = "" then
         return False;
      end if;

      if Has_Field (Root, Field_Name (Kind))
        and then Stabbypossum_JSON.Kind (Field (Root, Field_Name (Kind))) =
          Object_Value
      then
         Map := Field (Root, Field_Name (Kind));
      else
         Map := Create_Object;
      end if;

      if Has_Field (Map, UID)
        and then Stabbypossum_JSON.Kind (Field (Map, UID)) = Integer_Value
      then
         declare
            N : constant Integer := Get (Field (Map, UID));
         begin
            Held := (if N > 0 then Natural (N) else 0);
         end;
      end if;

      if Undo then
         if Held = 0 then
            --  Nothing to take back.  Saying so is not a failure: an
            --  undo of something that was never there has already
            --  reached the state it was asking for.
            return True;
         end if;
         Held := Held - 1;
         if Held = 0 then
            --  The last one goes, and so does the person: they are no
            --  longer one of the voices that count towards breadth.
            Unset_Field (Map, UID);
         else
            Set_Field (Map, UID, Integer (Held));
         end if;
      else
         if Held = Natural'Last then
            return False;
         end if;
         Set_Field (Map, UID, Integer (Held + 1));
      end if;

      Set_Field (Root, Field_Name (Kind), Map);
      Set_Field (Root, "schema", Integer'(Schema));
      Set_Field (Root, "host", Host);
      if not Has_Field (Root, "since") then
         Set_Field (Root, "since", Integer (Now_Seconds));
      end if;

      return Stabbypossum_FS.Create_Path_Under (Base, Directory (Base))
        and then Stabbypossum_FS.Write_Text_File_Under
          (Base, Path (Base, Host), Write (Root));
   exception
      when others =>
         return False;
   end Vote;

   --  The prior, and the one thing here that reads every host.
   Cached_Rate  : Stabbypossum_Tarpit_Policy.Basis_Points := 0;
   Cached_At    : Long_Long_Integer := 0;
   Cache_Loaded : Boolean := False;

   package Host_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Ada.Strings.Unbounded.Unbounded_String,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=",
      "="             => Ada.Strings.Unbounded."=");

   function Marker_Path (Base : String) return String is
     (Ada.Directories.Compose (Directory (Base), "rebuilt.json"));

   function Rebuild_Needed
     (Config : Stabbypossum_Server_Config.Server_Config) return Boolean
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      File : constant String := Marker_Path (Base);
   begin
      if not Stabbypossum_FS.Exists_Under (Base, File) then
         return True;
      end if;
      declare
         Root : constant Value :=
           Read (Stabbypossum_FS.Read_Text_File_Under (Base, File));
      begin
         return Stabbypossum_JSON.Kind (Root) /= Object_Value
           or else not Is_Integer_Field (Root, "schema")
           or else Integer'(Get (Root, "schema")) /= Schema;
      end;
   exception
      when others =>
         --  A marker we cannot read is a marker we do not have, and
         --  rebuilding again is free.
         return True;
   end Rebuild_Needed;

   function Rebuild
     (Config : Stabbypossum_Server_Config.Server_Config) return Natural
   is
      Base : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Basedir);
      Local : constant String :=
        Ada.Strings.Unbounded.To_String (Config.Host);
      Hosts   : Host_Maps.Map;
      Current : Vote_Kind := Liked;
      Who     : Ada.Strings.Unbounded.Unbounded_String;
      Written : Natural := 0;

      --  One cached object: its id is the URL it came from, and the
      --  host in that URL is the whole point of reading it.
      procedure Observe (File : String) is
         Root : Value;
      begin
         Root := Read (Stabbypossum_FS.Read_Text_File_Under (Base, File));
         if Stabbypossum_JSON.Kind (Root) /= Object_Value
           or else not Is_String_Field (Root, "id")
         then
            return;
         end if;
         declare
            Host : constant String :=
              Stabbypossum_URL_Helpers.Hostname_From_URL
                (String'(Get (Root, "id")));
            UID  : constant String := Ada.Strings.Unbounded.To_String (Who);
            Entry_JSON : Value;
            Map        : Value;
            Held       : Integer := 0;
         begin
            if Host = "" or else Host = Local then
               return;
            end if;
            if Hosts.Contains (Host) then
               Entry_JSON := Read
                 (Ada.Strings.Unbounded.To_String (Hosts.Element (Host)));
            else
               Entry_JSON := Create_Object;
               Set_Field (Entry_JSON, "schema", Integer'(Schema));
               Set_Field (Entry_JSON, "host", Host);
               Set_Field (Entry_JSON, "since", Integer (Now_Seconds));
               Set_Field (Entry_JSON, "likes", Create_Object);
               Set_Field (Entry_JSON, "dislikes", Create_Object);
            end if;
            Map := Field (Entry_JSON, Field_Name (Current));
            if Has_Field (Map, UID)
              and then Stabbypossum_JSON.Kind (Field (Map, UID)) = Integer_Value
            then
               Held := Get (Field (Map, UID));
            end if;
            Set_Field (Map, UID, Integer'(Held + 1));
            Set_Field (Entry_JSON, Field_Name (Current), Map);
            Hosts.Include
              (Host,
               Ada.Strings.Unbounded.To_Unbounded_String (Write (Entry_JSON)));
         end;
      exception
         when others =>
            null;
      end Observe;

      procedure Read_User (UID : String) is
         Ignored : Boolean;
      begin
         Who := Ada.Strings.Unbounded.To_Unbounded_String (UID);
         for Kind in Vote_Kind loop
            Current := Kind;
            Ignored := Stabbypossum_FS.Scan_Immediate_Files_Under
              (Ada.Directories.Compose
                 (Ada.Directories.Compose
                    (Ada.Directories.Compose (Base, "user"), UID),
                  (case Kind is
                     when Liked    => "admire",
                     when Disliked => "dislike")),
               Observe'Access);
         end loop;
      end Read_User;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, Read_User'Access);

      if not Stabbypossum_FS.Create_Path_Under (Base, Directory (Base)) then
         return 0;
      end if;
      for Position in Hosts.Iterate loop
         if Stabbypossum_FS.Write_Text_File_Under
           (Base, Path (Base, Host_Maps.Key (Position)),
            Ada.Strings.Unbounded.To_String
              (Host_Maps.Element (Position)))
         then
            Written := Written + 1;
         end if;
      end loop;

      --  Written last and only after every host is on disk, so an
      --  interrupted rebuild is simply one that has not happened.
      declare
         Marker : Value := Create_Object;
      begin
         Set_Field (Marker, "schema", Integer'(Schema));
         Set_Field (Marker, "hosts", Integer (Written));
         Set_Field (Marker, "at", Integer (Now_Seconds));
         if not Stabbypossum_FS.Write_Text_File_Under
           (Base, Marker_Path (Base), Write (Marker))
         then
            return Written;
         end if;
      end;

      --  The prior was computed from whatever was there before.
      Cache_Loaded := False;
      return Written;
   exception
      when others =>
         return Written;
   end Rebuild;

   function Base_Rate
     (Base : String) return Stabbypossum_Tarpit_Policy.Basis_Points
   is
      Now : constant Long_Long_Integer := Now_Seconds;
      Likes_Total    : Natural := 0;
      Dislikes_Total : Natural := 0;
      Complete       : Boolean;

      procedure Accumulate (File : String) is
         Root : Value;
         L, D, V : Natural;
      begin
         if File'Length < 6
           or else File (File'Last - 4 .. File'Last) /= ".json"
           or else Ada.Directories.Simple_Name (File) = "rebuilt.json"
         then
            return;
         end if;
         Root := Read (Stabbypossum_FS.Read_Text_File_Under (Base, File));
         if Stabbypossum_JSON.Kind (Root) /= Object_Value then
            return;
         end if;
         Tally (Root, Liked, L, V);
         Tally (Root, Disliked, D, V);
         if Likes_Total <= Natural'Last - L then
            Likes_Total := Likes_Total + L;
         end if;
         if Dislikes_Total <= Natural'Last - D then
            Dislikes_Total := Dislikes_Total + D;
         end if;
      exception
         when others =>
            null;
      end Accumulate;
   begin
      if Cache_Loaded and then Now - Cached_At < Cache_Seconds then
         return Cached_Rate;
      end if;

      Complete := Stabbypossum_FS.Scan_Immediate_Files_Under
        (Directory (Base), Accumulate'Access);
      if not Complete then
         --  A partial scan is a wrong rate, and a wrong prior punishes
         --  or spares the whole federation at once.  Keep whatever was
         --  last known good rather than publishing a guess.
         return (if Cache_Loaded then Cached_Rate else 0);
      end if;

      declare
         Observed : constant Natural := Likes_Total + Dislikes_Total;
      begin
         Cached_Rate :=
           (if Observed = 0 then 0
            elsif Dislikes_Total >= Observed
              then Stabbypossum_Tarpit_Policy.Basis_Points'Last
            else Stabbypossum_Tarpit_Policy.Basis_Points
              (10_000 * Long_Long_Integer (Dislikes_Total)
               / Long_Long_Integer (Observed)));
         Cached_At := Now;
         Cache_Loaded := True;
      end;
      return Cached_Rate;
   exception
      when others =>
         return (if Cache_Loaded then Cached_Rate else 0);
   end Base_Rate;

   function Standing
     (Base        : String;
      Host        : String;
      Local_Users : Natural;
      Opaque      : Boolean)
      return Stabbypossum_Tarpit_Policy.Sender_Standing
   is
      Root : constant Value := Load (Base, Host);
      L, D, Liked_By, Disliked_By : Natural;

      function Capped (N : Natural) return Stabbypossum_Tarpit_Policy.Vote_Count
      is (if N > Stabbypossum_Tarpit_Policy.Vote_Count'Last
          then Stabbypossum_Tarpit_Policy.Vote_Count'Last
          else Stabbypossum_Tarpit_Policy.Vote_Count (N));
   begin
      Tally (Root, Liked, L, Liked_By);
      Tally (Root, Disliked, D, Disliked_By);
      return
        (Instance_Is_Opaque => Opaque,
         Likes              => Capped (L),
         Dislikes           => Capped (D),
         Dislike_Voters     => Capped (Disliked_By),
         Local_Users        => Capped (Local_Users),
         Base_Rate          => Base_Rate (Base));
   exception
      when others =>
         --  Unreadable reputation is no reputation.  Opacity is a fact
         --  from elsewhere and survives.
         return (Instance_Is_Opaque => Opaque, others => <>);
   end Standing;

end Stabbypossum_Instance_Reputation;
