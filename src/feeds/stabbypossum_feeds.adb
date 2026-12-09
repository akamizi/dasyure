with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Interfaces;
with Interfaces.C;
with GNAT.MD5;
with GNAT.SHA256;
with Native_HTTP_Client;
with Stabbypossum_Byte_Strings;
with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Feed_Helpers;
with Stabbypossum_Feed_Parser;
with Stabbypossum_FS;
with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Queue;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_WordPress_Feed_Parser;

package body Stabbypossum_Feeds is
   use type Stabbypossum_JSON.Value_Kind;
   use type Ada.Calendar.Time;

   Here : constant String := "src/feeds/stabbypossum_feeds.adb";
   Ellipsis : constant String :=
     Character'Val (16#E2#) & Character'Val (16#80#) & Character'Val (16#A6#);

   Fetch_Timeout : constant Duration := 8.0;
   --  Entries read from the top of a feed at each reading.
   Read_Entries : constant := 50;
   --  Identities remembered, newest first: enough for any feed's window.
   Max_Seen : constant := 1_000;
   --  The text of an entry is posted whole up to Max_Words; longer, it is
   --  cut at the full stop nearest to word Cut_Words.
   Max_Words : constant := 500;
   Cut_Words : constant := 300;
   Max_Image_Bytes   : constant := 2 * 1_048_576;
   Max_Avatar_Bytes  : constant := 1_048_576;
   Unreachable_After : constant := 3 * 86_400;

   --  Every change to a feed.json goes through here: the reading of a
   --  feed, the administrator's NSFW switch, the removal.
   protected State_Gate is
      entry Lock;
      procedure Unlock;
   private
      Busy : Boolean := False;
   end State_Gate;

   protected body State_Gate is
      entry Lock when not Busy is
      begin
         Busy := True;
      end Lock;

      procedure Unlock is
      begin
         Busy := False;
      end Unlock;
   end State_Gate;

   function Now return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   function Image (Value : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Value), Ada.Strings.Both));

   function Lower (Value : String) return String is
     (Ada.Characters.Handling.To_Lower (Value));

   function Trimmed (Value : String) return String is
     (Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both));

   function Starts_With (Value, Prefix : String) return Boolean is
     (Value'Length >= Prefix'Length
      and then Value (Value'First .. Value'First + Prefix'Length - 1) = Prefix);

   function Long_Field (Object : Value; Name : String) return Long_Long_Integer is
     (if Has_Field (Object, Name)
        and then Kind (Field (Object, Name)) = Integer_Value
      then Long_Long_Integer'(Get (Field (Object, Name)))
      else 0);

   procedure Set_Long (Object : in out Value; Name : String; Data : Long_Long_Integer) is
   begin
      Set_Field (Object, Name, Create (Interfaces.Integer_64 (Data)));
   end Set_Long;

   ---------------------------------------------------------------------
   --  Settings: feeds/settings, "<minutes> <entries>".

   function Settings_File (Base : String) return String is
     (Ada.Directories.Compose (Ada.Directories.Compose (Base, "feeds"), "settings"));

   function Current_Settings
     (Config : Stabbypossum_Server_Config.Server_Config) return Settings
   is
      Base   : constant String := To_String (Config.Basedir);
      Result : Settings :=
        (Poll_Minutes =>
           Positive'Max
             (Min_Poll_Minutes,
              Positive'Min
                (Max_Poll_Minutes,
                 Natural'Max (Config.RSS_Hashtag_Poll_Hours, 1) * 60)),
         New_Entries => 5);
      Raw : Unbounded_String;
      Got : Boolean;
   begin
      Stabbypossum_FS.Read_Exact_File_Under (Base, Settings_File (Base), Raw, Got);
      if not Got then
         return Result;
      end if;
      declare
         Edge  : constant Ada.Strings.Maps.Character_Set :=
           Ada.Strings.Maps.To_Set (" " & ASCII.LF & ASCII.CR & ASCII.HT);
         Text  : constant String :=
           Ada.Strings.Fixed.Trim (To_String (Raw), Edge, Edge);
         Space : constant Natural := Ada.Strings.Fixed.Index (Text, " ");
         Minutes, Entries : Integer;
      begin
         if Space = 0 then
            return Result;
         end if;
         Minutes := Integer'Value (Text (Text'First .. Space - 1));
         Entries := Integer'Value (Text (Space + 1 .. Text'Last));
         if Minutes in Min_Poll_Minutes .. Max_Poll_Minutes then
            Result.Poll_Minutes := Minutes;
         end if;
         if Entries in Min_New_Entries .. Max_New_Entries then
            Result.New_Entries := Entries;
         end if;
      end;
      return Result;
   exception
      when others =>
         return Result;
   end Current_Settings;

   function Save_Settings
     (Config : Stabbypossum_Server_Config.Server_Config;
      Value  : Settings) return Boolean
   is
      Base : constant String := To_String (Config.Basedir);
   begin
      if Value.Poll_Minutes not in Min_Poll_Minutes .. Max_Poll_Minutes
        or else Value.New_Entries not in Min_New_Entries .. Max_New_Entries
      then
         return False;
      end if;
      return Stabbypossum_FS.Create_Path_Under
          (Base, Ada.Directories.Compose (Base, "feeds"))
        and then Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
          (Base, Settings_File (Base),
           Image (Long_Long_Integer (Value.Poll_Minutes)) & " "
           & Image (Long_Long_Integer (Value.New_Entries)) & ASCII.LF);
   exception
      when others =>
         return False;
   end Save_Settings;

   ---------------------------------------------------------------------
   --  A feed account's own state: user/<uid>/feed.json.

   function State_Path (User : Stabbypossum_Storage.User) return String is
     (Ada.Directories.Compose (To_String (User.Basedir), "feed.json"));

   procedure Load_State
     (User  : Stabbypossum_Storage.User;
      State : out Value;
      OK    : out Boolean)
   is
      Raw : Unbounded_String;
   begin
      State := Create_Object;
      Stabbypossum_FS.Read_Exact_File_Under
        (To_String (User.Basedir), State_Path (User), Raw, OK);
      if OK then
         State := Read (To_String (Raw));
         OK := Kind (State) = Object_Value
           and then String_Field (State, "url") /= "";
      end if;
   exception
      when others =>
         State := Create_Object;
         OK := False;
   end Load_State;

   function Save_State
     (User  : Stabbypossum_Storage.User;
      State : Value) return Boolean
   is
   begin
      return Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
        (To_String (User.Basedir), State_Path (User), Write (State), True);
   exception
      when others =>
         return False;
   end Save_State;

   ---------------------------------------------------------------------
   --  URLs.

   --  "https://host[:port]" of URL; "" when it has none.
   function Origin (URL : String) return String is
      Mark : constant Natural := Ada.Strings.Fixed.Index (URL, "://");
   begin
      if Mark = 0 then
         return "";
      end if;
      for Index in Mark + 3 .. URL'Last loop
         if URL (Index) in '/' | '?' | '#' then
            return URL (URL'First .. Index - 1);
         end if;
      end loop;
      return URL;
   end Origin;

   function Host (URL : String) return String is
      O    : constant String := Origin (URL);
      Mark : constant Natural := Ada.Strings.Fixed.Index (O, "://");
   begin
      if Mark = 0 then
         return "";
      end if;
      declare
         Rest  : constant String := O (Mark + 3 .. O'Last);
         Colon : constant Natural := Ada.Strings.Fixed.Index (Rest, ":");
      begin
         return Lower (if Colon = 0 then Rest else Rest (Rest'First .. Colon - 1));
      end;
   end Host;

   --  Href as read in a page at Base.
   function Resolve (Base, Href : String) return String is
      H : constant String := Trimmed (Href);
   begin
      if H = "" then
         return "";
      elsif Starts_With (Lower (H), "https://") or else Starts_With (Lower (H), "http://") then
         return H;
      elsif Starts_With (H, "//") then
         return (if Starts_With (Lower (Base), "http://") then "http:" else "https:") & H;
      elsif Starts_With (H, "/") then
         return Origin (Base) & H;
      else
         declare
            Slash : constant Natural :=
              Ada.Strings.Fixed.Index (Base, "/", Ada.Strings.Backward);
         begin
            if Slash <= Ada.Strings.Fixed.Index (Base, "://") + 2 then
               return Origin (Base) & "/" & H;
            end if;
            return Base (Base'First .. Slash) & H;
         end;
      end if;
   end Resolve;

   function Safe (URL : String) return Boolean is
     (URL /= ""
      and then Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (URL));

   --  The feed a page names: the first <link rel="alternate"> of type RSS
   --  or Atom.  "" when there is none.
   function Discover (Page_URL : String) return String is
      Page : constant String :=
        To_String
          (Stabbypossum_S2S_HTTP.Plain_Get_HTML (Page_URL, Timeout => Fetch_Timeout)
             .Payload);
      Low  : constant String := Lower (Page);
      From : Positive := Low'First;

      function Attribute (Tag, Low_Tag, Name : String) return String is
         Key : constant Natural := Ada.Strings.Fixed.Index (Low_Tag, Name & "=");
      begin
         if Key = 0 then
            return "";
         end if;
         declare
            Start : Positive := Key + Name'Length + 1;
            Quote : Character := ' ';
            Stop  : Natural;
         begin
            if Start <= Tag'Last and then Tag (Start) in '"' | ''' then
               Quote := Tag (Start);
               Start := Start + 1;
            end if;
            Stop := Start;
            while Stop <= Tag'Last
              and then Tag (Stop) /= Quote
              and then not (Quote = ' ' and then Tag (Stop) in '>' | ASCII.HT)
            loop
               Stop := Stop + 1;
            end loop;
            return Tag (Start .. Stop - 1);
         end;
      end Attribute;
   begin
      loop
         declare
            Open : constant Natural := Ada.Strings.Fixed.Index (Low, "<link", From);
            Close : Natural;
         begin
            exit when Open = 0;
            Close := Ada.Strings.Fixed.Index (Low, ">", Open);
            exit when Close = 0;
            declare
               Tag     : constant String := Page (Open .. Close);
               Low_Tag : constant String := Low (Open .. Close);
               Kind    : constant String := Lower (Attribute (Tag, Low_Tag, "type"));
            begin
               if Ada.Strings.Fixed.Index (Lower (Attribute (Tag, Low_Tag, "rel")),
                                           "alternate") /= 0
                 and then Kind in "application/rss+xml" | "application/atom+xml"
               then
                  return Resolve (Page_URL, Attribute (Tag, Low_Tag, "href"));
               end if;
            end;
            From := Close;
         end;
      end loop;
      return "";
   exception
      when others =>
         return "";
   end Discover;

   ---------------------------------------------------------------------
   --  Reading a feed.

   procedure Fetch_And_Parse
     (URL           : String;
      Etag          : String;
      Last_Modified : String;
      Response      : out Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed        : out Stabbypossum_Feed_Parser.Parsed_Feed;
      Success       : out Boolean;
      Error         : out Unbounded_String)
   is
      Called : Boolean := False;

      procedure Consume
        (Connection   : aliased in out Native_HTTP_Client.Stream;
         Content_Type : String)
      is
      begin
         if Stabbypossum_HTTP_Out_Helpers.Is_JSON_Content_Type (Content_Type) then
            declare
               use Ada.Streams;
               Buffer   : Stream_Element_Array (1 .. 4_096);
               Last     : Stream_Element_Offset;
               Payload  : Unbounded_String;
               Rejected : Boolean := False;
            begin
               loop
                  Native_HTTP_Client.Read_Some (Connection, Buffer, Last);
                  exit when Last < Buffer'First;
                  declare
                     Chunk : constant String :=
                       Stabbypossum_Byte_Strings.To_String
                         (Buffer (Buffer'First .. Last));
                  begin
                     if Chunk'Length >
                       Stabbypossum_HTTP_Out_Helpers.Max_JSON_Body_Length
                         - Length (Payload)
                     then
                        Rejected := True;
                        exit;
                     end if;
                     Append (Payload, Chunk);
                  end;
               end loop;
               if Rejected then
                  Success := False;
                  Error := To_Unbounded_String ("feed-size-rejected");
               else
                  Stabbypossum_WordPress_Feed_Parser.Parse
                    (To_String (Payload), Parsed, Success, Error);
               end if;
            end;
         else
            Stabbypossum_Feed_Parser.Parse_Stream
              (Connection, Read_Entries, Parsed, Success, Error);
         end if;
      end Consume;
   begin
      Parsed := (others => <>);
      Success := False;
      Error := Null_Unbounded_String;
      Stabbypossum_S2S_HTTP.Plain_Stream_Feed
        (URL            => URL,
         Result         => Response,
         Process_Called => Called,
         Process        => Consume'Access,
         Etag           => Etag,
         Last_Modified  => Last_Modified,
         Timeout        => Fetch_Timeout);
      if Response.Status in 200 .. 299 and then not Called then
         Success := False;
         Error := To_Unbounded_String ("feed-response-rejected");
      end if;
   exception
      when others =>
         Success := False;
         Error := To_Unbounded_String ("feed-stream-failed");
   end Fetch_And_Parse;

   ---------------------------------------------------------------------
   --  Dates: RFC 3339 (Atom) and RFC 822 (RSS), to RFC 3339 in UTC.
   --  "" when it does not read or lies in the future.

   function ISO_Date (Raw : String) return String is
      use Ada.Calendar;
      S       : constant String := Trimmed (Raw);
      Year, Month, Day, Hour, Minute, Second : Integer := 0;
      Offset  : Integer := 0;  --  minutes east of UTC

      function Num (Text : String) return Integer is (Integer'Value (Text));

      function Zone (Z : String) return Integer is
         U : constant String := Ada.Characters.Handling.To_Upper (Trimmed (Z));
      begin
         if U = "" or else U in "Z" | "GMT" | "UT" | "UTC" then
            return 0;
         elsif U (U'First) in '+' | '-' then
            declare
               Digits_Only : String (1 .. 4) := "0000";
               Count : Natural := 0;
               Sign  : constant Integer := (if U (U'First) = '-' then -1 else 1);
            begin
               for C of U (U'First + 1 .. U'Last) loop
                  if C in '0' .. '9' and then Count < 4 then
                     Count := Count + 1;
                     Digits_Only (Count) := C;
                  end if;
               end loop;
               return Sign * (Num (Digits_Only (1 .. 2)) * 60 + Num (Digits_Only (3 .. 4)));
            end;
         elsif U = "EST" then return -300;
         elsif U = "EDT" then return -240;
         elsif U = "CST" then return -360;
         elsif U = "CDT" then return -300;
         elsif U = "MST" then return -420;
         elsif U = "MDT" then return -360;
         elsif U = "PST" then return -480;
         elsif U = "PDT" then return -420;
         else
            return 0;
         end if;
      end Zone;

      function Month_Of (Name : String) return Integer is
         N : constant String := Lower (Name);
         Names : constant array (1 .. 12) of String (1 .. 3) :=
           ["jan", "feb", "mar", "apr", "may", "jun",
            "jul", "aug", "sep", "oct", "nov", "dec"];
      begin
         if N'Length >= 3 then
            for M in Names'Range loop
               if N (N'First .. N'First + 2) = Names (M) then
                  return M;
               end if;
            end loop;
         end if;
         return 0;
      end Month_Of;

      procedure Clock_Of (Text : String) is
      begin
         Hour := Num (Text (Text'First .. Text'First + 1));
         Minute := Num (Text (Text'First + 3 .. Text'First + 4));
         if Text'Length >= 8 then
            Second := Num (Text (Text'First + 6 .. Text'First + 7));
         end if;
      end Clock_Of;
   begin
      if S'Length >= 19
        and then S (S'First + 4) = '-'
        and then S (S'First + 7) = '-'
        and then S (S'First + 10) in 'T' | 't' | ' '
      then
         Year := Num (S (S'First .. S'First + 3));
         Month := Num (S (S'First + 5 .. S'First + 6));
         Day := Num (S (S'First + 8 .. S'First + 9));
         Clock_Of (S (S'First + 11 .. S'First + 18));
         declare
            Rest : Positive := S'First + 19;
         begin
            if Rest <= S'Last and then S (Rest) = '.' then
               Rest := Rest + 1;
               while Rest <= S'Last and then S (Rest) in '0' .. '9' loop
                  Rest := Rest + 1;
               end loop;
            end if;
            Offset := (if Rest <= S'Last then Zone (S (Rest .. S'Last)) else 0);
         end;
      else
         --  [Day,] DD Mon YYYY HH:MM[:SS] Zone
         declare
            Comma : constant Natural := Ada.Strings.Fixed.Index (S, ",");
            Body_Text : constant String :=
              Trimmed (if Comma = 0 then S else S (Comma + 1 .. S'Last));
            Parts : array (1 .. 5) of Unbounded_String;
            Count : Natural := 0;
            Start : Natural := 0;
         begin
            for Index in Body_Text'Range loop
               if Body_Text (Index) /= ' ' and then Start = 0 then
                  Start := Index;
               end if;
               if Start /= 0
                 and then (Index = Body_Text'Last or else Body_Text (Index + 1) = ' ')
               then
                  exit when Count = Parts'Last;
                  Count := Count + 1;
                  Parts (Count) := To_Unbounded_String (Body_Text (Start .. Index));
                  Start := 0;
               end if;
            end loop;
            if Count < 4 then
               return "";
            end if;
            Day := Num (To_String (Parts (1)));
            Month := Month_Of (To_String (Parts (2)));
            Year := Num (To_String (Parts (3)));
            if Year < 100 then
               Year := Year + 2000;
            end if;
            Clock_Of (To_String (Parts (4)));
            Offset := (if Count = 5 then Zone (To_String (Parts (5))) else 0);
         end;
      end if;

      declare
         At_UTC : constant Time :=
           Ada.Calendar.Formatting.Time_Of
             (Year => Year, Month => Month, Day => Day,
              Hour => Hour, Minute => Minute, Second => Second,
              Time_Zone => 0)
           - Duration (Offset * 60);
         Text : String := Ada.Calendar.Formatting.Image (At_UTC, Time_Zone => 0);
      begin
         if At_UTC > Clock then
            return "";
         end if;
         Text (Text'First + 10) := 'T';
         return Text & "Z";
      end;
   exception
      when others =>
         return "";
   end ISO_Date;

   ---------------------------------------------------------------------
   --  Images, kept in the account's static/ and served at <actor>/s/.

   function Extension (Media_Type : String) return String is
     (if Media_Type = "image/jpeg" then "jpg"
      elsif Media_Type = "image/png" then "png"
      elsif Media_Type = "image/gif" then "gif"
      elsif Media_Type = "image/webp" then "webp"
      elsif Media_Type = "image/avif" then "avif"
      else "");

   --  The largest PNG inside an ICO file; "" when it holds none (an old
   --  ICO of bitmaps, which nothing here can turn into a PNG).
   function PNG_In_ICO (Data : String) return String is
      function U16 (At_Index : Positive) return Natural is
        (Character'Pos (Data (At_Index))
         + 256 * Character'Pos (Data (At_Index + 1)));
      function U32 (At_Index : Positive) return Natural is
        (U16 (At_Index) + 65_536 * U16 (At_Index + 2));
      Signature : constant String :=
        Character'Val (16#89#) & "PNG" & ASCII.CR & ASCII.LF
        & Character'Val (16#1A#) & ASCII.LF;
      Best_Offset, Best_Size : Natural := 0;
      F : constant Positive := Data'First;
   begin
      if Data'Length < 6 or else U16 (F) /= 0 or else U16 (F + 2) /= 1 then
         return "";
      end if;
      for N in 0 .. U16 (F + 4) - 1 loop
         declare
            Dir    : constant Positive := F + 6 + 16 * N;
            Size   : Natural;
            Offset : Natural;
         begin
            exit when Dir + 15 > Data'Last;
            Size := U32 (Dir + 8);
            Offset := U32 (Dir + 12);
            if Size > Best_Size
              and then Offset + Size <= Data'Length
              and then Size > Signature'Length
              and then Data (F + Offset .. F + Offset + Signature'Length - 1)
                = Signature
            then
               Best_Offset := Offset;
               Best_Size := Size;
            end if;
         end;
      end loop;
      return (if Best_Size = 0 then ""
              else Data (F + Best_Offset .. F + Best_Offset + Best_Size - 1));
   exception
      when others =>
         return "";
   end PNG_In_ICO;

   --  The file name in static/, "" when the image did not come.
   function Download
     (User   : Stabbypossum_Storage.User;
      URL    : String;
      Prefix : String;
      Limit  : Positive) return String
   is
   begin
      if not Safe (URL) then
         return "";
      end if;
      declare
         Got : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
           Stabbypossum_S2S_HTTP.Plain_Get_Image (URL, Limit, Fetch_Timeout);
         Is_Icon : constant Boolean :=
           To_String (Got.Content_Type) in "image/x-icon" | "image/vnd.microsoft.icon";
         Bytes : constant String :=
           (if Is_Icon then PNG_In_ICO (To_String (Got.Payload))
            else To_String (Got.Payload));
         Ext : constant String :=
           (if Is_Icon then "png" else Extension (To_String (Got.Content_Type)));
         Name : constant String :=
           Prefix & GNAT.MD5.Digest (URL) (1 .. 16) & "." & Ext;
         Root : constant String := To_String (User.Basedir);
      begin
         if Got.Status not in 200 .. 299 or else Ext = "" or else Bytes = "" then
            return "";
         end if;
         if Stabbypossum_FS.Write_Raw_File_Under
           (Root,
            Ada.Directories.Compose (Ada.Directories.Compose (Root, "static"), Name),
            Bytes)
         then
            return Name;
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.image",
            Event   => "write-failed",
            Reason  => "static-file-not-written",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("name", Name)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,name,retry");
         return "";
      end;
   exception
      when others =>
         return "";
   end Download;

   procedure Remove_File (User : Stabbypossum_Storage.User; Name : String) is
      Root : constant String := To_String (User.Basedir);
   begin
      if Name /= ""
        and then Ada.Strings.Fixed.Index (Name, "/") = 0
        and then Ada.Strings.Fixed.Index (Name, "..") = 0
        and then not Stabbypossum_FS.Delete_File_Under
          (Root, Ada.Directories.Compose (Ada.Directories.Compose (Root, "static"), Name))
      then
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.image",
            Event   => "delete-failed",
            Reason  => "static-file-not-removed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("name", Name)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,name,retry");
      end if;
   exception
      when others =>
         null;
   end Remove_File;

   ---------------------------------------------------------------------
   --  The profile, from the feed.

   function Primary_Language (Tag : String) return String is
      T : constant String := Lower (Trimmed (Tag));
   begin
      if T'Length >= 2
        and then T (T'First) in 'a' .. 'z'
        and then T (T'First + 1) in 'a' .. 'z'
        and then (T'Length = 2 or else T (T'First + 2) in '-' | '_')
      then
         return T (T'First .. T'First + 1);
      end if;
      return "";
   end Primary_Language;

   function Cut (Text : String; Limit : Positive) return String is
   begin
      if Text'Length <= Limit then
         return Text;
      end if;
      --  Back to a space, so a UTF-8 sequence is never split.
      for Index in reverse Text'First .. Text'First + Limit - 1 loop
         if Text (Index) = ' ' then
            return Text (Text'First .. Index - 1) & " " & Ellipsis;
         end if;
      end loop;
      declare
         Stop : Natural := Text'First + Limit - 1;
      begin
         while Stop > Text'First
           and then Character'Pos (Text (Stop + 1)) in 16#80# .. 16#BF#
         loop
            Stop := Stop - 1;
         end loop;
         return Text (Text'First .. Stop) & Ellipsis;
      end;
   end Cut;

   function Display_Name (Parsed : Stabbypossum_Feed_Parser.Parsed_Feed;
                          URL    : String;
                          Own_Image : Boolean) return String
   is
      Title : constant String := Trimmed (To_String (Parsed.Title));
      Name  : constant String := Cut ((if Title /= "" then Title else Host (URL)), 80);
   begin
      --  With its own picture the account would not read as a feed: the
      --  small RSS sign after the name says it.
      return (if Own_Image then Name & " :xeno_rss:" else Name);
   end Display_Name;

   function Site (Parsed : Stabbypossum_Feed_Parser.Parsed_Feed; URL : String)
     return String
   is
      Link : constant String := Trimmed (To_String (Parsed.Link));
   begin
      return (if Safe (Link) then Link else Origin (URL));
   end Site;

   function Metadata
     (Parsed      : Stabbypossum_Feed_Parser.Parsed_Feed;
      URL         : String;
      Unreachable : Long_Long_Integer) return String
   is
      Since : constant String :=
        (if Unreachable = 0 then ""
         else Ada.Calendar.Formatting.Image
           (Ada.Calendar.Conversions.To_Ada_Time
              (Interfaces.C.long (Unreachable)), Time_Zone => 0) (1 .. 10));
   begin
      return "Website=" & Site (Parsed, URL) & ASCII.LF
        & "Feed=" & URL
        & (if Since = "" then ""
           else ASCII.LF & "Status=unreachable since " & Since);
   end Metadata;

   --  The avatar: the feed's image, else the site's favicon when it is an
   --  image we serve, else the RSS sign.  Own is True for the first two.
   procedure Pick_Avatar
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Parsed : Stabbypossum_Feed_Parser.Parsed_Feed;
      URL    : String;
      Avatar : out Unbounded_String;
      Own    : out Boolean)
   is
      Image_URL : constant String := Resolve (URL, To_String (Parsed.Image));
      Name : Unbounded_String :=
        To_Unbounded_String (Download (User, Image_URL, "avatar-", Max_Avatar_Bytes));
   begin
      if Length (Name) = 0 then
         Name := To_Unbounded_String
           (Download (User, Origin (Site (Parsed, URL)) & "/favicon.ico",
                      "avatar-", Max_Avatar_Bytes));
      end if;
      Own := Length (Name) > 0;
      Avatar :=
        (if Own then To_Unbounded_String (To_String (User.Actor) & "/s/" & To_String (Name))
         else To_Unbounded_String
           (To_String (Config.Baseurl) & "/static/stabbypossum/feed-icon.png"));
   end Pick_Avatar;

   ---------------------------------------------------------------------
   --  Names: a slug of the title and a short hash of the URL.

   function Slug (Title, URL : String) return String is
      Result : Unbounded_String;
      Gap    : Boolean := False;

      procedure Take (Source : String) is
      begin
         for C of Lower (Source) loop
            exit when Length (Result) >= 24;
            if C in 'a' .. 'z' | '0' .. '9' then
               if Gap and then Length (Result) > 0 then
                  Append (Result, '_');
               end if;
               Gap := False;
               Append (Result, C);
            else
               Gap := True;
            end if;
         end loop;
      end Take;
   begin
      Take (Title);
      if Length (Result) = 0 then
         Take (Host (URL));
      end if;
      return (if Length (Result) = 0 then "feed" else To_String (Result));
   end Slug;

   function Choose_UID
     (Config : Stabbypossum_Server_Config.Server_Config;
      Title, URL : String) return String
   is
      Hash : constant String := GNAT.SHA256.Digest (URL);
      Base : constant String := Slug (Title, URL);
   begin
      for Width in 2 .. 8 loop
         declare
            UID : constant String := Base & "_" & Hash (1 .. Width * 2);
         begin
            if Stabbypossum_Storage.Name_Available (Config, UID) then
               return UID;
            end if;
         end;
      end loop;
      return "";
   end Choose_UID;

   --  The feed account that reads URL; "" when there is none.
   function Find (Config : Stabbypossum_Server_Config.Server_Config;
                  URL    : String) return String
   is
      Found : Unbounded_String;

      procedure Visit (UID : String) is
         User  : Stabbypossum_Storage.User;
         State : Value;
         OK    : Boolean;
      begin
         if Length (Found) = 0
           and then Stabbypossum_Storage.Open_User (Config, UID, User)
           and then User.Feed
         then
            Load_State (User, State, OK);
            if OK and then String_Field (State, "url") = URL
              and then Long_Field (State, "leaving") = 0
            then
               Found := To_Unbounded_String (UID);
            end if;
         end if;
      exception
         when others =>
            null;
      end Visit;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, Visit'Access);
      return To_String (Found);
   end Find;

   ---------------------------------------------------------------------

   function Identities (Parsed : Stabbypossum_Feed_Parser.Parsed_Feed) return Value is
      Result : Value := Create_Array;
   begin
      for Item of Parsed.Entries loop
         if Length (Item.Identity) > 0 then
            Append (Result, Create (To_String (Item.Identity)));
         end if;
      end loop;
      return Result;
   end Identities;

   function Contains (List : Value; Item : String) return Boolean is
   begin
      for Index in 1 .. Length (List) loop
         if Kind (Get (List, Index)) = String_Value
           and then String'(Get (Get (List, Index))) = Item
         then
            return True;
         end if;
      end loop;
      return False;
   end Contains;

   procedure Add
     (Config : Stabbypossum_Server_Config.Server_Config;
      URL    : String;
      NSFW   : Boolean;
      UID    : out Stabbypossum_Storage.Text;
      Error  : out Stabbypossum_Storage.Text)
   is
      Feed_URL : Unbounded_String := To_Unbounded_String (Trimmed (URL));
      Response : Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed   : Stabbypossum_Feed_Parser.Parsed_Feed;
      OK       : Boolean;
      Why      : Unbounded_String;
   begin
      UID := Null_Unbounded_String;
      Error := Null_Unbounded_String;
      if not Safe (To_String (Feed_URL)) then
         Error := To_Unbounded_String ("That is not an address this server may read.");
         return;
      end if;

      Fetch_And_Parse (To_String (Feed_URL), "", "", Response, Parsed, OK, Why);
      if not OK and then Response.Status in 200 .. 299 then
         --  A page rather than a feed: the feed it names, if it names one.
         declare
            Named : constant String := Discover (To_String (Feed_URL));
         begin
            if Safe (Named) and then Named /= To_String (Feed_URL) then
               Feed_URL := To_Unbounded_String (Named);
               Fetch_And_Parse (Named, "", "", Response, Parsed, OK, Why);
            end if;
         end;
      end if;
      if not OK then
         Error := To_Unbounded_String
           (if Response.Status not in 200 .. 299
            then "The address could not be read (HTTP"
                 & Integer'Image (Response.Status) & ")."
            else "That is not an RSS or Atom feed, and the page names none ("
                 & To_String (Why) & ").");
         return;
      end if;

      declare
         Final : constant String := To_String (Feed_URL);
         Known : constant String := Find (Config, Final);
         Title : constant String := To_String (Parsed.Title);
         Fields : Value := Create_Object;
         User  : Stabbypossum_Storage.User;
         Avatar : Unbounded_String;
         Own    : Boolean;
         State  : Value := Create_Object;
      begin
         if Known /= "" then
            Error := To_Unbounded_String ("That feed is already here, as @" & Known & ".");
            return;
         end if;
         UID := To_Unbounded_String (Choose_UID (Config, Title, Final));
         if Length (UID) = 0 then
            Error := To_Unbounded_String ("No free name was found for this feed.");
            return;
         end if;

         Set_Field (Fields, "name", Display_Name (Parsed, Final, False));
         Set_Field (Fields, "bio", Cut (Trimmed (To_String (Parsed.Description)), 2_000));
         Set_Field (Fields, "metadata", Metadata (Parsed, Final, 0));
         Set_Field (Fields, "post_langs", Primary_Language (To_String (Parsed.Language)));
         Set_Field (Fields, "header",
                    To_String (Config.Baseurl) & "/static/stabbypossum/feed-header.jpg");
         Set_Field (Fields, "avatar",
                    To_String (Config.Baseurl) & "/static/stabbypossum/feed-icon.png");
         if not Stabbypossum_Storage.Create_Feed_User (Config, To_String (UID), Fields)
           or else not Stabbypossum_Storage.Open_User (Config, To_String (UID), User)
         then
            Error := To_Unbounded_String ("The account could not be made; the log says why.");
            UID := Null_Unbounded_String;
            return;
         end if;

         Pick_Avatar (Config, User, Parsed, Final, Avatar, Own);
         if Own then
            declare
               Picture : Value := Create_Object;
            begin
               Set_Field (Picture, "avatar", To_String (Avatar));
               Set_Field (Picture, "name", Display_Name (Parsed, Final, True));
               if not Stabbypossum_Storage.Set_User_Fields (User, Picture) then
                  Stabbypossum_Log.Error_XULF
                    (Context => "feeds.add",
                     Event   => "avatar-not-set",
                     Reason  => "user-json-write-failed",
                     File    => Here,
                     Line    => 1,
                     Extra   =>
                       Stabbypossum_Log.Field ("uid", To_String (UID))
                       & Stabbypossum_Log.Field ("retry", "next-read"),
                     Required_Fields => "uid,retry");
               end if;
            end;
         end if;

         Set_Field (State, "url", Final);
         Set_Field (State, "nsfw", NSFW);
         Set_Field (State, "etag", To_String (Response.Etag));
         Set_Field (State, "last_modified", To_String (Response.Last_Modified));
         Set_Field (State, "image_source", Resolve (Final, To_String (Parsed.Image)));
         Set_Field (State, "seen", Identities (Parsed));
         Set_Field (State, "posted", Create_Array);
         Set_Long (State, "last_read", Now);
         Set_Long (State, "failing_since", 0);
         State_Gate.Lock;
         OK := Save_State (User, State);
         State_Gate.Unlock;
         if not OK then
            Error := To_Unbounded_String
              ("The account @" & To_String (UID) & " was made but its feed "
               & "state was not written; delete it and add the feed again.");
         end if;

         Stabbypossum_Log.Info_XULF
           (Context => "feeds.add",
            Event   => (if OK then "created" else "state-not-written"),
            Reason  => "administrator-request",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (UID))
              & Stabbypossum_Log.Field ("url", Final)
              & Stabbypossum_Log.Field ("baseline", Integer (Parsed.Entries.Length))
              & Stabbypossum_Log.Field ("own-image", Boolean'Image (Own))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,url,baseline,own-image,retry");
      end;
   exception
      when Failure : others =>
         Error := To_Unbounded_String ("Adding the feed failed; the log says why.");
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.add",
            Event   => "failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("url", URL)
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "url,exception,retry");
   end Add;

   function Set_NSFW
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String;
      NSFW   : Boolean) return Boolean
   is
      User  : Stabbypossum_Storage.User;
      State : Value;
      OK    : Boolean := False;
   begin
      if not Stabbypossum_Storage.Open_User (Config, UID, User) or else not User.Feed then
         return False;
      end if;
      State_Gate.Lock;
      begin
         Load_State (User, State, OK);
         if OK then
            Set_Field (State, "nsfw", NSFW);
            OK := Save_State (User, State);
         end if;
      exception
         when others =>
            OK := False;
      end;
      State_Gate.Unlock;
      return OK;
   end Set_NSFW;

   function Info (User : Stabbypossum_Storage.User) return Value is
      State  : Value;
      OK     : Boolean;
      Result : Value := Create_Object;
   begin
      Load_State (User, State, OK);
      Set_Field (Result, "url", String_Field (State, "url"));
      Set_Field (Result, "nsfw", Boolean_Field (State, "nsfw"));
      Set_Field (Result, "posts", Integer (Length (Array_Field (State, "posted"))));
      Set_Long (Result, "failing_since", Long_Field (State, "failing_since"));
      Set_Long (Result, "last_read", Long_Field (State, "last_read"));
      return Result;
   end Info;

   ---------------------------------------------------------------------
   --  Posts.

   function Body_Text (Text : String) return String is
      Words   : Natural := 0;
      In_Word : Boolean := False;
      Mark    : Natural := 0;  --  last byte of word Cut_Words
   begin
      for Index in Text'Range loop
         if Text (Index) in ' ' | ASCII.LF | ASCII.HT then
            In_Word := False;
         elsif not In_Word then
            In_Word := True;
            Words := Words + 1;
         end if;
         if In_Word and then Words = Cut_Words
           and then (Index = Text'Last or else Text (Index + 1) in ' ' | ASCII.LF | ASCII.HT)
         then
            Mark := Index;
         end if;
      end loop;
      if Words <= Max_Words or else Mark = 0 then
         return Text;
      end if;
      declare
         function Stop_At (Index : Positive) return Boolean is
           (Text (Index) = '.'
            and then (Index = Text'Last or else Text (Index + 1) in ' ' | ASCII.LF | ASCII.HT));
         Before, After : Natural := 0;
         Stop : Natural;
      begin
         for Index in reverse Text'First .. Mark loop
            if Stop_At (Index) then
               Before := Index;
               exit;
            end if;
         end loop;
         for Index in Mark + 1 .. Text'Last loop
            if Stop_At (Index) then
               After := Index;
               exit;
            end if;
         end loop;
         if Before = 0 and then After = 0 then
            Stop := Mark;
         elsif Before = 0 then
            Stop := After;
         elsif After = 0 then
            Stop := Before;
         else
            Stop := (if Mark - Before <= After - Mark then Before else After);
         end if;
         return Text (Text'First .. Stop) & " " & Ellipsis;
      end;
   end Body_Text;

   function Entry_Content (Item : Stabbypossum_Feed_Parser.Feed_Entry) return String is
      function Safe_Text (Text : String) return String is
         Result : Unbounded_String;
      begin
         for C of Text loop
            case C is
               when '*' | '_' | '[' | ']' | '(' | ')' | '<' | '>' | '#' | '`' | '!' =>
                  Append (Result, ' ');
               when ASCII.CR =>
                  null;
               when others =>
                  Append (Result, C);
            end case;
         end loop;
         return Trimmed (To_String (Result));
      end Safe_Text;

      Title   : constant String := Safe_Text (To_String (Item.Title));
      Summary : constant String := Safe_Text (To_String (Item.Summary));
      Content : constant String := Safe_Text (To_String (Item.Content));
      --  The whole text when the feed gives it, else its summary.
      Subtitle : constant Unbounded_String :=
        To_Unbounded_String (Body_Text (if Content /= "" then Content else Summary));
   begin
      return "**" & Title & "**" & ASCII.LF & ASCII.LF
        & (if Length (Subtitle) > 0 then To_String (Subtitle) & ASCII.LF & ASCII.LF else "")
        & To_String (Item.URL) & ASCII.LF;
   end Entry_Content;

   --  Posts one entry; ID and Files say what was made.
   procedure Post_Entry
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Item   : Stabbypossum_Feed_Parser.Feed_Entry;
      Feed_URL : String;
      NSFW   : Boolean;
      ID     : out Unbounded_String;
      Files  : out Value;
      Posted : out Boolean)
   is
      Attachments : Unbounded_String;
      Images : constant String := To_String (Item.Images);
      Start  : Positive := Images'First;
   begin
      Files := Create_Array;
      ID := Null_Unbounded_String;
      while Start <= Images'Last loop
         declare
            Stop : Natural := Ada.Strings.Fixed.Index (Images (Start .. Images'Last), "" & ASCII.LF);
         begin
            if Stop = 0 then
               Stop := Images'Last + 1;
            end if;
            declare
               Name : constant String :=
                 Download (User, Resolve (Feed_URL, Images (Start .. Stop - 1)),
                           "media-", Max_Image_Bytes);
            begin
               if Name /= "" then
                  Append (Files, Create (Name));
                  Append (Attachments,
                          To_String (User.Actor) & "/s/" & Name & ASCII.HT
                          & Cut (To_String (Item.Title), 400) & ASCII.LF);
               end if;
            end;
            Start := Stop + 1;
         end;
      end loop;

      Posted := Stabbypossum_Queue.Feed_Note_Command
        (Config      => Config,
         User        => User,
         Content     => Entry_Content (Item),
         Article     => To_String (Item.URL),
         Published   => ISO_Date (To_String (Item.Published)),
         Lang        => Primary_Language (To_String (Item.Language)),
         Attachments =>
           (if Length (Attachments) = 0 then ""
            else Slice (Attachments, 1, Length (Attachments) - 1)),
         Sensitive   => NSFW,
         ID          => ID);
      if not Posted then
         for Index in 1 .. Length (Files) loop
            Remove_File (User, Get (Get (Files, Index)));
         end loop;
         Files := Create_Array;
      end if;
   end Post_Entry;

   --  The post and its pictures go; the Delete leaves for whoever has it.
   procedure Drop_Post
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Post   : Value)
   is
      ID     : constant String := String_Field (Post, "id");
      Files  : constant Value := Array_Field (Post, "files");
      Object : Value;
   begin
      if ID /= ""
        and then Stabbypossum_Storage.Get_Object (Config, ID, Object)
        and then not Stabbypossum_Queue.Delete_Status (Config, User, Object, ID)
      then
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.retention",
            Event   => "delete-failed",
            Reason  => "post-not-deleted",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("object-id", ID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,object-id,retry");
      end if;
      for Index in 1 .. Length (Files) loop
         Remove_File (User, Get (Get (Files, Index)));
      end loop;
   end Drop_Post;

   ---------------------------------------------------------------------

   procedure Poll_One
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User;
      Limits : Settings)
   is
      State    : Value;
      OK       : Boolean;
      Response : Stabbypossum_S2S_HTTP.HTTP_Result;
      Parsed   : Stabbypossum_Feed_Parser.Parsed_Feed;
      Parse_OK : Boolean;
      Why      : Unbounded_String;
      Published_Count, Failed_Count, Dropped_Count : Natural := 0;
      Locked   : Boolean := False;
   begin
      Load_State (User, State, OK);
      if not OK then
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.poll",
            Event   => "skipped",
            Reason  => "feed-state-unreadable",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "uid,retry");
         return;
      end if;

      declare
         URL : constant String := String_Field (State, "url");
      begin
         Fetch_And_Parse
           (URL, String_Field (State, "etag"), String_Field (State, "last_modified"),
            Response, Parsed, Parse_OK, Why);

         State_Gate.Lock;
         Locked := True;
         Load_State (User, State, OK);
         if not OK then
            State_Gate.Unlock;
            return;
         end if;

         if Response.Status = 304 or else (Response.Status in 200 .. 299 and then Parse_OK)
         then
            if Response.Status /= 304 then
               declare
                  Seen    : constant Value := Array_Field (State, "seen");
                  Posted  : Value := Array_Field (State, "posted");
                  New_Seen : Value := Create_Array;
                  Fresh   : array (1 .. Read_Entries) of Natural := [others => 0];
                  Count   : Natural := 0;
                  Failed  : Value := Create_Array;
               begin
                  --  The newest unseen entries, as many as one reading may
                  --  post; the older unseen ones of a fast feed are passed.
                  for Index in 1 .. Natural (Parsed.Entries.Length) loop
                     declare
                        Item : constant Stabbypossum_Feed_Parser.Feed_Entry :=
                          Parsed.Entries (Index);
                     begin
                        if Count < Limits.New_Entries
                          and then Count < Fresh'Last
                          and then Length (Item.Identity) > 0
                          and then not Contains (Seen, To_String (Item.Identity))
                          and then Stabbypossum_Feed_Helpers.Is_Importable
                            (Length (Item.Title) > 0,
                             Safe (To_String (Item.URL)),
                             Length (Item.Summary) > 0,
                             Length (Item.Content) > 0)
                        then
                           Count := Count + 1;
                           Fresh (Count) := Index;
                        end if;
                     end;
                  end loop;

                  --  Oldest first, so the timeline reads in the feed's order.
                  for K in reverse 1 .. Count loop
                     declare
                        Item  : constant Stabbypossum_Feed_Parser.Feed_Entry :=
                          Parsed.Entries (Fresh (K));
                        ID    : Unbounded_String;
                        Files : Value;
                        Done  : Boolean;
                     begin
                        Post_Entry (Config, User, Item, URL, Boolean_Field (State, "nsfw"),
                                    ID, Files, Done);
                        if Done then
                           declare
                              Post : Value := Create_Object;
                           begin
                              Set_Field (Post, "id", To_String (ID));
                              Set_Field (Post, "files", Files);
                              Append (Posted, Post);
                           end;
                           Published_Count := Published_Count + 1;
                        else
                           Append (Failed, Create (To_String (Item.Identity)));
                           Failed_Count := Failed_Count + 1;
                        end if;
                     end;
                  end loop;

                  --  Seen: this reading's entries, then the older ones, at
                  --  most Max_Seen; an entry that failed to post is not.
                  for Item of Parsed.Entries loop
                     if Length (Item.Identity) > 0
                       and then not Contains (Failed, To_String (Item.Identity))
                       and then not Contains (New_Seen, To_String (Item.Identity))
                     then
                        Append (New_Seen, Create (To_String (Item.Identity)));
                     end if;
                  end loop;
                  for Index in 1 .. Length (Seen) loop
                     exit when Length (New_Seen) >= Max_Seen;
                     if Kind (Get (Seen, Index)) = String_Value
                       and then not Contains (New_Seen, Get (Get (Seen, Index)))
                     then
                        Append (New_Seen, Get (Seen, Index));
                     end if;
                  end loop;
                  Set_Field (State, "seen", New_Seen);

                  --  At most Max_Posts: the oldest go.
                  if Length (Posted) > Max_Posts then
                     declare
                        Kept : Value := Create_Array;
                        Over : constant Natural := Length (Posted) - Max_Posts;
                     begin
                        for Index in 1 .. Length (Posted) loop
                           if Index <= Over then
                              Drop_Post (Config, User, Get (Posted, Index));
                              Dropped_Count := Dropped_Count + 1;
                           else
                              Append (Kept, Get (Posted, Index));
                           end if;
                        end loop;
                        Posted := Kept;
                     end;
                  end if;
                  Set_Field (State, "posted", Posted);
                  Set_Field (State, "etag", To_String (Response.Etag));
                  Set_Field (State, "last_modified", To_String (Response.Last_Modified));
               end;
            end if;

            --  The profile follows the feed; the picture only when the
            --  feed names another one.
            if Response.Status /= 304 then
               declare
                  Image_Source : constant String :=
                    Resolve (URL, To_String (Parsed.Image));
                  Fields  : Value := Create_Object;
                  Changed : Boolean := False;
                  Own     : constant Boolean :=
                    Starts_With (To_String (User.Avatar), To_String (User.Actor) & "/s/");
                  Name    : Unbounded_String :=
                    To_Unbounded_String (Display_Name (Parsed, URL, Own));
                  Bio     : constant String :=
                    Cut (Trimmed (To_String (Parsed.Description)), 2_000);
                  Meta    : constant String := Metadata (Parsed, URL, 0);
                  Lang    : constant String :=
                    Primary_Language (To_String (Parsed.Language));
               begin
                  if Image_Source /= "" and then Image_Source /= String_Field (State, "image_source")
                  then
                     declare
                        Avatar : Unbounded_String;
                        Got    : Boolean;
                        Old    : constant String := To_String (User.Avatar);
                     begin
                        Pick_Avatar (Config, User, Parsed, URL, Avatar, Got);
                        if Got then
                           Set_Field (Fields, "avatar", To_String (Avatar));
                           Name := To_Unbounded_String (Display_Name (Parsed, URL, True));
                           Set_Field (State, "image_source", Image_Source);
                           Changed := True;
                           if Starts_With (Old, To_String (User.Actor) & "/s/")
                             and then Old /= To_String (Avatar)
                           then
                              Remove_File
                                (User, Old (Old'First + To_String (User.Actor)'Length + 3 .. Old'Last));
                           end if;
                        end if;
                     end;
                  end if;
                  if To_String (Name) /= To_String (User.Name) then
                     Set_Field (Fields, "name", To_String (Name));
                     Changed := True;
                  end if;
                  if Bio /= To_String (User.Bio) then
                     Set_Field (Fields, "bio", Bio);
                     Changed := True;
                  end if;
                  if Meta /= To_String (User.Metadata) then
                     Set_Field (Fields, "metadata", Meta);
                     Changed := True;
                  end if;
                  if Lang /= To_String (User.Post_Langs) then
                     Set_Field (Fields, "post_langs", Lang);
                     Changed := True;
                  end if;
                  if Changed then
                     declare
                        Fresh_User : Stabbypossum_Storage.User;
                     begin
                        if not Stabbypossum_Storage.Set_User_Fields (User, Fields)
                          or else not Stabbypossum_Storage.Open_User
                            (Config, To_String (User.UID), Fresh_User)
                          or else not Stabbypossum_Queue.Enqueue_Actor_Update
                            (Config, Fresh_User)
                        then
                           Stabbypossum_Log.Error_XULF
                             (Context => "feeds.poll",
                              Event   => "profile-not-updated",
                              Reason  => "user-json-or-update-failed",
                              File    => Here,
                              Line    => 1,
                              Extra   =>
                                Stabbypossum_Log.Field ("uid", To_String (User.UID))
                                & Stabbypossum_Log.Field ("retry", "next-read"),
                              Required_Fields => "uid,retry");
                        end if;
                     end;
                  end if;
               end;
            end if;

            Set_Long (State, "last_read", Now);
            Set_Long (State, "failing_since", 0);
         else
            --  Not read.  Three days of it, and the profile says so.
            declare
               Since : Long_Long_Integer := Long_Field (State, "failing_since");
            begin
               if Since = 0 then
                  Since := Now;
                  Set_Long (State, "failing_since", Since);
               end if;
               if Now - Since >= Unreachable_After
                 and then Ada.Strings.Fixed.Index
                   (To_String (User.Metadata), "Status=unreachable") = 0
               then
                  declare
                     Fields : Value := Create_Object;
                     Fresh_User : Stabbypossum_Storage.User;
                     Old_Feed : Stabbypossum_Feed_Parser.Parsed_Feed;
                     Website : constant String := To_String (User.Metadata);
                     Mark : constant Natural := Ada.Strings.Fixed.Index (Website, "Website=");
                     Stop : constant Natural :=
                       (if Mark = 0 then 0
                        else Ada.Strings.Fixed.Index (Website (Mark .. Website'Last), "" & ASCII.LF));
                  begin
                     if Mark /= 0 then
                        Old_Feed.Link := To_Unbounded_String
                          (Website (Mark + 8 .. (if Stop = 0 then Website'Last else Stop - 1)));
                     end if;
                     Set_Field (Fields, "metadata", Metadata (Old_Feed, URL, Since));
                     if not Stabbypossum_Storage.Set_User_Fields (User, Fields)
                       or else not Stabbypossum_Storage.Open_User
                         (Config, To_String (User.UID), Fresh_User)
                       or else not Stabbypossum_Queue.Enqueue_Actor_Update (Config, Fresh_User)
                     then
                        Stabbypossum_Log.Error_XULF
                          (Context => "feeds.poll",
                           Event   => "profile-not-updated",
                           Reason  => "user-json-or-update-failed",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("retry", "next-read"),
                           Required_Fields => "uid,retry");
                     end if;
                  end;
               end if;
               Stabbypossum_Log.Warn_XULF
                 (Context => "feeds.poll",
                  Event   => "not-read",
                  Reason  =>
                    (if Response.Status not in 200 .. 299 then "http-status"
                     else To_String (Why)),
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", To_String (User.UID))
                    & Stabbypossum_Log.Field ("url", URL)
                    & Stabbypossum_Log.Field ("status", Response.Status)
                    & Stabbypossum_Log.Field ("failing-since", Image (Since))
                    & Stabbypossum_Log.Field ("retry", "next-cycle"),
                  Required_Fields => "uid,url,status,failing-since,retry");
            end;
         end if;

         if not Save_State (User, State) then
            Stabbypossum_Log.Error_XULF
              (Context => "feeds.poll",
               Event   => "state-write-failed",
               Reason  => "feed-state-not-persisted",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("retry", "next-cycle"),
               Required_Fields => "uid,retry");
         end if;
         State_Gate.Unlock;
         Locked := False;

         Stabbypossum_Log.Info_XULF
           (Context => "feeds.poll",
            Event   => "read",
            Reason  => "feed-cycle",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("status", Response.Status)
              & Stabbypossum_Log.Field ("entries", Integer (Parsed.Entries.Length))
              & Stabbypossum_Log.Field ("published", Published_Count)
              & Stabbypossum_Log.Field ("failed", Failed_Count)
              & Stabbypossum_Log.Field ("removed", Dropped_Count)
              & Stabbypossum_Log.Field ("retry", (if Failed_Count > 0 then "true" else "false")),
            Required_Fields => "uid,status,entries,published,failed,removed,retry");
         if Failed_Count > 0 then
            Stabbypossum_Log.Error_XULF
              (Context => "feeds.poll",
               Event   => "publish-failed",
               Reason  => "feed-note-not-posted",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("failed", Failed_Count)
                 & Stabbypossum_Log.Field ("retry", "next-cycle"),
               Required_Fields => "uid,failed,retry");
         end if;
      end;
   exception
      when Failure : others =>
         if Locked then
            State_Gate.Unlock;
         end if;
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.poll",
            Event   => "failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field
                  ("exception", Ada.Exceptions.Exception_Name (Failure))
              & Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "uid,exception,retry");
   end Poll_One;

   ---------------------------------------------------------------------

   --  A feed account leaves in three steps, one per reading, because
   --  what it sends goes out through its own queue, signed with its own
   --  key: gone first, the Deletes of its posts died in the queue with
   --  it and the copies stayed in its followers' Home.  The
   --  administrator's click deletes the posts and hides the account;
   --  a reading that finds every post gone (or a day passed) lets the
   --  followers go; the next one removes the account.

   function Leaving (User : Stabbypossum_Storage.User) return Boolean is
      State : Value;
      OK    : Boolean;
   begin
      Load_State (User, State, OK);
      return OK and then Long_Field (State, "leaving") > 0;
   end Leaving;

   function Remove
     (Config : Stabbypossum_Server_Config.Server_Config;
      UID    : String) return Boolean
   is
      User  : Stabbypossum_Storage.User;
      State : Value;
      OK    : Boolean;
   begin
      if not Stabbypossum_Storage.Open_User (Config, UID, User) or else not User.Feed then
         return False;
      end if;

      State_Gate.Lock;
      begin
         Load_State (User, State, OK);
         if OK and then Long_Field (State, "leaving") = 0 then
            declare
               Posted : constant Value := Array_Field (State, "posted");
               Gone   : Value := Create_Array;
            begin
               for Index in 1 .. Length (Posted) loop
                  Drop_Post (Config, User, Get (Posted, Index));
                  Gone := With_Element
                    (Gone, Create (String_Field (Get (Posted, Index), "id")));
               end loop;
               Set_Field (State, "posted", Create_Array);
               Set_Field (State, "deleted", Gone);
               Set_Long (State, "leaving", Now);
               OK := Save_State (User, State);
            end;
         end if;
      exception
         when others =>
            OK := False;
      end;
      State_Gate.Unlock;

      if OK and then not Stabbypossum_Storage.Enqueue_RSS_Hashtag_Poll (Config) then
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.remove",
            Event   => "reading-not-queued",
            Reason  => "enqueue-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "uid,retry");
      end if;
      return OK;
   exception
      when others =>
         return False;
   end Remove;

   procedure Retire
     (Config : Stabbypossum_Server_Config.Server_Config;
      User   : Stabbypossum_Storage.User)
   is
      Ours  : constant String := To_String (Config.Baseurl) & "/";
      State : Value;
      OK    : Boolean;
   begin
      Load_State (User, State, OK);
      if not OK then
         return;
      elsif Long_Field (State, "detached") > 0 then
         if not Stabbypossum_Queue.Delete_Local_User
           (Config, To_String (User.UID), Reason => "feed-removed")
         then
            Stabbypossum_Log.Error_XULF
              (Context => "feeds.remove",
               Event   => "account-not-removed",
               Reason  => "delete-local-user-failed",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", To_String (User.UID))
                 & Stabbypossum_Log.Field ("retry", "next-cycle"),
               Required_Fields => "uid,retry");
         end if;
         return;
      end if;

      declare
         Deleted : constant Value := Array_Field (State, "deleted");
      begin
         if Now - Long_Field (State, "leaving") < 86_400 then
            for Index in 1 .. Length (Deleted) loop
               if Stabbypossum_Storage.Object_Exists
                 (Config, Get (Get (Deleted, Index)))
               then
                  return;  --  A Delete still in the queue.
               end if;
            end loop;
         end if;
      end;

      declare
         Followers : constant Value := Stabbypossum_Storage.Contact_List (User, "followers");
      begin
         for Index in 1 .. Length (Followers) loop
            if Kind (Get (Followers, Index)) = String_Value then
               declare
                  Actor : constant String := Get (Get (Followers, Index));
                  Local : Stabbypossum_Storage.User;
               begin
                  if Starts_With (Actor, Ours) then
                     --  One of ours: forgotten on both sides here.
                     if Stabbypossum_Storage.Open_User
                       (Config, Actor (Actor'First + Ours'Length .. Actor'Last), Local)
                       and then not Stabbypossum_Storage.Delete_Following
                         (Local, To_String (User.Actor))
                     then
                        Stabbypossum_Log.Error_XULF
                          (Context => "feeds.remove",
                           Event   => "follow-not-removed",
                           Reason  => "following-delete-failed",
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", To_String (User.UID))
                             & Stabbypossum_Log.Field ("follower", Actor)
                             & Stabbypossum_Log.Field ("retry", "false"),
                           Required_Fields => "uid,follower,retry");
                     end if;
                     OK := Stabbypossum_Queue.Remove_Follower (User, Actor, Tell_Remote => False);
                  else
                     OK := Stabbypossum_Queue.Remove_Follower (User, Actor, Tell_Remote => True);
                  end if;
               end;
            end if;
         end loop;
      end;

      Set_Long (State, "detached", Now);
      if not Save_State (User, State) then
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.remove",
            Event   => "state-not-saved",
            Reason  => "write-failed",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "uid,retry");
      end if;
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.remove",
            Event   => "failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   =>
              Stabbypossum_Log.Field ("uid", To_String (User.UID))
              & Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "uid,retry");
   end Retire;

   ---------------------------------------------------------------------
   --  Once: the feeds each user kept in feeds.json become feed accounts
   --  the user follows.  A feed that cannot be added stays in the file
   --  and is tried again at the next reading.

   procedure Migrate (Config : Stabbypossum_Server_Config.Server_Config) is
      procedure Visit (UID : String) is
         User : Stabbypossum_Storage.User;
         Root : Unbounded_String;
         Path : Unbounded_String;
         Raw  : Unbounded_String;
         Got  : Boolean;
         Old  : Value;
         Left : Value := Create_Array;
      begin
         if not Stabbypossum_Storage.Open_User (Config, UID, User) or else User.Feed then
            return;
         end if;
         Root := User.Basedir;
         Path := To_Unbounded_String
           (Ada.Directories.Compose (To_String (Root), "feeds.json"));
         if not Stabbypossum_FS.Exists_Under (To_String (Root), To_String (Path)) then
            return;
         end if;
         Stabbypossum_FS.Read_Exact_File_Under (To_String (Root), To_String (Path), Raw, Got);
         Old := (if Got then Read (To_String (Raw)) else Create_Object);
         declare
            Feeds : constant Value := Array_Field (Old, "feeds");
         begin
            for Index in 1 .. Length (Feeds) loop
               declare
                  Item : constant Value := Get (Feeds, Index);
                  URL  : constant String := String_Field (Item, "url");
                  Feed_UID : Unbounded_String := To_Unbounded_String (Find (Config, URL));
                  Error : Unbounded_String;
               begin
                  if URL /= "" then
                     if Length (Feed_UID) = 0 then
                        Add (Config, URL, Boolean_Field (Item, "nsfw"), Feed_UID, Error);
                     elsif Boolean_Field (Item, "nsfw")
                       and then not Set_NSFW (Config, To_String (Feed_UID), True)
                     then
                        null;
                     end if;
                     if Length (Feed_UID) = 0 then
                        Append (Left, Item);
                        Stabbypossum_Log.Error_XULF
                          (Context => "feeds.migrate",
                           Event   => "not-migrated",
                           Reason  => To_String (Error),
                           File    => Here,
                           Line    => 1,
                           Extra   =>
                             Stabbypossum_Log.Field ("uid", UID)
                             & Stabbypossum_Log.Field ("url", URL)
                             & Stabbypossum_Log.Field ("retry", "next-cycle"),
                           Required_Fields => "uid,url,retry");
                     else
                        declare
                           Actor : constant String :=
                             To_String (Config.Baseurl) & "/" & To_String (Feed_UID);
                        begin
                           if not Stabbypossum_Storage.Is_Following (User, Actor)
                             and then not Stabbypossum_Queue.Follow_Actor (Config, User, Actor)
                           then
                              Append (Left, Item);
                              Stabbypossum_Log.Error_XULF
                                (Context => "feeds.migrate",
                                 Event   => "not-followed",
                                 Reason  => "follow-failed",
                                 File    => Here,
                                 Line    => 1,
                                 Extra   =>
                                   Stabbypossum_Log.Field ("uid", UID)
                                   & Stabbypossum_Log.Field ("feed", To_String (Feed_UID))
                                   & Stabbypossum_Log.Field ("retry", "next-cycle"),
                                 Required_Fields => "uid,feed,retry");
                           end if;
                        end;
                     end if;
                  end if;
               end;
            end loop;
         end;

         if Length (Left) = 0 then
            if not Stabbypossum_FS.Delete_File_Under (To_String (Root), To_String (Path)) then
               Stabbypossum_Log.Error_XULF
                 (Context => "feeds.migrate",
                  Event   => "file-not-removed",
                  Reason  => "delete-failed",
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", UID)
                    & Stabbypossum_Log.Field ("retry", "next-cycle"),
                  Required_Fields => "uid,retry");
            else
               Stabbypossum_Log.Info_XULF
                 (Context => "feeds.migrate",
                  Event   => "done",
                  Reason  => "feeds-json-retired",
                  File    => Here,
                  Line    => 1,
                  Extra   =>
                    Stabbypossum_Log.Field ("uid", UID)
                    & Stabbypossum_Log.Field ("retry", "false"),
                  Required_Fields => "uid,retry");
            end if;
         else
            declare
               Rest : Value := Create_Object;
            begin
               Set_Field (Rest, "schema", 1);
               Set_Field (Rest, "feeds", Left);
               if not Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                 (To_String (Root), To_String (Path), Write (Rest), True)
               then
                  null;
               end if;
            end;
         end if;
      exception
         when others =>
            Stabbypossum_Log.Error_XULF
              (Context => "feeds.migrate",
               Event   => "failed",
               Reason  => "exception",
               File    => Here,
               Line    => 1,
               Extra   =>
                 Stabbypossum_Log.Field ("uid", UID)
                 & Stabbypossum_Log.Field ("retry", "next-cycle"),
               Required_Fields => "uid,retry");
      end Visit;
   begin
      Stabbypossum_Storage.For_Each_Local_User (Config, Visit'Access);
   end Migrate;

   procedure Poll_All (Config : Stabbypossum_Server_Config.Server_Config) is
      Limits : constant Settings := Current_Settings (Config);

      procedure Visit (UID : String) is
         User : Stabbypossum_Storage.User;
      begin
         if not Stabbypossum_Storage.Open_User (Config, UID, User)
           or else not User.Feed
         then
            null;
         elsif Leaving (User) then
            State_Gate.Lock;
            Retire (Config, User);
            State_Gate.Unlock;
         else
            Poll_One (Config, User, Limits);
         end if;
      end Visit;
   begin
      Migrate (Config);
      Stabbypossum_Storage.For_Each_Local_User (Config, Visit'Access);
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => "feeds.poll",
            Event   => "failed",
            Reason  => "exception",
            File    => Here,
            Line    => 1,
            Extra   => Stabbypossum_Log.Field ("retry", "next-cycle"),
            Required_Fields => "retry");
   end Poll_All;

end Stabbypossum_Feeds;
