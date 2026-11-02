with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces;

with GNAT.MD5;
with GNAT.SHA256;

with Stabbypossum_FS;
with Stabbypossum_Graph_Repair;
with Stabbypossum_HTTP_Signature_Boundary;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_Storage;
with Stabbypossum_URL_Helpers;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Followers_Sync is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   Here        : constant String :=
     "src/activitypub/stabbypossum_followers_sync.adb";
   Header_Name : constant String := "collection-synchronization";
   Once_An_Hour : constant Duration := 3_600.0;
   Every        : constant Duration := 60.0;
   Last_Run     : Ada.Calendar.Time := Ada.Calendar.Time_Of (1970, 1, 1);

   function Folder (Config : Stabbypossum_Server_Config.Server_Config)
     return String is
     (Ada.Directories.Compose (To_String (Config.Basedir), "followers-sync"));

   --  When a sender's list was last read.
   function Checked_Folder (Config : Stabbypossum_Server_Config.Server_Config)
     return String is
     (Ada.Directories.Compose (Folder (Config), "checked"));

   function Unix_Now return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   function Lower (S : String) return String
     renames Ada.Characters.Handling.To_Lower;

   --  "https://host:port" of an address, or "" when it has none.
   function Origin (URL : String) return String is
      Scheme_End : constant Natural := Ada.Strings.Fixed.Index (URL, "://");
      Slash      : Natural;
   begin
      if Scheme_End = 0 then
         return "";
      end if;
      Slash := Ada.Strings.Fixed.Index (URL, "/", Scheme_End + 3);
      return Lower (if Slash = 0 then URL else URL (URL'First .. Slash - 1));
   end Origin;

   --  The quoted value of Name in a header of the signature syntax,
   --  name="value", ...; "" when it is not there.
   function Param (Header, Name : String) return String is
      Wanted : constant String := Lower (Name) & "=""";
      Low    : constant String := Lower (Header);
      From   : Positive := Low'First;
      At_Pos : Natural;
      Stop   : Natural;
   begin
      loop
         At_Pos := Ada.Strings.Fixed.Index (Low (From .. Low'Last), Wanted);
         exit when At_Pos = 0;
         if At_Pos = Low'First
           or else Low (At_Pos - 1) in ' ' | ',' | ASCII.HT
         then
            Stop := Ada.Strings.Fixed.Index
              (Header (At_Pos + Wanted'Length .. Header'Last), """");
            return (if Stop = 0 then ""
                    else Header (At_Pos + Wanted'Length .. Stop - 1));
         end if;
         From := At_Pos + 1;
      end loop;
      return "";
   exception
      when others =>
         return "";
   end Param;

   function Header_Value (Request : Stabbypossum_JSON.Value; Name : String)
     return String
   is
      Map : constant Stabbypossum_JSON.Value := Field (Request, "headers");
   begin
      if Kind (Map) = Object_Value
        and then Kind (Field (Map, Name)) = String_Value
      then
         return Get (Field (Map, Name));
      end if;
      return "";
   end Header_Value;

   --  Every signature the request carries names the header: one that
   --  left it out could be replayed with another.
   function Signed (Request : Stabbypossum_JSON.Value) return Boolean is
      Cavage : constant String := Header_Value (Request, "signature");
      Modern : constant String := Header_Value (Request, "signature-input");
   begin
      if Cavage = "" and then Modern = "" then
         return False;
      end if;
      if Modern /= ""
        and then Ada.Strings.Fixed.Index
          (Lower (Modern), """" & Header_Name & """") = 0
      then
         return False;
      end if;
      if Cavage /= "" then
         declare
            use Stabbypossum_HTTP_Signature_Boundary;
            Parsed : Legacy_Signature_Parameters;
            Status : Legacy_Parse_Status;
         begin
            Parse_Legacy (Cavage, Parsed, Status);
            if Status /= Legacy_Parse_OK
              or else Ada.Strings.Fixed.Index
                (" " & Lower (To_String (Parsed.Headers)) & " ",
                 " " & Header_Name & " ") = 0
            then
               return False;
            end if;
         end;
      end if;
      return True;
   end Signed;

   procedure Note
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Request : Stabbypossum_JSON.Value;
      Signer  : String)
   is
      Header     : constant String := Header_Value (Request, Header_Name);
      Actor      : constant String :=
        Stabbypossum_URL_Helpers.Strip_Key_Fragment (Signer);
      Collection : constant String := Param (Header, "collectionId");
      URL        : constant String := Param (Header, "url");
      Digest     : constant String := Lower (Param (Header, "digest"));
      Item       : Stabbypossum_JSON.Value;
   begin
      if Header = "" then
         return;
      end if;
      --  The list is asked of the sender's own server, and of no other.
      if Collection = "" or else URL = "" or else Digest = ""
        or else Actor = ""
        or else not Signed (Request)
        or else Origin (URL) = ""
        or else Origin (URL) /= Origin (Actor)
        or else Origin (Collection) /= Origin (Actor)
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "followers.sync",
            Event   => "header-ignored",
            Reason  => "not-signed-or-not-theirs",
            File    => Here,
            Line    => 1,
            Site    => "xulf-8fcf0001-6b2e-4d1a-9c55-2f7e0a1b3c4d",
            Extra   =>
              Stabbypossum_Log.Field ("signer", Signer)
              & Stabbypossum_Log.Field ("url", (if URL = "" then "n/a" else URL)),
            Required_Fields => "signer,url");
         return;
      end if;
      Item := Create_Object;
      Set_Field (Item, "actor", Actor);
      Set_Field (Item, "collection", Collection);
      Set_Field (Item, "url", URL);
      Set_Field (Item, "digest", Digest);
      Set_Field (Item, "received", Create (Interfaces.Integer_64 (Unix_Now)));
      if not Stabbypossum_FS.Create_Path_Under
          (To_String (Config.Basedir), Folder (Config))
        or else not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (To_String (Config.Basedir),
           Ada.Directories.Compose (Folder (Config), GNAT.MD5.Digest (Actor)),
           Write (Item))
      then
         Stabbypossum_Log.Warn_XULF
           (Context => "followers.sync",
            Event   => "not-noted",
            Reason  => "write-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("retry", "next-delivery"),
            Required_Fields => "actor,retry");
      end if;
   exception
      when others =>
         null;
   end Note;

   function Digest (IDs : String) return String is
      Sum   : GNAT.SHA256.Binary_Message_Digest := (others => 0);
      Hex   : constant String := "0123456789abcdef";
      First : Positive := IDs'First;
      Last  : Natural;
   begin
      while First <= IDs'Last loop
         Last := Ada.Strings.Fixed.Index (IDs (First .. IDs'Last), "" & ASCII.LF);
         if Last = 0 then
            Last := IDs'Last + 1;
         end if;
         if Last > First then
            declare
               One : constant GNAT.SHA256.Binary_Message_Digest :=
                 GNAT.SHA256.Digest (IDs (First .. Last - 1));
            begin
               for Index in Sum'Range loop
                  Sum (Index) := Sum (Index) xor One (Index);
               end loop;
            end;
         end if;
         First := Last + 1;
      end loop;
      return Result : String (1 .. 2 * Sum'Length) do
         for Index in Sum'Range loop
            declare
               Byte : constant Natural := Natural (Sum (Index));
               At_Pos : constant Positive :=
                 2 * Natural (Index - Sum'First) + 1;
            begin
               Result (At_Pos)     := Hex (Hex'First + Byte / 16);
               Result (At_Pos + 1) := Hex (Hex'First + Byte mod 16);
            end;
         end loop;
      end return;
   end Digest;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   type Follow_State is (None, Pending, Accepted);

   function State_Of (User : Stabbypossum_Storage.User; Actor : String)
     return Follow_State
   is
      Follow : Stabbypossum_JSON.Value;
   begin
      if not Stabbypossum_Storage.Get_Following (User, Actor, Follow) then
         return None;
      end if;
      return (if String_Field (Follow, "type") = "Accept" then Accepted
              else Pending);
   end State_Of;

   --  The ids of the partial collection, one a line; Ok is False when it
   --  could not be read.  A first page is followed when the items are
   --  not inline, on the sender's server only.
   function Listed
     (Config : Stabbypossum_Server_Config.Server_Config;
      Signer : Stabbypossum_Storage.User;
      URL    : String;
      Ok     : out Boolean) return String
   is
      Ids : Unbounded_String;

      function Fetch (Address : String; Page : out Stabbypossum_JSON.Value)
        return Boolean
      is
         Result : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
           Stabbypossum_S2S_HTTP.Signed_Request
             (Config, Signer, "GET", Address, Timeout => 10.0);
      begin
         if Result.Status not in 200 .. 299 then
            return False;
         end if;
         Page := Read (To_String (Result.Payload));
         return Kind (Page) = Object_Value;
      exception
         when others =>
            return False;
      end Fetch;

      procedure Take (Page : Stabbypossum_JSON.Value) is
         List : Stabbypossum_JSON.Value := Field (Page, "orderedItems");
      begin
         if Kind (List) /= Array_Value then
            List := Field (Page, "items");
         end if;
         if Kind (List) /= Array_Value then
            return;
         end if;
         for Index in 1 .. Length (List) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Element (List, Index);
               ID   : constant String :=
                 (if Kind (Item) = String_Value then Get (Item)
                  else String_Field (Item, "id"));
            begin
               if ID /= "" then
                  Append (Ids, ID & ASCII.LF);
               end if;
            end;
         end loop;
      end Take;

      Page  : Stabbypossum_JSON.Value;
      First : Stabbypossum_JSON.Value;
   begin
      Ok := Fetch (URL, Page);
      if not Ok then
         return "";
      end if;
      if Kind (Field (Page, "orderedItems")) = Array_Value
        or else Kind (Field (Page, "items")) = Array_Value
      then
         Take (Page);
      else
         First := Field (Page, "first");
         if Kind (First) = Object_Value then
            Take (First);
         elsif Kind (First) = String_Value
           and then Origin (Get (First)) = Origin (URL)
           and then Fetch (Get (First), Page)
         then
            Take (Page);
         else
            Ok := Kind (First) = Null_Value;
         end if;
      end if;
      return To_String (Ids);
   end Listed;

   function In_List (Ids, ID : String) return Boolean is
     (Ada.Strings.Fixed.Index (ASCII.LF & Ids, ASCII.LF & ID & ASCII.LF) > 0);

   --  The Accept written when the sender says a follow stands: the shape
   --  an Accept received is kept in, so an Unfollow undoes it the same way.
   function Accept_Of (User : Stabbypossum_Storage.User; Actor : String)
     return Stabbypossum_JSON.Value
   is
      Follow : Stabbypossum_JSON.Value := Create_Object;
      Result : Stabbypossum_JSON.Value := Create_Object;
   begin
      Set_Field (Follow, "type", String'("Follow"));
      Set_Field (Follow, "actor", To_String (User.Actor));
      Set_Field (Follow, "object", Actor);
      Set_Field (Result, "type", String'("Accept"));
      Set_Field (Result, "actor", Actor);
      Set_Field (Result, "object", Follow);
      return Result;
   end Accept_Of;

   procedure Reconcile
     (Config : Stabbypossum_Server_Config.Server_Config;
      Item   : Stabbypossum_JSON.Value)
   is
      Actor      : constant String := String_Field (Item, "actor");
      Wanted     : constant String := Lower (String_Field (Item, "digest"));
      URL        : constant String := String_Field (Item, "url");
      Received   : constant Long_Long_Integer :=
        (if Kind (Field (Item, "received")) = Integer_Value
         then Get (Field (Item, "received")) else 0);
      Ours       : Unbounded_String;
      Signer     : Stabbypossum_Storage.User;
      Has_Signer : Boolean := False;
      Ids        : Unbounded_String;
      Ok         : Boolean;
      Accepted_N, Refollowed, Forgotten, Restored, Skipped : Natural := 0;

      procedure Gather (UID : String) is
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User (Config, UID, User) then
            return;
         end if;
         if not Has_Signer then
            Signer := User;
            Has_Signer := True;
         end if;
         if State_Of (User, Actor) = Accepted then
            Append (Ours, To_String (User.Actor) & ASCII.LF);
            Signer := User;
         end if;
      end Gather;

      --  A follow written after the header was sent is newer than what
      --  the sender counted: left as it is.
      function Fresh (User : Stabbypossum_Storage.User) return Boolean is
         Path : constant String :=
           Stabbypossum_Storage.Following_Path (User, Actor);
      begin
         return Stabbypossum_FS.Exists (Path)
           and then Long_Long_Integer
             (Ada.Calendar.Conversions.To_Unix_Time
                (Stabbypossum_FS.Modification_Time (Path))) >= Received;
      exception
         when others =>
            return True;
      end Fresh;

      procedure Mend (UID : String) is
         User   : Stabbypossum_Storage.User;
         Listed_Here : Boolean;
         Sent   : Boolean;
      begin
         if not Stabbypossum_Storage.Open_User (Config, UID, User) then
            return;
         end if;
         Listed_Here := In_List (To_String (Ids), To_String (User.Actor));
         case State_Of (User, Actor) is
            when Accepted =>
               if not Listed_Here then
                  if Fresh (User) then
                     Skipped := Skipped + 1;
                  else
                     --  Forgotten first: the Follow sent again is then
                     --  kept as one waiting, and its Accept is taken.
                     Sent := Stabbypossum_Storage.Delete_Following (User, Actor)
                       and then Stabbypossum_Graph_Repair.Refollow
                         (Config, User, Actor);
                     if Sent then
                        Refollowed := Refollowed + 1;
                     else
                        Forgotten := Forgotten + 1;
                     end if;
                  end if;
               end if;
            when Pending =>
               if Listed_Here then
                  if Stabbypossum_Storage.Add_Following
                      (Config, User, Actor, Accept_Of (User, Actor))
                    and then Stabbypossum_Storage.Enqueue_Collect_Outbox
                      (User, Actor)
                  then
                     Accepted_N := Accepted_N + 1;
                  end if;
               end if;
            when None =>
               if Listed_Here then
                  if Stabbypossum_Graph_Repair.Refused (Config, User, Actor)
                  then
                     Skipped := Skipped + 1;
                  elsif Stabbypossum_Storage.Add_Following
                      (Config, User, Actor, Accept_Of (User, Actor))
                    and then Stabbypossum_Storage.Enqueue_Collect_Outbox
                      (User, Actor)
                  then
                     Restored := Restored + 1;
                  end if;
               end if;
         end case;
      exception
         when others =>
            Skipped := Skipped + 1;
      end Mend;

      Known : Stabbypossum_JSON.Value;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, Gather'Access);
      if Digest (To_String (Ours)) = Wanted or else not Has_Signer then
         return;
      end if;

      --  The header has to name the followers of the actor that signed
      --  it.
      if not Stabbypossum_Storage.Get_Object (Config, Actor, Known)
        and then Stabbypossum_S2S_HTTP.Actor_Request
          (Config, Signer, Actor, Known) not in 200 .. 299
      then
         return;
      end if;
      if String_Field (Known, "followers") /= String_Field (Item, "collection")
      then
         Stabbypossum_Log.Info_XULF
           (Context => "followers.sync",
            Event   => "header-ignored",
            Reason  => "collection-not-the-signers",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "actor,retry");
         return;
      end if;

      Ids := To_Unbounded_String (Listed (Config, Signer, URL, Ok));
      if not Ok then
         Stabbypossum_Log.Warn_XULF
           (Context => "followers.sync",
            Event   => "list-not-read",
            Reason  => "fetch-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("actor", Actor)
              & Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field ("retry", "next-header"),
            Required_Fields => "actor,url,retry");
         return;
      end if;

      Stabbypossum_Storage.For_Each_Local_User (Config, Mend'Access);
      Stabbypossum_Log.Info_XULF
        (Context => "followers.sync",
         Event   => "mended",
         Reason  => "digest-differed",
         File    => Here,
         Line    => 1,
         Extra   =>
           Stabbypossum_Log.Field ("actor", Actor)
           & Stabbypossum_Log.Field ("accepted", Accepted_N)
           & Stabbypossum_Log.Field ("refollowed", Refollowed)
           & Stabbypossum_Log.Field ("forgotten", Forgotten)
           & Stabbypossum_Log.Field ("restored", Restored)
           & Stabbypossum_Log.Field ("skipped", Skipped)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields =>
           "actor,accepted,refollowed,forgotten,restored,skipped,retry");
   end Reconcile;

   procedure Run (Config : Stabbypossum_Server_Config.Server_Config) is
      Base : constant String := To_String (Config.Basedir);

      procedure One (Name : String) is
         Path    : constant String := Ada.Directories.Compose (Folder (Config), Name);
         Checked : constant String :=
           Ada.Directories.Compose (Checked_Folder (Config), Name);
         Item    : Stabbypossum_JSON.Value;
      begin
         if Name = "checked" or else Name (Name'First) = '.' then
            return;
         end if;
         --  Left waiting until an hour has passed since the last read.
         if Stabbypossum_FS.Exists (Checked)
           and then Ada.Calendar.Clock - Stabbypossum_FS.Modification_Time (Checked)
             < Once_An_Hour
         then
            return;
         end if;
         Item := Read (Stabbypossum_FS.Read_Text_File_Under (Base, Path));
         if not Stabbypossum_FS.Create_Path_Under (Base, Checked_Folder (Config))
           or else not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
             (Base, Checked, String_Field (Item, "actor"))
           or else not Stabbypossum_FS.Delete_File_Under (Base, Path)
         then
            Stabbypossum_Log.Error_XULF
              (Context => "followers.sync",
               Event   => "not-consumed",
               Reason  => "write-or-delete-failed",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("file", Name)
                 & Stabbypossum_Log.Field ("retry", "true"),
               Required_Fields => "file,retry");
            return;
         end if;
         if Kind (Item) = Object_Value then
            Reconcile (Config, Item);
         end if;
      exception
         when Error : others =>
            Stabbypossum_Log.Error_XULF
              (Context => "followers.sync",
               Event   => "failed",
               Reason  => "exception",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("file", Name)
                 & Stabbypossum_Log.Field
                     ("exception", Ada.Exceptions.Exception_Name (Error))
                 & Stabbypossum_Log.Field ("retry", "next-header"),
               Required_Fields => "file,exception,retry");
      end One;
      Names : Name_Vectors.Vector;

      procedure Collect (Name : String) is
      begin
         Names.Append (Name);
      end Collect;
   begin
      if Ada.Calendar.Clock - Last_Run < Every
        or else not Stabbypossum_FS.Exists (Folder (Config))
      then
         return;
      end if;
      Last_Run := Ada.Calendar.Clock;
      --  The names first: the files are removed as they are read.
      if Stabbypossum_FS.Scan_Names_Under (Folder (Config), Collect'Access) then
         for Name of Names loop
            One (Name);
         end loop;
      end if;
   exception
      when others =>
         null;
   end Run;

end Stabbypossum_Followers_Sync;
