with Dasyure_Addressing;
with Dasyure_Markdown_Render;
with Dasyure_Html_Sanitizer_Helpers;
with Dasyure_Sanitization_Helpers;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;

with Dasyure_HTTP_Fields;
with Dasyure_Home_Filter_Helpers;
with Dasyure_Federated_View;
with Dasyure_HTTP_Messages;
with Dasyure_HTTP_Parameters;
with Dasyure_Inbound_Signature_Helpers;
with Dasyure_JSON;
with GNAT.MD5;

with Dasyure_Actor;
with Dasyure_ActivityPub_Helpers;
with Dasyure_Authentication_Helpers;
with Dasyure_Emoji_Content;
with Dasyure_Emoji_Helpers;
with Dasyure_Escaping_Helpers;
with Dasyure_Form_Boundary;
with Dasyure_Form_Helpers;
with Dasyure_Forum;
with Dasyure_Forum_Helpers;
with Dasyure_Forum_Marks;
with Dasyure_Gallery;
with Dasyure_Delete_Evidence;
with Dasyure_Delivery_Receipts;
with Dasyure_FS;
with Dasyure_HTTP_In_Boundary;
with Dasyure_HTTP_In_Helpers;
with Dasyure_Image_Optimizer;
with Dasyure_JSON_Helpers;
with Dasyure_Keystore;
with Dasyure_Local_Delivery;
with Dasyure_Local_Purge_Publisher;
with Dasyure_Queue_Publisher;
with Dasyure_Quote_Consent;
with Dasyure_Quotes;
with Dasyure_Local_Timeline_Query;
with Dasyure_Log;
with Dasyure_Mental_Health;
with Dasyure_Content_Type_Helpers;
with Dasyure_URL_Helpers;
with Dasyure_Mastoapi_Classification_Helpers;
with Dasyure_Unpredictable_Token;
with Dasyure_OAuth;
with Dasyure_Own_Posts;
with Dasyure_Path_Safety_Helpers;
with Dasyure_Instance_Health_Helpers;
with Dasyure_Queue;
with Dasyure_Request_Auth;
with Dasyure_S2S_HTTP;
with Dasyure_Instance_Reputation;
with Dasyure_Storage;
with Dasyure_C2S_Idempotency;
with Dasyure_Durable_Spool.V2;
with Dasyure_Spool_V2_Runtime;
with Dasyure_Status_Projection;
with Dasyure_String_Helpers;
with Dasyure_Thread_Backfill;
with Dasyure_Timeline_Filter_Helpers;
with Dasyure_Timeline_Privacy_Helpers;
with Dasyure_UI;
with Dasyure_Visibility_Helpers;
with Dasyure_Version;
with Dasyure_Webfinger_Aliases;
with Interfaces;

package body Dasyure_MastoAPI is

   --  A form sends its lines ending in CR LF: the CR is as blank as
   --  a space, or it ends up at the end of a link.
   Line_Blanks : constant Ada.Strings.Maps.Character_Set :=
     Ada.Strings.Maps.To_Set (" " & ASCII.HT & ASCII.CR);
   use Ada.Strings.Unbounded;
   use Dasyure_Authentication_Helpers;
   use Dasyure_String_Helpers;
   use Dasyure_Timeline_Filter_Helpers;
   use Dasyure_Visibility_Helpers;
   use type Ada.Calendar.Time;
   use type Ada.Directories.File_Size;
   use type Ada.Streams.Stream_Element_Offset;
   use type Dasyure_JSON.Value_Kind;
   use type Dasyure_Image_Optimizer.Optimization_Status;
   use type Dasyure_Local_Delivery.Cursor_Status;
   use type Dasyure_Local_Delivery.Live_Count_Status;
   use type Dasyure_Local_Delivery.Timeline_Kind;
   use type Dasyure_Local_Delivery.Window_Status;
   subtype Inbound_Check_Result is
     Dasyure_HTTP_In_Helpers.Inbound_Check_Result;

   package String_Sets is new Ada.Containers.Indefinite_Ordered_Sets
     (String);

   package String_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Unbounded_String);

   function Canonical_API_URI
     (Request : Dasyure_HTTP_Request.Data) return String
   is
      URI : constant String := Dasyure_HTTP_Request.URI (Request);
      Old_Prefix : constant String := "/api/v1/stabbypossum/";
      New_Prefix : constant String := "/api/v1/dasyure/";
   begin
      if URI'Length >= Old_Prefix'Length
        and then URI (URI'First .. URI'First + Old_Prefix'Length - 1)
          = Old_Prefix
      then
         if URI'Length = Old_Prefix'Length then
            return New_Prefix;
         end if;
         return New_Prefix
           & URI (URI'First + Old_Prefix'Length .. URI'Last);
      end if;
      return URI;
   end Canonical_API_URI;

   function HTML_Not_Found return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404,
         "<h1>404 Not Found (dasyure)</h1>",
         "text/html; charset=utf-8");
   end HTML_Not_Found;

   function HTML_Bad_Request return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S400,
         "<h1>400 Bad Request (dasyure)</h1>",
         "text/html; charset=utf-8");
   end HTML_Bad_Request;

   function HTML_Unauthorized return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Build
        ("text/html; charset=utf-8", "", Dasyure_HTTP_Messages.S401);
   end HTML_Unauthorized;

   function HTML_Unprocessable return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Build
        ("text/html; charset=utf-8", "", Dasyure_HTTP_Messages.S422);
   end HTML_Unprocessable;

   function HTML_Misdirected return Dasyure_HTTP_Response.Data is
   begin
      return Dasyure_HTTP_Response.Build
        ("text/html; charset=utf-8", "", Dasyure_HTTP_Messages.S421);
   end HTML_Misdirected;

   function Lower (Value : String) return String
     renames Ada.Characters.Handling.To_Lower;

   function Strip_Colons (Value : String) return String is
      Result : Unbounded_String;
   begin
      for Ch of Value loop
         if Ch /= ':' then
            Append (Result, Ch);
         end if;
      end loop;

      return To_String (Result);
   end Strip_Colons;

   function URL_Host (URL : String) return String is
      Start : Natural := URL'First;
      Slash : Natural;
   begin
      if Starts_With (URL, "https://") then
         Start := URL'First + 8;
      elsif Starts_With (URL, "http://") then
         Start := URL'First + 7;
      end if;

      if Start > URL'Last then
         return "";
      end if;

      Slash := Ada.Strings.Fixed.Index (URL (Start .. URL'Last), "/");
      if Slash = 0 then
         return URL (Start .. URL'Last);
      end if;

      return URL (Start .. Slash - 1);
   end URL_Host;

   function ISO_UTC (Value : Ada.Calendar.Time) return String is
      Image : constant String :=
        Ada.Calendar.Formatting.Image
          (Date                  => Value,
           Include_Time_Fraction => False,
           Time_Zone             => 0);
   begin
      return Image (Image'First .. Image'First + 9)
        & "T"
        & Image (Image'First + 11 .. Image'Last)
        & "Z";
   end ISO_UTC;

   function JSON_String (Value : String) return String is
   begin
      return Dasyure_JSON_Helpers.JSON_String (Value);
   end JSON_String;

   function With_Private_State
     (Payload : String;
      State   : String) return String
   is
   begin
      if State = ""
        or else Payload'Length < 2
        or else Payload (Payload'Last) /= '}'
      then
         return Payload;
      end if;

      return Payload (Payload'First .. Payload'Last - 1)
        & ",""instance_state"":"
        & JSON_String (State)
        & "}";
   end With_Private_State;

   function String_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : String := "") return String renames Dasyure_JSON.String_Field;

   function Number_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Natural := 0) return Natural renames Dasyure_JSON.Natural_Field;

   function Boolean_Field
     (Object  : Dasyure_JSON.Value;
      Name    : String;
      Default : Boolean := False) return Boolean renames Dasyure_JSON.Boolean_Field;

   function Object_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value renames Dasyure_JSON.Object_Field;

   function JSON_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value renames Dasyure_JSON.Optional_Field;

   function Array_Field
     (Object : Dasyure_JSON.Value;
      Name   : String) return Dasyure_JSON.Value renames Dasyure_JSON.Array_Field;

   function Number_Image (Value : Natural) return String is
   begin
      return Ada.Strings.Fixed.Trim (Natural'Image (Value), Ada.Strings.Both);
   end Number_Image;

   function Integer_Image (Value : Long_Long_Integer) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Long_Long_Integer'Image (Value), Ada.Strings.Both);
   end Integer_Image;

   function Read_File (Path : String) return String
     renames Dasyure_FS.Read_Text_File;

   function Read_Raw_File (Path : String) return String is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Read_Raw_File_Under (Root, Path);
   end Read_Raw_File;

   function Read_Trimmed_Lines
     (Path         : String;
      Skip_Deleted : Boolean := False) return String_Vectors.Vector
   is
      Result : String_Vectors.Vector;
   begin
      if not Dasyure_FS.Exists (Path) then
         return Result;
      end if;

      declare
         Data  : constant String := Read_File (Path);
         Start : Natural := Data'First;
      begin
         while Data /= "" and then Start <= Data'Last loop
            declare
               Stop : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Source  => Data,
                    Pattern => String'(1 => ASCII.LF),
                    From    => Start);
               Last : constant Natural :=
                 (if Stop = 0 then Data'Last else Stop - 1);
            begin
               if Last >= Start then
                  declare
                     Line : constant String :=
                       Ada.Strings.Fixed.Trim
                         (Data (Start .. Last), Ada.Strings.Both);
                  begin
                     if Line /= ""
                       and then
                         (not Skip_Deleted or else Line (Line'First) /= '-')
                     then
                        Result.Append (To_Unbounded_String (Line));
                     end if;
                  end;
               end if;

               exit when Stop = 0;
               Start := Stop + 1;
            end;
         end loop;
      end;

      return Result;
   end Read_Trimmed_Lines;

   function Write_File (Path, Data : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Write_Text_File_Under (Root, Path, Data);
   end Write_File;

   function Write_Raw_File (Path, Data : String) return Boolean is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Write_Raw_File_Under (Root, Path, Data);
   end Write_Raw_File;

   function Write_Raw_File_Range
     (Path  : String;
      Data  : String;
      First : Natural;
      Last  : Natural) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      return Dasyure_FS.Write_Raw_File_Range_Under
        (Root, Path, Data, First, Last);
   end Write_Raw_File_Range;

   function Random_Name (Length : Positive) return String is
   begin
      return Dasyure_Unpredictable_Token.Random_Hex (Length);
   end Random_Name;

   function Random_String (Salt : String := "") return String is
      pragma Unreferenced (Salt);
   begin
      return Random_Name (32);
   end Random_String;

   function App_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String
   is
   begin
      return Dasyure_OAuth.App_Path (Config, ID);
   end App_Path;

   function App_Exists
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
   begin
      if not Is_Hex_String (ID) then
         return False;
      end if;

      return Dasyure_FS.Exists (App_Path (Config, ID));
   end App_Exists;

   function Unix_Seconds return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end Unix_Seconds;

   function Unix_Seconds_Of
     (Value : Ada.Calendar.Time) return Long_Long_Integer
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      Offset : constant Long_Long_Integer :=
        Long_Long_Integer
          (Ada.Calendar.Time_Zones.UTC_Time_Offset (Value)) * 60;
   begin
      return Long_Long_Integer (Value - Epoch) - Offset;
   end Unix_Seconds_Of;

   function ISO_UTC_From_Unix
     (Value : Long_Long_Integer) return String
   is
      function Two (N : Long_Long_Integer) return String is
         S : constant String := Integer_Image (N);
      begin
         if N < 10 then
            return "0" & S;
         end if;
         return S;
      end Two;

      function Four (N : Long_Long_Integer) return String is
         S : constant String := Integer_Image (N);
      begin
         if N < 10 then
            return "000" & S;
         elsif N < 100 then
            return "00" & S;
         elsif N < 1000 then
            return "0" & S;
         end if;
         return S;
      end Four;

      Days : constant Long_Long_Integer := Value / 86_400;
      Secs : constant Long_Long_Integer := Value mod 86_400;
      Z    : constant Long_Long_Integer := Days + 719_468;
      Era  : constant Long_Long_Integer :=
        (if Z >= 0 then Z else Z - 146_096) / 146_097;
      DOE  : constant Long_Long_Integer := Z - Era * 146_097;
      YOE  : constant Long_Long_Integer :=
        (DOE - DOE / 1_460 + DOE / 36_524 - DOE / 146_096) / 365;
      Doy  : constant Long_Long_Integer :=
        DOE - (365 * YOE + YOE / 4 - YOE / 100);
      MP   : constant Long_Long_Integer := (5 * Doy + 2) / 153;
      Day  : constant Long_Long_Integer :=
        Doy - (153 * MP + 2) / 5 + 1;
      Mon  : constant Long_Long_Integer :=
        MP + (if MP < 10 then 3 else -9);
      Year : constant Long_Long_Integer :=
        YOE + Era * 400 + (if Mon <= 2 then 1 else 0);
      Hour : constant Long_Long_Integer := Secs / 3_600;
      Min  : constant Long_Long_Integer := (Secs mod 3_600) / 60;
      Sec  : constant Long_Long_Integer := Secs mod 60;
   begin
      return Four (Year)
        & "-"
        & Two (Mon)
        & "-"
        & Two (Day)
        & "T"
        & Two (Hour)
        & ":"
        & Two (Min)
        & ":"
        & Two (Sec)
        & "Z";
   exception
      when others =>
         return "1970-01-01T00:00:00Z";
   end ISO_UTC_From_Unix;

   function Request_Body (Request : Dasyure_HTTP_Request.Data) return String is
   begin
      return To_String (Dasyure_HTTP_Request.Binary_Data (Request));
   end Request_Body;

   function Post_Parameter
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value;
      Name    : String) return String
   is
   begin
      return
        Dasyure_HTTP_In_Boundary.Post_Parameter
          (Request, Payload, JSON, Name);
   end Post_Parameter;

   function Post_Parameters
     (Request   : Dasyure_HTTP_Request.Data;
      Payload   : String;
      JSON      : Dasyure_JSON.Value;
      Name      : String;
      Separator : Character) return String
   is
   begin
      return
        Dasyure_HTTP_In_Boundary.Post_Parameters
          (Request, Payload, JSON, Name, Separator);
   end Post_Parameters;

   function Multipart_Boundary (Content_Type : String) return String is
      Key : constant String := "boundary=";
      Pos : constant Natural := Ada.Strings.Fixed.Index (Content_Type, Key);
   begin
      if Pos = 0 then
         return "";
      end if;

      declare
         Raw : constant String :=
           Content_Type (Pos + Key'Length .. Content_Type'Last);
         Semi : constant Natural := Ada.Strings.Fixed.Index (Raw, ";");
         Value : constant String :=
           (if Semi = 0 then Raw else Raw (Raw'First .. Semi - 1));
      begin
         if Value'Length >= 2
           and then Value (Value'First) = '"'
           and then Value (Value'Last) = '"'
         then
            return Value (Value'First + 1 .. Value'Last - 1);
         end if;

         return Value;
      end;
   exception
      when others =>
         return "";
   end Multipart_Boundary;

   function Multipart_Header
     (Payload  : String;
      Boundary : String;
      Name     : String) return String
   is
      pragma Unreferenced (Boundary);
      Marker : constant String := "name=""" & Name & """";
      Name_Pos : constant Natural := Ada.Strings.Fixed.Index (Payload, Marker);
   begin
      if Name_Pos = 0 then
         return "";
      end if;

      declare
         Header_End : constant Natural :=
           Ada.Strings.Fixed.Index (Payload (Name_Pos .. Payload'Last),
                                    ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF);
      begin
         if Header_End = 0 then
            return "";
         end if;

         return Payload (Name_Pos .. Header_End - 1);
      end;
   exception
      when others =>
         return "";
   end Multipart_Header;

   type Multipart_Field_Bounds is record
      Found : Boolean := False;
      First : Natural := 0;
      Last  : Natural := 0;
   end record;

   function Multipart_Field_Range
     (Payload  : String;
      Boundary : String;
      Name     : String) return Multipart_Field_Bounds
   is
      Marker : constant String := "name=""" & Name & """";
      Name_Pos : constant Natural := Ada.Strings.Fixed.Index (Payload, Marker);
      Sep : constant String := ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF;
   begin
      if Name_Pos = 0 or else Boundary = "" then
         return (Found => False, First | Last => 0);
      end if;

      declare
         Data_Start_Marker : constant Natural :=
           Ada.Strings.Fixed.Index (Payload (Name_Pos .. Payload'Last), Sep);
      begin
         if Data_Start_Marker = 0 then
            return (Found => False, First | Last => 0);
         end if;

         declare
            Data_Start : constant Natural := Data_Start_Marker + Sep'Length;
            Boundary_Marker : constant String :=
              ASCII.CR & ASCII.LF & "--" & Boundary;
            Boundary_Pos : constant Natural :=
              Ada.Strings.Fixed.Index
                (Payload (Data_Start .. Payload'Last), Boundary_Marker);
         begin
            if Boundary_Pos = 0 or else Boundary_Pos <= Data_Start then
               return (Found => False, First | Last => 0);
            end if;

            return
              (Found => True,
               First => Data_Start,
               Last  => Boundary_Pos - 1);
         end;
      end;
   exception
      when others =>
         return (Found => False, First | Last => 0);
   end Multipart_Field_Range;

   function Multipart_Field_Size
     (Payload  : String;
      Boundary : String;
      Name     : String) return Natural
   is
      Bounds : constant Multipart_Field_Bounds :=
        Multipart_Field_Range (Payload, Boundary, Name);
   begin
      return
        (if Bounds.Found then Bounds.Last - Bounds.First + 1 else 0);
   end Multipart_Field_Size;

   function Multipart_Field
     (Payload  : String;
      Boundary : String;
      Name     : String) return String
   is
      Bounds : constant Multipart_Field_Bounds :=
        Multipart_Field_Range (Payload, Boundary, Name);
   begin
      if not Bounds.Found then
         return "";
      end if;

      return Payload (Bounds.First .. Bounds.Last);
   exception
      when others =>
         return "";
   end Multipart_Field;

   function Multipart_Filename
     (Payload  : String;
      Boundary : String;
      Name     : String) return String
   is
      Header : constant String := Multipart_Header (Payload, Boundary, Name);
      Key : constant String := "filename=""";
      Pos : constant Natural := Ada.Strings.Fixed.Index (Header, Key);
   begin
      if Pos = 0 then
         return "";
      end if;

      declare
         Start : constant Natural := Pos + Key'Length;
         Stop : constant Natural :=
           Ada.Strings.Fixed.Index (Header (Start .. Header'Last), """");
      begin
         if Stop = 0 or else Stop <= Start then
            return "";
         end if;

         return Header (Start .. Stop - 1);
      end;
   exception
      when others =>
         return "";
   end Multipart_Filename;

   function Value_Contains
     (Value  : Dasyure_JSON.Value;
      Wanted : String) return Boolean
   is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Value)) = Wanted;
      elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Value);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Item : constant Dasyure_JSON.Value := Get (Arr, Index);
               begin
                  if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                    and then String'(Dasyure_JSON.Get (Item)) = Wanted
                  then
                     return True;
                  end if;
               end;
            end loop;
         end;
      end if;

      return False;
   exception
      when others =>
         return False;
   end Value_Contains;

   function Is_Public (Object : Dasyure_JSON.Value) return Boolean
     renames Dasyure_Addressing.Is_Public;

   function Actor_ID (Object : Dasyure_JSON.Value) return String;

   function Home_Allows_Timeline_Object
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Viewer_Ready : Boolean;
      Viewer : Dasyure_Storage.User) return Boolean;

   function Attributed_To (Object : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
      Attributed : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
          and then Dasyure_JSON.Has_Field
          (Object, "attributedTo")
         then Dasyure_JSON.Field (Object, "attributedTo") else Dasyure_JSON.Create_Null);
   begin
      if Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Attributed));
      elsif Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.Object_Value then
         return String_Field (Attributed, "id");
      elsif Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Attributed);
         begin
            for Index in 1 .. Length (Arr) loop
               declare
                  Item : constant Dasyure_JSON.Value := Get (Arr, Index);
               begin
                  if Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
                    and then String_Field (Item, "type") = "Person"
                    and then String_Field (Item, "id") /= ""
                  then
                     return String_Field (Item, "id");
                  end if;
               end;
            end loop;
         end;
      end if;

      return String_Field (Object, "actor");
   end Attributed_To;

   --  An opaque instance used to have its posts refused to the
   --  client: no like, no boost, no follow, no accepting a follow
   --  request, no voting in a poll.  That was never the agreed
   --  penalty.  Opaque means the prober got no answer -- a timeout, a
   --  rate limit, silence -- and the only penalty for it is a fixed
   --  forty-eight hour delay, applied when the payload lands in tmp.
   --
   --  The inbound path stopped rejecting opaque instances when that
   --  was settled; these four outbound refusals were left behind, and
   --  they answered 422 while logging at DEBUG, which production has
   --  off.  So the button did nothing and nothing said why.

   Addressing : constant array (1 .. 5) of Unbounded_String :=
     [To_Unbounded_String ("to"), To_Unbounded_String ("cc"),
      To_Unbounded_String ("bto"), To_Unbounded_String ("bcc"),
      To_Unbounded_String ("audience")];

   function Visibility (Object : Dasyure_JSON.Value) return String is
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value then
         declare
            Actor : constant String := Actor_ID (Object);
            Followers : constant String := Actor & "/followers";
            Public_In_To : constant Boolean :=
              Dasyure_Addressing.Is_Public_To (Object);
            Public_In_CC : constant Boolean :=
              Dasyure_Addressing.Is_Public_CC (Object);
            Followers_In_To : constant Boolean :=
              Actor /= ""
              and then Dasyure_JSON.Has_Field (Object, "to")
              and then Value_Contains (Dasyure_JSON.Field (Object, "to"), Followers);
         begin
            return Mastodon_Visibility
              (Public_In_To, Public_In_CC, Followers_In_To);
         end;
      end if;

      return "private";
   end Visibility;

   function Masto_Date (Value : String) return String is
   begin
      if Value'Length <= 1_000
        and then Dasyure_Mastoapi_Classification_Helpers
          .Masto_Date_Has_Enough_Length (Value)
      then
         return
           Dasyure_Mastoapi_Classification_Helpers.Masto_Date_From_ISO
             (Value);
      end if;

      return ISO_UTC (Ada.Calendar.Clock);
   exception
      when others =>
         return ISO_UTC (Ada.Calendar.Clock);
   end Masto_Date;

   function Object_Path_By_MD5
     (Config : Dasyure_Server_Config.Server_Config;
      MD5    : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "object"),
         MD5 & ".json");
   end Object_Path_By_MD5;

   function Status_ID
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return String
   is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
      MD5   : constant String := GNAT.MD5.Digest (ID);
      Path  : constant String := Object_Path_By_MD5 (Config, MD5);
      Stamp : Long_Long_Integer := 0;
   begin
      if Dasyure_FS.Exists (Path) then
         declare
            Object : constant Dasyure_JSON.Value :=
              Dasyure_JSON.Read (Read_File (Path));
            Published : constant String := String_Field (Object, "published");
         begin
            -- Use the object's own stable "published" timestamp, not the
            -- file's last-modification time: an edit rewrites the file
            -- (Overwrite_Object), which would otherwise change this
            -- client-visible id on every edit, breaking the Mastodon API
            -- guarantee that a status id never changes across edits.
            if Published'Length >= 19 then
               Stamp := Long_Long_Integer
                 (Dasyure_Queue.Parse_ISO_UTC (Published) - Epoch);
            else
               Stamp := Long_Long_Integer
                 (Dasyure_FS.Modification_Time (Path) - Epoch);
            end if;
         end;
      end if;

      return Integer_Image (Stamp) & MD5;
   exception
      when others =>
         return "0" & GNAT.MD5.Digest (ID);
   end Status_ID;

   function Actor_ID (Object : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
      Attributed : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
          and then Dasyure_JSON.Has_Field
          (Object, "attributedTo")
         then Dasyure_JSON.Field (Object, "attributedTo") else Dasyure_JSON.Create_Null);
   begin
      if Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.String_Value then
         return String'(Dasyure_JSON.Get (Attributed));
      elsif Dasyure_JSON.Kind (Attributed) = Dasyure_JSON.Object_Value then
         return String_Field (Attributed, "id");
      end if;

      return String_Field (Object, "actor");
   end Actor_ID;

   function Account
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : Dasyure_JSON.Value;
      Viewer_UID : String := "";
      Local_Counts_Protected : Boolean := False) return String;

   function Local_Account
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Viewer_UID : String := "") return String;

   function Account_From_User
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Viewer_UID : String := "") return String;

   function Local_UID_From_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : String) return String
   is
      Prefix : constant String := To_String (Config.Baseurl) & "/";
      Rest   : constant String :=
        (if Starts_With (Actor, Prefix)
         then Actor (Actor'First + Prefix'Length .. Actor'Last)
         else "");
      Slash  : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
   begin
      if Rest = "" or else Slash /= 0 then
         return "";
      end if;

      return Rest;
   exception
      when others =>
         return "";
   end Local_UID_From_Actor;

   function Account_For_Actor
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : String;
      Viewer_UID : String := "") return String
   is
      UID : constant String := Local_UID_From_Actor (Config, Actor);
      Actor_Object : Dasyure_JSON.Value;
   begin
      if UID /= "" then
         return Local_Account (Config, UID, Viewer_UID);
      elsif Dasyure_Storage.Get_Object (Config, Actor, Actor_Object) then
         return Account (Config, Actor_Object, Viewer_UID);
      --  An author nobody fetched -- a post that reached a timeline through
      --  somebody else.  Its status page answered 404, and so would its
      --  account page, which looks the actor up by digest.  A placeholder
      --  makes both open now, and the real actor is asked for.
      elsif Dasyure_Storage.Ensure_Placeholder_Actor (Config, Actor)
        and then Dasyure_Storage.Get_Object (Config, Actor, Actor_Object)
      then
         declare
            Viewer : Dasyure_Storage.User;
         begin
            if Viewer_UID /= ""
              and then Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer)
              and then Dasyure_Storage.Is_Placeholder (Actor_Object)
              and then not Dasyure_Storage.Enqueue_Actor_Refresh
                (Viewer, Actor)
            then
               Dasyure_Log.Warn_XULF
                 (Context => "mastoapi.account",
                  Event   => "refresh-not-queued",
                  Reason  => "placeholder-actor-refresh-enqueue-failed",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1,
                  Extra   =>
                    Dasyure_Log.Field ("actor", Actor)
                    & Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "actor,retry");
            end if;
         end;
         return Account (Config, Actor_Object, Viewer_UID);
      end if;

      return "";
   end Account_For_Actor;

   function Tags (Object : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
      Fields : constant Dasyure_JSON.Value :=
        Dasyure_Status_Projection.Tag_Fields (Object);
   begin
      return ",""mentions"":" & Write (Dasyure_JSON.Field (Fields, "mentions"))
        & ",""tags"":" & Write (Dasyure_JSON.Field (Fields, "tags"))
        & ",""emojis"":" & Write (Dasyure_JSON.Field (Fields, "emojis"));
   end Tags;

   function Media_Attachments
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      Attachments : constant Dasyure_JSON.Value := Array_Field (Object, "attachment");
      Result : Unbounded_String := To_Unbounded_String ("[");
      First  : Boolean := True;
      Count  : Natural := 0;
      ID     : constant String := String_Field (Object, "id");
   begin
      for Index in 1 .. Length (Attachments) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Attachments, Index);
            Raw_Type : constant String := String_Field (Item, "type");
            Raw_Media_Type : constant String :=
              String_Field (Item, "mediaType");
            Lower_Media_Type : constant String := Lower (Raw_Media_Type);
            Kind : constant String :=
              (if Starts_With (Lower_Media_Type, "video")
                 or else Starts_With (Lower_Media_Type, "audio")
                 or else Starts_With (Lower_Media_Type, "image")
               then Raw_Media_Type
               elsif Raw_Type /= ""
               then Raw_Type
               else Raw_Media_Type);
            Lower_Kind : constant String := Lower (Kind);
            Raw_URL : constant String :=
              (if String_Field (Item, "href") /= ""
               then String_Field (Item, "href")
               else String_Field (Item, "url"));
            Resolution_Accepted : constant Boolean :=
              Dasyure_URL_Helpers.Site_Relative_Resolution_Input_Accepted
                (ID, Raw_URL);
            URL : constant String :=
              (if Starts_With (Raw_URL, "/")
               then
                 (if Resolution_Accepted
                  then Dasyure_URL_Helpers.Resolve_Site_Relative_URL
                    (ID, Raw_URL)
                  else "")
               else Raw_URL);
            Name : constant String := String_Field (Item, "name");
            Width  : constant Natural := Number_Field (Item, "width");
            Height : constant Natural := Number_Field (Item, "height");
            MType : constant String :=
              (if Starts_With (Lower_Kind, "video")
                 or else Lower_Kind = "video"
               then "video"
               elsif Starts_With (Lower_Kind, "audio")
                 or else Lower_Kind = "audio"
               then "audio"
               elsif Starts_With (Lower_Kind, "image")
                 or else Lower_Kind = "image"
               then "image"
               else "");
         begin
            if URL /= "" and then MType /= "" then
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.media_attachment",
                  Event   => "attachment-accepted",
                  Reason  =>
                    (if Starts_With (Raw_URL, "/")
                     then "site-relative-url-resolved-from-object-origin"
                     else "attachment-url-already-absolute"),
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1,
                  Site    => "xulf-8f207905-b5b3-4351-b9e4-bf1a6db276f5",
                  Extra   =>
                    Dasyure_Log.Field ("action", "serialize-media-attachment")
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field
                      ("configured-baseurl", To_String (Config.Baseurl))
                    & Dasyure_Log.Field ("raw-url", Raw_URL)
                    & Dasyure_Log.Field ("resolved-url", URL)
                    & Dasyure_Log.Field ("raw-type", Raw_Type)
                    & Dasyure_Log.Field ("media-type", Raw_Media_Type)
                    & Dasyure_Log.Field ("attachment-type", MType)
                    & Dasyure_Log.Field
                      ("site-relative",
                       (if Starts_With (Raw_URL, "/") then "true" else "false"))
                    & Dasyure_Log.Field
                      ("resolution-accepted",
                       (if Resolution_Accepted then "true" else "false"))
                    & Dasyure_Log.Field ("accepted", "true")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,object-id,configured-baseurl,raw-url,resolved-url,"
                    & "raw-type,media-type,attachment-type,site-relative,"
                    & "resolution-accepted,accepted,retry");
               if not First then
                  Append (Result, ",");
               end if;
               First := False;
               Append
                 (Result,
                  "{""id"":"
                  & JSON_String (ID & "_" & Number_Image (Count))
                  & ",""url"":"
                  & JSON_String (URL)
                  & ",""preview_url"":"
                  & JSON_String (URL)
                  & ",""remote_url"":"
                  & JSON_String (URL)
                  & ",""description"":"
                  & JSON_String (Name)
                  & ",""type"":"
                  & JSON_String (MType)
                  & (if Width > 0 and then Height > 0
                     then ",""meta"":{""original"":{""width"":"
                       & Number_Image (Width) & ",""height"":"
                       & Number_Image (Height) & "}}"
                     else "")
                  & "}");
               Count := Count + 1;
            elsif Raw_URL /= "" then
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.media_attachment",
                  Event   => "attachment-rejected",
                  Reason  =>
                    (if MType = ""
                     then "unsupported-attachment-type"
                     elsif Starts_With (Raw_URL, "/")
                       and then not Resolution_Accepted
                     then "site-relative-url-exceeds-resolution-contract"
                     else "site-relative-url-has-no-valid-object-origin"),
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1,
                  Site    => "xulf-4b45cd38-c78c-4b07-9197-39d62dd9ac91",
                  Extra   =>
                    Dasyure_Log.Field ("action", "serialize-media-attachment")
                    & Dasyure_Log.Field ("object-id", ID)
                    & Dasyure_Log.Field
                      ("configured-baseurl", To_String (Config.Baseurl))
                    & Dasyure_Log.Field ("raw-url", Raw_URL)
                    & Dasyure_Log.Field ("resolved-url", URL)
                    & Dasyure_Log.Field ("raw-type", Raw_Type)
                    & Dasyure_Log.Field ("media-type", Raw_Media_Type)
                    & Dasyure_Log.Field ("attachment-type", MType)
                    & Dasyure_Log.Field
                      ("site-relative",
                       (if Starts_With (Raw_URL, "/") then "true" else "false"))
                    & Dasyure_Log.Field
                      ("resolution-accepted",
                       (if Resolution_Accepted then "true" else "false"))
                    & Dasyure_Log.Field ("accepted", "false")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,object-id,configured-baseurl,raw-url,resolved-url,"
                    & "raw-type,media-type,attachment-type,site-relative,"
                    & "resolution-accepted,accepted,retry");
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   end Media_Attachments;

   --  The pictures of a post, as media_attachments has them.
   function Image_Count (List : Dasyure_JSON.Value) return Natural is
      Result : Natural := 0;
   begin
      if Dasyure_JSON.Kind (List) = Dasyure_JSON.Array_Value then
         for Index in 1 .. Dasyure_JSON.Length (List) loop
            if String_Field (Dasyure_JSON.Get (List, Index), "type") = "image"
            then
               Result := Result + 1;
            end if;
         end loop;
      end if;
      return Result;
   end Image_Count;

   --  in_gallery, on a post with pictures and for a user known: whether UID
   --  chose it for the gallery.  Nobody else is told.
   procedure Set_In_Gallery
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      ID     : String;
      Post   : in out Dasyure_JSON.Value) is
   begin
      if UID /= ""
        and then Image_Count (Array_Field (Post, "media_attachments")) > 0
      then
         Dasyure_JSON.Set_Field
           (Post, "in_gallery", Dasyure_Gallery.Contains (Config, UID, ID));
      end if;
   end Set_In_Gallery;

   function Poll (Config : Dasyure_Server_Config.Server_Config;
                  Object : Dasyure_JSON.Value;
                  Viewer_Actor : String := "";
                  Voted  : Boolean := False) return String
   is
      use Dasyure_JSON;
      ID : constant String := String_Field (Object, "id");
      End_Date : constant String :=
        (if String_Field (Object, "endTime") /= ""
         then String_Field (Object, "endTime")
         else String_Field (Object, "closed"));
      Closed : constant String := String_Field (Object, "closed");
      Multiple : constant Boolean :=
        Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
          and then Dasyure_JSON.Has_Field (Object,
          "anyOf");
      Options_Array : constant Dasyure_JSON.Value :=
        (if Multiple then Array_Field (Object, "anyOf")
         else Array_Field (Object, "oneOf"));
      Options : Unbounded_String := To_Unbounded_String ("[");
      Own_Votes : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      First_Own_Vote : Boolean := True;
      Votes : Natural := 0;

      function Is_Own_Vote (Option_Name : String) return Boolean is
         Children : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Object_Children (Config, ID);
      begin
         if Viewer_Actor = "" or else Dasyure_JSON.Kind (Children) /= Dasyure_JSON.Array_Value then
            return False;
         end if;

         declare
            Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Children);
         begin
            for Child_Index in 1 .. Length (Items) loop
               declare
                  Child_ID : constant String :=
                    Dasyure_Queue.Object_ID (Get (Items, Child_Index));
                  Child : Dasyure_JSON.Value;
               begin
                  if Child_ID /= ""
                    and then Dasyure_Storage.Get_Object
                      (Config, Child_ID, Child)
                    and then String_Field (Child, "attributedTo") = Viewer_Actor
                    and then String_Field (Child, "name") = Option_Name
                  then
                     return True;
                  end if;
               end;
            end loop;
         end;

         return False;
      end Is_Own_Vote;
   begin
      if ID = "" or else End_Date = "" then
         return "null";
      end if;

      for Index in 1 .. Length (Options_Array) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Options_Array, Index);
            Replies : constant Dasyure_JSON.Value := Object_Field (Item, "replies");
            Count : constant Natural := Number_Field (Replies, "totalItems", 0);
            Title : constant String := String_Field (Item, "name");
            Own : constant Boolean := Is_Own_Vote (Title);
         begin
            if Title /= "" then
               if not First then
                  Append (Options, ",");
               end if;
               First := False;
               Votes := Votes + Count;
               if Own then
                  if not First_Own_Vote then
                     Append (Own_Votes, ",");
                  end if;
                  First_Own_Vote := False;
                  Append (Own_Votes, Number_Image (Natural (Index - 1)));
               end if;
               Append
                 (Options,
                  "{""title"":"
                  & JSON_String (Title)
                  & ",""votes_count"":"
                  & Number_Image (Count)
                  & "}");
            end if;
         end;
      end loop;

      Append (Options, "]");
      Append (Own_Votes, "]");

      return
        "{""id"":"
        & JSON_String (Status_ID (Config, ID))
        & ",""expires_at"":"
        & JSON_String (Masto_Date (End_Date))
        & ",""expired"":"
        & (if Closed = "" then "false" else "true")
        & ",""multiple"":"
        & (if Multiple then "true" else "false")
        & ",""options"":"
        & To_String (Options)
        & ",""votes_count"":"
        & Number_Image (Votes)
        & ",""emojis"":[],""voted"":"
        & (if Voted or else not First_Own_Vote then "true" else "false")
        & ",""own_votes"":"
        & To_String (Own_Votes)
        & "}";
   end Poll;

   function Custom_Emojis
     (Config : Dasyure_Server_Config.Server_Config;
      Query  : String := "") return Unbounded_String
   is
      use Dasyure_JSON;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      Accepted : Natural := 0;
      Rejected : Natural := 0;
      Query_Skipped : Natural := 0;
      Search_Enabled : constant Boolean := Query /= "";

      procedure Add_Emoji
        (Shortname : String;
         URL       : String)
      is
         Shortcode : constant String := Strip_Colons (Shortname);
      begin
         if Search_Enabled
           and then not Dasyure_Emoji_Helpers
             .Picker_Query_Matches_Shortcode (Query, Shortname)
         then
            Query_Skipped := Query_Skipped + 1;
            return;
         end if;

         declare
            Resolved : constant String :=
              Dasyure_Emoji_Content.Resolve_Emoji_URL (Config, URL);
            Media_Type : constant String :=
              Dasyure_String_Helpers.Media_Type_By_Ext (Resolved);
         begin
            if not Dasyure_Emoji_Helpers.Picker_URL_Accepted
              (Resolved, Media_Type)
            then
               Rejected := Rejected + 1;
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.custom_emojis",
                  Event   => "entry-rejected",
                  Reason  => "not-an-http-image-url",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1303,
                  Site    => "xulf-2a6c8d10-783f-4e74-b9b8-5187edaa1e6b",
                  Extra   =>
                    Dasyure_Log.Field ("action", "publish-picker-entry")
                    & Dasyure_Log.Field ("query", Query)
                    & Dasyure_Log.Field ("shortname", Shortname)
                    & Dasyure_Log.Field ("shortcode", Shortcode)
                    & Dasyure_Log.Field ("configured-url", URL)
                    & Dasyure_Log.Field ("resolved-url", Resolved)
                    & Dasyure_Log.Field ("media-type", Media_Type)
                    & Dasyure_Log.Field ("accepted", "false")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "action,query,shortname,shortcode,configured-url,"
                    & "resolved-url,media-type,accepted,retry");
               return;
            end if;

            Accepted := Accepted + 1;
            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.custom_emojis",
               Event   => "entry-accepted",
               Reason  => "http-image-url",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 1330,
               Site    => "xulf-97daf83a-b4b7-474f-a39e-0abdd9cfb58e",
               Extra   =>
                 Dasyure_Log.Field ("action", "publish-picker-entry")
                 & Dasyure_Log.Field ("query", Query)
                 & Dasyure_Log.Field ("shortname", Shortname)
                 & Dasyure_Log.Field ("shortcode", Shortcode)
                 & Dasyure_Log.Field ("configured-url", URL)
                 & Dasyure_Log.Field ("resolved-url", Resolved)
                 & Dasyure_Log.Field ("media-type", Media_Type)
                 & Dasyure_Log.Field ("accepted", "true")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,query,shortname,shortcode,configured-url,"
                 & "resolved-url,media-type,accepted,retry");

            if not First then
               Append (Result, ",");
            end if;
            First := False;

            Append
              (Result,
               "{""shortcode"":"
               & JSON_String (Shortcode)
               & ",""url"":"
               & JSON_String (Resolved)
               & ",""static_url"":"
               & JSON_String (Resolved)
               & ",""visible_in_picker"":true");
            Append (Result, "}");
         end;
      end Add_Emoji;

      procedure Add_Field (Name : String; Value : Dasyure_JSON.Value) is
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            Add_Emoji (Name, String'(Dasyure_JSON.Get (Value)));
         end if;
      end Add_Field;

   begin
      if Search_Enabled
        and then not Dasyure_Emoji_Helpers.Picker_Query_Accepted (Query)
      then
         Append (Result, "]");
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.custom_emojis",
            Event   => "query-rejected",
            Reason  => "picker-query-outside-contract",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1372,
            Site    => "xulf-8d4bcf12-30a1-462f-bce0-907d65fa31e8",
            Extra   =>
              Dasyure_Log.Field ("action", "filter-custom-emojis")
              & Dasyure_Log.Field ("query", Query)
              & Dasyure_Log.Field ("query-length", Query'Length)
              & Dasyure_Log.Field
                ("minimum-length",
                 Dasyure_Emoji_Helpers.Min_Picker_Query_Length)
              & Dasyure_Log.Field ("accepted", "false")
              & Dasyure_Log.Field ("response-bytes", Length (Result))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,query,query-length,minimum-length,accepted,"
              & "response-bytes,retry");
         return Result;
      end if;

      declare
         Data : constant Dasyure_JSON.Value :=
           Dasyure_Emoji_Content.Emoji_Map (Config);
      begin
         if Dasyure_JSON.Kind (Data) = Dasyure_JSON.Object_Value then
            Dasyure_JSON.Iterate (Data, Add_Field'Access);
         end if;
      end;

      Append (Result, "]");
      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.custom_emojis",
         Event   => "response-ready",
         Reason  => "emoji-catalog-filtered",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 1361,
         Site    => "xulf-4628bf7c-2406-4d95-8c26-5a508461cc19",
         Extra   =>
           Dasyure_Log.Field ("action", "serialize-custom-emojis")
           & Dasyure_Log.Field ("baseurl", To_String (Config.Baseurl))
           & Dasyure_Log.Field ("query", Query)
           & Dasyure_Log.Field
             ("search-enabled", (if Search_Enabled then "true" else "false"))
           & Dasyure_Log.Field ("accepted", Accepted)
           & Dasyure_Log.Field ("rejected", Rejected)
           & Dasyure_Log.Field ("query-skipped", Query_Skipped)
           & Dasyure_Log.Field ("response-bytes", Length (Result))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,baseurl,query,search-enabled,accepted,rejected,"
           & "query-skipped,response-bytes,retry");
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.custom_emojis",
            Event   => "response-failed",
            Reason  => "custom-emoji-serialization-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1380,
            Extra   =>
              Dasyure_Log.Field ("action", "serialize-custom-emojis")
              & Dasyure_Log.Field ("baseurl", To_String (Config.Baseurl))
              & Dasyure_Log.Field ("query", Query)
              & Dasyure_Log.Field
                ("search-enabled",
                 (if Search_Enabled then "true" else "false"))
              & Dasyure_Log.Field ("accepted", Accepted)
              & Dasyure_Log.Field ("rejected", Rejected)
              & Dasyure_Log.Field ("query-skipped", Query_Skipped)
              & Dasyure_Log.Field
                ("exception", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return To_Unbounded_String ("[]");
   end Custom_Emojis;

   --  The peers were read from the shared inboxes earlier releases
   --  collected from every actor they fetched; none is collected now, and
   --  none is listed (Mastodon answers the same when it hides them).
   function Peers
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      pragma Unreferenced (Config);
   begin
      return "[]";
   end Peers;

   -- Converts an AS2 "tag" array (Emoji entries: name=":shortcode:",
   -- icon.url=...) into a Mastodon-API "emojis" array
   -- (shortcode/url/static_url/visible_in_picker, colons stripped from the
   -- shortcode). Shared by Account (remote and local actors alike) and
   -- Credentials (the verify_credentials/update_credentials "my own
   -- account" view, which builds its response independently rather than
   -- through Account) so the two can't drift on this conversion again.
   function Mastodon_Emojis_JSON
     (Tags : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First  : Boolean := True;
   begin
      for Index in 1 .. Length (Tags) loop
         declare
            Tag  : constant Dasyure_JSON.Value := Get (Tags, Index);
            Icon : constant Dasyure_JSON.Value := Object_Field (Tag, "icon");
            Name : constant String := String_Field (Tag, "name");
            URL  : constant String := String_Field (Icon, "url");
         begin
            if String_Field (Tag, "type") = "Emoji"
              and then Name /= ""
              and then URL /= ""
            then
               if not First then
                  Append (Result, ",");
               end if;
               First := False;
               Append
                 (Result,
                  "{""shortcode"":"
                  & JSON_String (Strip_Colons (Name))
                  & ",""url"":"
                  & JSON_String (URL)
                  & ",""static_url"":"
                  & JSON_String (URL)
                  & ",""visible_in_picker"":true}");
            end if;
         end;
      end loop;
      Append (Result, "]");
      return To_String (Result);
   end Mastodon_Emojis_JSON;

   function Account
     (Config : Dasyure_Server_Config.Server_Config;
      Actor  : Dasyure_JSON.Value;
      Viewer_UID : String := "";
      Local_Counts_Protected : Boolean := False) return String
   is
      use Dasyure_JSON;
      ID : constant String := String_Field (Actor, "id");
      Preferred : constant String := String_Field (Actor, "preferredUsername");
      Display : constant String :=
        (if String_Field (Actor, "name") /= ""
         then String_Field (Actor, "name")
         else Preferred);
      Raw_Created : constant String :=
        (if String_Field (Actor, "published") /= ""
         then String_Field (Actor, "published")
         else "1970-01-01T00:00:00Z");
      Note : constant String := String_Field (Actor, "summary");
      Icon : constant Dasyure_JSON.Value := Object_Field (Actor, "icon");
      Image : constant Dasyure_JSON.Value := Object_Field (Actor, "image");
      Avatar : constant String :=
        (if String_Field (Icon, "url") /= ""
         then String_Field (Icon, "url")
         else To_String (Config.Baseurl) & "/static/dasyure/default-icon.png");
      Header : constant String := String_Field (Image, "url");
      Tags : constant Dasyure_JSON.Value := Array_Field (Actor, "tag");
      Attachments : constant Dasyure_JSON.Value := Array_Field (Actor, "attachment");
      Local_UID : constant String := Local_UID_From_Actor (Config, ID);
      Created : constant String :=
        (if Local_UID = "" or else Local_Counts_Protected
         then Raw_Created
         else Dasyure_Mental_Health.Visible_Join_Date
           (Viewer_UID, Raw_Created));
      Raw_Followers_Count : constant Natural :=
        Number_Field
          (Actor, "followersCount", Number_Field (Actor, "followers_count", 0));
      Raw_Following_Count : constant Natural :=
        Number_Field
          (Actor, "followingCount", Number_Field (Actor, "following_count", 0));
      Followers_Count : constant Natural :=
        (if Local_UID = "" or else Local_Counts_Protected
         then Raw_Followers_Count
         else Dasyure_Mental_Health.Visible_Contact_Count
           (Viewer_UID, Raw_Followers_Count));
      Following_Count : constant Natural :=
        (if Local_UID = "" or else Local_Counts_Protected
         then Raw_Following_Count
         else Dasyure_Mental_Health.Visible_Contact_Count
           (Viewer_UID, Raw_Following_Count));
      Raw_Statuses_Count : constant Natural :=
        Number_Field
          (Actor, "statusesCount",
           Number_Field (Actor, "statuses_count",
             Number_Field (Actor, "totalItems", 0)));
      Statuses_Count : constant Natural :=
        (if Local_UID = "" or else Local_Counts_Protected
         then Raw_Statuses_Count
         else Dasyure_Mental_Health.Visible_Post_Count
           (Viewer_UID      => Viewer_UID,
            Real_Count      => Raw_Statuses_Count,
            Followers_Count => Raw_Followers_Count,
            Following_Count => Raw_Following_Count));
      Fields : Unbounded_String := To_Unbounded_String ("[");
      Field_First : Boolean := True;
   begin
      if ID = "" or else Preferred = "" then
         return "";
      end if;

      for Index in 1 .. Length (Attachments) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Attachments, Index);
            Name : constant String := String_Field (Item, "name");
            Value : constant String := String_Field (Item, "value");
         begin
            if String_Field (Item, "type") = "PropertyValue"
              and then Name /= ""
              and then Value /= ""
            then
               if not Field_First then
                  Append (Fields, ",");
               end if;
               Field_First := False;
               Append
                 (Fields,
                  "{""name"":"
                  & JSON_String (Name)
                  & ",""value"":"
                  & JSON_String (Value)
                  & ",""verified_at"":null}");
            end if;
         end;
      end loop;
      Append (Fields, "]");

      if Local_UID /= "" then
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.account",
            Event   => "contact-metrics-rendered",
            Reason  =>
              (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
               then "authenticated-real-metrics"
               else "anonymous-synthetic-metrics"),
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Site    => "xulf-321494ea-cda7-455a-a205-06bdb79a2a66",
            Extra   =>
              Dasyure_Log.Field ("account_uid", Local_UID)
              & Dasyure_Log.Field
                  ("viewer_uid", (if Viewer_UID = "" then "n/a" else Viewer_UID))
              & Dasyure_Log.Field
                  ("metric_visibility",
                   (if Dasyure_Mental_Health.Is_Authenticated (Viewer_UID)
                    then "real"
                    else "synthetic"))
              & Dasyure_Log.Field ("identity_visibility", "hidden")
              & Dasyure_Log.Field
                  ("visible_followers_count", Followers_Count'Image)
              & Dasyure_Log.Field
                  ("visible_following_count", Following_Count'Image)
              & Dasyure_Log.Field
                  ("visible_statuses_count", Statuses_Count'Image)
              & Dasyure_Log.Field ("visible_created_at", Created),
            Required_Fields =>
              "account_uid,viewer_uid,metric_visibility,identity_visibility,"
              & "visible_followers_count,visible_following_count,"
              & "visible_statuses_count,visible_created_at");
      end if;

      return
        "{""id"":"
        & JSON_String (GNAT.MD5.Digest (ID))
        & ",""username"":"
        & JSON_String (Preferred)
        & ",""display_name"":"
        & JSON_String (Display)
        & ",""discoverable"":true,""group"":"
        & (if String_Field (Actor, "type") = "Group" then "true" else "false")
        & ","
        & """hide_collections"":false,""indexable"":"
        & (if Boolean_Field (Actor, "indexable") then "true" else "false")
        & ","
        & """noindex"":false,""roles"":[],"
        & """acct"":"
        & JSON_String (Preferred & "@" & URL_Host (ID))
        & ",""created_at"":"
        & JSON_String (Created)
        & ",""last_status_at"":""1970-01-01"","
        & """bot"":"
        & (if String_Field (Actor, "type") = "Service" then "true" else "false")
        & ",""note"":"
        & JSON_String (Note)
        & ",""url"":"
        & JSON_String (ID)
        & ",""uri"":"
        & JSON_String (ID)
        & ",""avatar"":"
        & JSON_String (Avatar)
        & ",""avatar_static"":"
        & JSON_String (Avatar)
        & ",""header"":"
        & JSON_String (Header)
        & ",""header_static"":"
        & JSON_String (Header)
        & ",""emojis"":"
        & Mastodon_Emojis_JSON (Tags)
        & ",""locked"":"
        & (if Boolean_Field (Actor, "manuallyApprovesFollowers")
           then "true" else "false")
        & ","
        & """followers_count"":"
        & Number_Image (Followers_Count)
        & ",""following_count"":"
        & Number_Image (Following_Count)
        & ",""statuses_count"":"
        & Number_Image (Statuses_Count)
        & ",""fields"":"
        & To_String (Fields)
        & "}";
   end Account;

   function Local_Account
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Viewer_UID : String := "") return String
   is
      User : Dasyure_Storage.User;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "";
      end if;

      return Account_From_User (Config, User, Viewer_UID);
   exception
      when others =>
         return "";
   end Local_Account;

   function Resolve_Local_User
     (Config : Dasyure_Server_Config.Server_Config;
      Key    : String;
      User   : out Dasyure_Storage.User) return Boolean
   is
      User_Dir : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Started : Boolean := False;
   begin
      if Dasyure_Storage.Open_User (Config, Key, User) then
         return True;
      end if;

      if Key'Length /= 32
        or else not Is_Hex_String (Key)
        or else not Dasyure_FS.Exists (User_Dir)
      then
         return False;
      end if;

      Dasyure_FS.Start_Search
        (Search, User_Dir, "*",
         [Ada.Directories.Directory => True, others => False]);
      Started := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);

         declare
            UID : constant String := Ada.Directories.Simple_Name (Ent);
         begin
            if UID /= "." and then UID /= ".."
              and then Dasyure_Storage.Open_User (Config, UID, User)
              and then Lower (GNAT.MD5.Digest (To_String (User.Actor)))
                       = Lower (Key)
            then
               Dasyure_FS.End_Search (Search);
               return True;
            end if;
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      return False;
   exception
      when others =>
         if Started then
            Dasyure_FS.End_Search (Search);
         end if;
         return False;
   end Resolve_Local_User;

   function Contact_File_Count
     (User  : Dasyure_Storage.User;
      Cache : String) return Natural
   is
      Dir : constant String :=
        Ada.Directories.Compose (To_String (User.Basedir), Cache);
      Search  : Dasyure_FS.Search_Type;
      Ent     : Ada.Directories.Directory_Entry_Type;
      Count   : Natural := 0;
      Started : Boolean := False;
   begin
      --  Whom this account follows is the accounts that accepted, the same
      --  list the following page shows.  Counting files counted every
      --  follow that was never answered as well.
      if Cache = "following" then
         return Dasyure_JSON.Length
           (Dasyure_Storage.Contact_List (User, "following"));
      end if;
      if not Dasyure_FS.Exists (Dir) then
         return 0;
      end if;

      Dasyure_FS.Start_Search
        (Search, Dir, "*.json",
         [Ada.Directories.Ordinary_File => True, others => False]);
      Started := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            Name : constant String :=
              Ada.Directories.Simple_Name (Ada.Directories.Full_Name (Ent));
         begin
            if Name'Length < 7
              or else Name (Name'Last - 6 .. Name'Last) /= "_a.json"
            then
               Count := Count + 1;
            end if;
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      Started := False;
      return Count;
   exception
      when others =>
         if Started then
            Dasyure_FS.End_Search (Search);
         end if;

         return 0;
   end Contact_File_Count;

   function Local_Status_Count
     (User : Dasyure_Storage.User) return Natural
   is
      Target : constant Dasyure_Local_Delivery.Delivery_Target :=
        Dasyure_Local_Delivery.User_Target
          (User, Dasyure_Local_Delivery.Authored_Timeline);
      Count  : Natural := 0;
      State  : Dasyure_Local_Delivery.Live_Count_Status;
   begin
      Dasyure_Local_Delivery.Live_Count (Target, Count, State);
      if State = Dasyure_Local_Delivery.Live_Count_Read then
         return Count;
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.account-count",
         Event   => "unavailable",
         Reason  => "authored-live-count-unavailable",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 1,
         Site    => "xulf-c84ff233-53db-445b-8cab-f5474fdcc908",
         Extra   =>
           Dasyure_Log.Field ("uid", To_String (User.UID))
           & Dasyure_Log.Field
               ("live-count-status",
                Dasyure_Local_Delivery.Live_Count_Status'Image (State))
           & Dasyure_Log.Field ("retry", "true"),
         Required_Fields => "uid,live-count-status,retry");
      return 0;
   exception
      when Error : others =>
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.account-count",
            Event   => "failed",
            Reason  => "authored-live-count-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Site    => "xulf-318af45d-1693-49f6-b97f-291965195a1b",
            Extra   =>
              Dasyure_Log.Field ("uid", To_String (User.UID))
              & Dasyure_Log.Field
                  ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,error,retry");
         return 0;
   end Local_Status_Count;

   function Account_From_User
     (Config : Dasyure_Server_Config.Server_Config;
      User   : Dasyure_Storage.User;
      Viewer_UID : String := "") return String
   is
      Actor : Dasyure_JSON.Value;
      Followers_Count : constant Natural :=
        Contact_File_Count (User, "followers");
      Following_Count : constant Natural :=
        Contact_File_Count (User, "following");
      Statuses_Count : constant Natural :=
        Dasyure_Mental_Health.Visible_Post_Count
          (Viewer_UID      => Viewer_UID,
           Real_Count      => Local_Status_Count (User),
           Followers_Count => Followers_Count,
           Following_Count => Following_Count);
   begin
      Actor := Dasyure_JSON.Read
        (Dasyure_Actor.Actor_JSON (User, Config, Viewer_UID));
      --  Actor_JSON carries stable protocol identity metadata. Apply the
      --  synthetic join date only to this Mastodon API projection.
      Dasyure_JSON.Set_Field (Actor, "published",
         Dasyure_Mental_Health.Visible_Join_Date
           (Viewer_UID, To_String (User.Published)));
      Dasyure_JSON.Set_Field (Actor, "statuses_count", Integer (Statuses_Count));
      return Account
        (Config,
         Actor,
         Viewer_UID,
         Local_Counts_Protected => True);
   exception
      when others =>
         return "";
   end Account_From_User;

   function Account_Contact_List
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Cache  : String) return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Items : Dasyure_JSON.Value;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      Actor_Object : Dasyure_JSON.Value;
   begin
      if UID = ""
        or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return "[]";
      end if;

      Items := Dasyure_Storage.Contact_List (User, Cache);
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Items, Index);
         begin
            --  Every account on the list, whether or not its profile was
            --  ever fetched: one that was not is shown as it is and asked
            --  for, instead of being left out without a word.
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
               declare
                  Payload : constant String :=
                    Account_For_Actor
                      (Config, String'(Dasyure_JSON.Get (Item)), UID);
               begin
                  if Payload /= "" then
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append (Result, Payload);
                  end if;
               end;
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Account_Contact_List;

   --  The rows a client shows as mutes, or with Blocked as blocks.
   function Account_Muted_List
     (Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Blocked : Boolean := False) return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Items : Dasyure_JSON.Value;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      Actor_Object : Dasyure_JSON.Value;
   begin
      if UID = ""
        or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return "[]";
      end if;

      Items := (if Blocked then Dasyure_Storage.Blocked_List (User)
                else Dasyure_Storage.Muted_List (User));
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Items, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
              and then Dasyure_Storage.Get_Object
                (Config, String'(Dasyure_JSON.Get (Item)), Actor_Object)
            then
               declare
                  Payload : constant String :=
                    Account (Config, Actor_Object, UID);
               begin
                  if Payload /= "" then
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append (Result, Payload);
                  end if;
               end;
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Account_Muted_List;

   function Is_Remote_Status_Type (Kind : String) return Boolean is
   begin
      return Dasyure_Mastoapi_Classification_Helpers.Is_Remote_Status_Type
        (Kind);
   end Is_Remote_Status_Type;

   function Is_Timeline_Status_Type (Kind : String) return Boolean is
   begin
      return
        Dasyure_Mastoapi_Classification_Helpers.Is_Timeline_Status_Type
          (Kind);
   end Is_Timeline_Status_Type;

   function Is_Own_Status
     (User   : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value) return Boolean
   is
      ID    : constant String := String_Field (Object, "id");
      Actor : constant String := Actor_ID (Object);
   begin
      return Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
        and then Is_Timeline_Status_Type (String_Field (Object, "type"))
        and then ID /= ""
        and then Actor = To_String (User.Actor)
        and then Dasyure_ActivityPub_Helpers.Owns_Object_ID
          (To_String (User.Actor), ID);
   exception
      when others =>
         return False;
   end Is_Own_Status;

   function Masto_Metadata_Fields (Metadata : String) return String is
      Result : Unbounded_String := To_Unbounded_String ("[");
      Pos    : Natural := Metadata'First;
      Count  : Natural := 0;

      procedure Add_Line (Line : String) is
         Sep : constant Natural := Ada.Strings.Fixed.Index (Line, "=");
      begin
         if Sep = 0 then
            return;
         end if;

         declare
            Name : constant String :=
              Ada.Strings.Fixed.Trim
                (Line (Line'First .. Sep - 1), Line_Blanks, Line_Blanks);
            Value : constant String :=
              Ada.Strings.Fixed.Trim
                (Line (Sep + 1 .. Line'Last), Line_Blanks, Line_Blanks);
         begin
            if Name = "" or else Value = "" then
               return;
            end if;

            if Count > 0 then
               Append (Result, ",");
            end if;

            Count := Count + 1;
            Append
              (Result,
               "{""name"":"
               & JSON_String (Name)
               & ",""value"":"
               & JSON_String (Value)
               & ",""verified_at"":null}");
         end;
      end Add_Line;
   begin
      if Metadata /= "" then
         while Pos <= Metadata'Last loop
            declare
               LF : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Metadata (Pos .. Metadata'Last), "" & ASCII.LF);
            begin
               if LF = 0 then
                  Add_Line (Metadata (Pos .. Metadata'Last));
                  exit;
               else
                  Add_Line (Metadata (Pos .. LF - 1));
                  Pos := LF + 1;
               end if;
            end;
         end loop;
      end if;

      Append (Result, "]");
      return To_String (Result);
   end Masto_Metadata_Fields;

   function Credentials
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      User : Dasyure_Storage.User;
      User_JSON_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
              UID),
           "user.json");
      User_Config : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Actor : constant String := To_String (Config.Baseurl) & "/" & UID;
      Avatar : Unbounded_String;
      Header : Unbounded_String;
      Published : Unbounded_String :=
        To_Unbounded_String ("1970-01-01T00:00:00Z");
      Bio : Unbounded_String := Null_Unbounded_String;
      Name : Unbounded_String := To_Unbounded_String (UID);
      Is_Private : Boolean := False;
      CW : Unbounded_String := Null_Unbounded_String;
      Bot : Boolean := False;
      Approve : Boolean := False;
      Fields : Unbounded_String := To_Unbounded_String ("[]");
      Followers_Count : Natural := 0;
      Following_Count : Natural := 0;
      Statuses_Count  : Natural := 0;
      Tags : Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Array;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "";
      end if;

      Followers_Count := Contact_File_Count (User, "followers");
      Following_Count := Contact_File_Count (User, "following");
      Statuses_Count := Local_Status_Count (User);

      if Dasyure_FS.Exists (User_JSON_Path) then
         User_Config := Dasyure_JSON.Read (Read_File (User_JSON_Path));
         Published := To_Unbounded_String
           (String_Field
              (User_Config, "published", To_String (Published)));
         Bio := To_Unbounded_String (String_Field (User_Config, "bio"));
         Name := To_Unbounded_String
           (String_Field (User_Config, "name", UID));
         Is_Private := Boolean_Field (User_Config, "private");
         CW := To_Unbounded_String (String_Field (User_Config, "cw"));
         Bot := Boolean_Field (User_Config, "bot");
         Approve := Boolean_Field (User_Config, "approve_followers");
         Fields := To_Unbounded_String
           (Masto_Metadata_Fields (String_Field (User_Config, "metadata")));
      end if;

      Name := To_Unbounded_String
        (Dasyure_Emoji_Content.Apply_Emojis (Config, To_String (Name), Tags));
      Bio := To_Unbounded_String
        (Dasyure_Emoji_Content.Apply_Emojis (Config, To_String (Bio), Tags));

      Avatar := To_Unbounded_String (String_Field (User_Config, "avatar"));
      if Avatar = Null_Unbounded_String then
         Avatar := To_Unbounded_String
           (To_String (Config.Baseurl) & "/static/dasyure/default-icon.png");
      end if;

      Header := To_Unbounded_String (String_Field (User_Config, "header"));

      return
        "{""id"":"
        & JSON_String (GNAT.MD5.Digest (Actor))
        & ",""username"":"
        & JSON_String (UID)
        & ",""acct"":"
        & JSON_String (UID)
        & ",""display_name"":"
        & JSON_String (To_String (Name))
        & ",""created_at"":"
        & JSON_String (To_String (Published))
        & ",""last_status_at"":"
        & JSON_String (To_String (Published))
        & ",""note"":"
        & JSON_String (To_String (Bio))
        & ",""url"":"
        & JSON_String (Actor)
        & ",""uri"":"
        & JSON_String (Actor)
        & ",""locked"":"
        & (if Approve then "true" else "false")
        & ",""bot"":"
        & (if Bot then "true" else "false")
        & ",""emojis"":"
        & Mastodon_Emojis_JSON (Dasyure_JSON.Value'(Dasyure_JSON.Get (Tags)))
        & ","
        & """avatar"":"
        & JSON_String (To_String (Avatar))
        & ",""avatar_static"":"
        & JSON_String (To_String (Avatar))
        & ",""header"":"
        & JSON_String (To_String (Header))
        & ",""header_static"":"
        & JSON_String (To_String (Header))
        & ",""fields"":"
        & To_String (Fields)
        & ",""source"":{""privacy"":"
        & JSON_String ((if Is_Private then "private" else "public"))
        & ",""language"":""en"",""follow_requests_count"":"
        & Ada.Strings.Fixed.Trim
            (Natural'Image (Contact_File_Count (User, "pending")),
             Ada.Strings.Both)
        & ","
        & """sensitive"":"
        & (if To_String (CW) = "open" then "true" else "false")
        & ",""fields"":"
        & To_String (Fields)
        & ",""note"":"
        & JSON_String (To_String (Bio))
        & ",""bot"":"
        & (if Bot then "true" else "false")
        & "},""followers_count"":"
        & Number_Image (Followers_Count)
        & ",""following_count"":"
        & Number_Image (Following_Count)
        & ",""statuses_count"":"
        & Number_Image (Statuses_Count)
        & "}";
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.credentials",
            Event   => "failed",
            Reason  => "credentials-render-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1978,
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return "";
   end Credentials;

   function Relationship
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      MD5    : String) return String
   is
      Actor_Object : Dasyure_JSON.Value;
      User         : Dasyure_Storage.User;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User)
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, Lower (MD5), Actor_Object)
      then
         return "";
      end if;

      declare
         Actor : constant String := String_Field (Actor_Object, "id");
         Muted : constant Boolean := Dasyure_Storage.Is_Muted (User, Actor);
         --  Two answers now, because they are two states: muting hears
         --  and ignores, blocking refuses.  This used to report the mute
         --  list under both names, so the page could not tell them apart
         --  and neither could the owner.
         Blocked : constant Boolean :=
           Dasyure_Storage.Is_Blocked (User, Actor);
      begin
         if Actor = "" then
            return "";
         end if;

         return
           "{""id"":"
           & JSON_String (Lower (MD5))
           & ",""following"":"
           & (if Dasyure_Storage.Is_Following (User, Actor)
              then "true" else "false")
           & ",""showing_reblogs"":true,"
           & """notifying"":false,"
           & """followed_by"":"
           & (if Dasyure_Storage.Is_Follower (User, Actor)
              then "true" else "false")
           & ",""blocking"":"
           & (if Blocked then "true" else "false")
           & ",""blocked_by"":false"
           & ",""muting"":"
           & (if Muted then "true" else "false")
           & ",""muting_notifications"":false"
           & ",""muting_expires_at"":null"
           & ",""requested"":false"
           & ",""requested_by"":false"
           & ",""domain_blocking"":false"
           & ",""endorsed"":false"
           & ",""note"":""""}";
      end;
   end Relationship;

   function Report_Create
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Account_ID : constant String :=
        Post_Parameter (Request, Payload, Data, "account_id");
      Status_IDs : constant String :=
        Post_Parameters (Request, Payload, Data, "status_ids[]", ASCII.LF);
      Comment : constant String :=
        Post_Parameter (Request, Payload, Data, "comment");
      Raw_Category : constant String :=
        Post_Parameter (Request, Payload, Data, "category");
      Category : constant String :=
        (if Raw_Category = "" then "other" else Raw_Category);
      User : Dasyure_Storage.User;
      Target_Actor : Dasyure_JSON.Value;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if Account_ID = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, Lower (Account_ID), Target_Actor)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
      end if;

      declare
         Target_ID : constant String := String_Field (Target_Actor, "id");
      begin
         if Target_ID = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
         end if;

         declare
            Body_Text : Unbounded_String :=
              To_Unbounded_String
                ("Report from " & To_String (User.Actor) & ASCII.LF
                 & "Target account: " & Target_ID & ASCII.LF);
            Start : Positive := Status_IDs'First;
         begin
            while Status_IDs /= "" and then Start <= Status_IDs'Last loop
               declare
                  Stop : Natural := Start;
               begin
                  while Stop <= Status_IDs'Last
                    and then Status_IDs (Stop) /= ASCII.LF
                  loop
                     Stop := Stop + 1;
                  end loop;

                  declare
                     Masto_ID : constant String :=
                       Status_IDs (Start .. Stop - 1);
                     MD5 : constant String :=
                       Dasyure_Mastoapi_Classification_Helpers.Masto_ID_MD5
                         (Masto_ID);
                     Reported_Object : Dasyure_JSON.Value;
                  begin
                     if MD5 /= ""
                       and then
                         (Dasyure_Storage.Get_Timeline_Object_By_MD5
                            (User, MD5, Reported_Object)
                          or else Dasyure_Storage.Get_Object_By_MD5
                            (Config, MD5, Reported_Object))
                     then
                        declare
                           Reported_ID : constant String :=
                             String_Field (Reported_Object, "id");
                        begin
                           if Reported_ID /= "" then
                              Append
                                (Body_Text,
                                 "Reported status: " & Reported_ID
                                 & ASCII.LF);
                           end if;
                        end;
                     end if;
                  end;

                  exit when Stop > Status_IDs'Last;
                  Start := Stop + 1;
               end;
            end loop;

            Append (Body_Text, "Category: " & Category & ASCII.LF);

            if Comment /= "" then
               Append (Body_Text, "Comment: " & Comment & ASCII.LF);
            end if;

            declare
               Ignored : constant Boolean :=
                 Dasyure_Queue.Report_To_Admin
                   (Config, User, To_String (Body_Text));
            begin
               null;
            end;

            return Dasyure_HTTP_Response.Build
              ("application/json",
               "{""id"":"
               & JSON_String (Random_String ("report"))
               & ",""action_taken"":false"
               & ",""category"":" & JSON_String (Category)
               & ",""comment"":" & JSON_String (Comment)
               & ",""forwarded"":false"
               & ",""status_ids"":[],""rule_ids"":[]}");
         end;
      end;
   end Report_Create;

   function Account_Action_Post
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/accounts/";
      Rest : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      MD5 : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op : constant String :=
        (if Slash = 0 then "" else Rest (Slash + 1 .. Rest'Last));
      Actor_Object : Dasyure_JSON.Value;
      User : Dasyure_Storage.User;
      OK : Boolean := False;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if MD5 = ""
        or else Op = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, Lower (MD5), Actor_Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      declare
         Actor : constant String := String_Field (Actor_Object, "id");
      begin
         if Actor = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         end if;

         if Op = "follow" then
            OK := Dasyure_Queue.Follow_Actor (Config, User, Actor);
         elsif Op = "unfollow" then
            OK := Dasyure_Storage.Is_Following (User, Actor)
              and then Dasyure_Queue.Unfollow_Actor (Config, User, Actor);
         elsif Op = "mute" then
            --  Slow (doc/flags-five-levels.md): not a block, so the
            --  follows stand; a None row is left as it is.
            OK := Dasyure_Storage.Mute_Actor (User, Actor);
         elsif Op = "unmute" then
            OK := Dasyure_Storage.Unmute_Actor (User, Actor);
         elsif Op = "block" then
            --  None, and the follows ended.
            OK := Dasyure_Queue.Block_Account (Config, User, Actor);
         elsif Op = "unblock" then
            OK := Dasyure_Storage.Unblock_Actor (User, Actor);
         elsif Op = "remove_from_followers" then
            --  Mastodon's: they stop following, are told so, and may
            --  follow again.  The one addition to the client API, made
            --  for a follower whose instance closed.
            OK := Dasyure_Queue.Remove_Follower (User, Actor);
         end if;
      end;

      if OK then
         declare
            Payload : constant String :=
              Relationship (Config, Auth_UID, MD5);
         begin
            if Payload /= "" then
               return Dasyure_HTTP_Response.Build ("application/json", Payload);
            end if;
         end;
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Account_Action_Post;

   function Relationships
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String) return String
   is
      Raw : constant String :=
        (if Dasyure_HTTP_Request.Parameter (Request, "id[]") /= ""
         then Dasyure_HTTP_Request.Parameter (Request, "id[]")
         else Dasyure_HTTP_Request.Parameter (Request, "id"));
      Payload : constant String :=
        (if Raw = "" then "" else Relationship (Config, UID, Raw));
   begin
      if Payload = "" then
         return "[]";
      end if;

      return "[" & Payload & "]";
   end Relationships;

   function Masto_Lists
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Wanted : String := "") return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Items : Dasyure_JSON.Value;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;

      procedure Add_List (ID, Title : String) is
      begin
         if not First then
            Append (Result, ",");
         end if;
         First := False;
         Append
           (Result,
            "{""id"":"
            & JSON_String (ID)
            & ",""title"":"
            & JSON_String (Title)
            & ",""replies_policy"":""list"","
            & """exclusive"":false}");
      end Add_List;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "[]";
      end if;

      Items := Dasyure_Storage.Lists (User);
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Items, Index);
            ID : constant String := String_Field (Item, "id");
            Title : constant String :=
              String_Field (Item, "name", String_Field (Item, "title"));
         begin
            if ID /= ""
              and then Title /= ""
              and then (Wanted = "" or else Wanted = ID)
            then
               Add_List (ID, Title);
            end if;
         end;
      end loop;

      Append (Result, "]");

      if Wanted /= "" and then not First then
         declare
            List_Result : constant String := To_String (Result);
         begin
            return List_Result
              (List_Result'First + 1 .. List_Result'Last - 1);
         end;
      end if;

      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Masto_Lists;

   function Masto_Lists_For_Account
     (Config       : Dasyure_Server_Config.Server_Config;
      Viewer_UID   : String;
      Account_MD5  : String) return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Items : Dasyure_JSON.Value;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;

      function List_Has_Account (ID : String) return Boolean is
         Members : constant Dasyure_JSON.Value :=
           Dasyure_Storage.List_Members (User, ID);
      begin
         for Index in 1 .. Length (Members) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Members, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                 and then Lower (String'(Dasyure_JSON.Get (Item))) = Lower (Account_MD5)
               then
                  return True;
               end if;
            end;
         end loop;

         return False;
      end List_Has_Account;
   begin
      if Viewer_UID = ""
        or else Account_MD5 = ""
        or else not Dasyure_Storage.Open_User (Config, Viewer_UID, User)
      then
         return "[]";
      end if;

      Items := Dasyure_Storage.Lists (User);
      for Index in 1 .. Length (Items) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Items, Index);
            ID : constant String := String_Field (Item, "id");
            Title : constant String :=
              String_Field (Item, "name", String_Field (Item, "title"));
         begin
            if ID /= "" and then Title /= "" and then List_Has_Account (ID) then
               if not First then
                  Append (Result, ",");
               end if;
               First := False;
               Append
                 (Result,
                  "{""id"":"
                  & JSON_String (ID)
                  & ",""title"":"
                  & JSON_String (Title)
                  & ",""replies_policy"":""list"","
                  & """exclusive"":false}");
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Masto_Lists_For_Account;

   function List_Accounts
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      ID     : String) return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Members : Dasyure_JSON.Value;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      Actor_Object : Dasyure_JSON.Value;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "[]";
      end if;

      Members := Dasyure_Storage.List_Members (User, ID);
      for Index in 1 .. Length (Members) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Members, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
              and then Dasyure_Storage.Get_Object_By_MD5
                (Config, Lower (String'(Dasyure_JSON.Get (Item))), Actor_Object)
            then
               declare
                  Payload : constant String :=
                    Account (Config, Actor_Object, UID);
               begin
                  if Payload /= "" then
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append (Result, Payload);
                  end if;
               end;
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end List_Accounts;

   function Masto_List_Response (ID, Title, Replies_Policy : String) return String is
   begin
      return
        "{""id"":"
        & JSON_String (ID)
        & ",""title"":"
        & JSON_String (Title)
        & ",""replies_policy"":"
        & JSON_String
          (if Replies_Policy /= "" then Replies_Policy else "list")
        & ",""exclusive"":false}";
   end Masto_List_Response;

   function Lists_Post
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      JSON     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Title : constant String :=
        Post_Parameter (Request, Payload, JSON, "title");
      Replies_Policy : constant String :=
        Post_Parameter (Request, Payload, JSON, "replies_policy");
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if Title = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
      end if;

      declare
         ID : constant String := Dasyure_Storage.List_Create (User, Title);
      begin
         if ID = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S422,
               "{""error"":""cannot create list""}",
               "application/json");
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json",
            Masto_List_Response (ID, Title, Replies_Policy));
      end;
   end Lists_Post;

   function List_Accounts_Post
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      JSON     : Dasyure_JSON.Value;
      URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/lists/";
      Rest : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      ID : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op : constant String :=
        (if Slash = 0 then "" else Rest (Slash + 1 .. Rest'Last));
      Accounts_Bracket : constant String :=
        Post_Parameters
          (Request, Payload, JSON, "account_ids[]", ASCII.LF);
      Accounts : constant String :=
        (if Accounts_Bracket /= "" then Accounts_Bracket
         else Post_Parameters
           (Request, Payload, JSON, "account_ids", ASCII.LF));
      User : Dasyure_Storage.User;
      First : Positive := Accounts'First;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Not_Found;
      end if;

      if Op /= "accounts"
        or else ID = ""
        or else not Is_Hex_String (ID)
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return HTML_Not_Found;
      end if;

      while First <= Accounts'Last loop
         declare
            Rel_Last : constant Natural :=
              Ada.Strings.Fixed.Index
                (Accounts (First .. Accounts'Last), "" & ASCII.LF);
            Last : constant Natural :=
              (if Rel_Last = 0 then Accounts'Last else First + Rel_Last - 2);
         begin
            if Last >= First then
               declare
                  Account_ID : constant String :=
                    Ada.Strings.Fixed.Trim
                      (Accounts (First .. Last), Ada.Strings.Both);
                  Ignored : Boolean;
               begin
                  if Account_ID /= "" then
                     Ignored := Dasyure_Storage.List_Add_Member_MD5
                       (User, ID, Account_ID);
                  end if;
               end;
            end if;

            exit when Rel_Last = 0;
            First := First + Rel_Last;
         end;
      end loop;

      return Dasyure_HTTP_Response.Build ("application/json", "{}");
   end List_Accounts_Post;

   function Lists_Delete
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      JSON     : Dasyure_JSON.Value;
      URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/lists/";
      Rest : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      Last_Slash : constant Natural :=
        Ada.Strings.Fixed.Index (Rest, "/", Going => Ada.Strings.Backward);
      Last_Part : constant String :=
        (if Last_Slash = 0 then Rest else Rest (Last_Slash + 1 .. Rest'Last));
      List_ID : constant String :=
        (if Last_Slash = 0 then Last_Part
         else Rest (Rest'First .. Last_Slash - 1));
      Accounts_Bracket : constant String :=
        Post_Parameters
          (Request, Payload, JSON, "account_ids[]", ASCII.LF);
      Accounts : constant String :=
        (if Accounts_Bracket /= "" then Accounts_Bracket
         else Post_Parameters
           (Request, Payload, JSON, "account_ids", ASCII.LF));
      User : Dasyure_Storage.User;
      First : Positive := Accounts'First;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      if Last_Part = "accounts" then
         while First <= Accounts'Last loop
            declare
               Rel_Last : constant Natural :=
                 Ada.Strings.Fixed.Index
                   (Accounts (First .. Accounts'Last), "" & ASCII.LF);
               Last : constant Natural :=
                 (if Rel_Last = 0 then Accounts'Last else First + Rel_Last - 2);
            begin
               if Last >= First then
                  declare
                     Account_ID : constant String :=
                       Ada.Strings.Fixed.Trim
                         (Accounts (First .. Last), Ada.Strings.Both);
                     Ignored : Boolean;
                  begin
                     if Account_ID /= "" then
                        Ignored := Dasyure_Storage.List_Delete_Member_MD5
                          (User, List_ID, Account_ID);
                     end if;
                  end;
               end if;

               exit when Rel_Last = 0;
               First := First + Rel_Last;
            end;
         end loop;
      elsif Last_Part /= "" then
         declare
            Ignored : constant Boolean :=
              Dasyure_Storage.List_Remove (User, Last_Part);
         begin
            null;
         end;
      end if;

      return Dasyure_HTTP_Response.Build ("application/json", "");
   end Lists_Delete;

   function Status
     (Config     : Dasyure_Server_Config.Server_Config;
      Object     : Dasyure_JSON.Value;
      Viewer_UID : String := "") return String;

   --  A deleted object is kept as a Tombstone, which is how ActivityPub
   --  says "this is gone" to the rest of the network.  The client API
   --  has no such thing: to a Mastodon client the status is simply not
   --  there, and serving the Tombstone as a status left a deleted post
   --  answering 200 with an empty body and a 1970 date.
   function Is_Tombstone (Object : Dasyure_JSON.Value) return Boolean
   is (String_Field (Object, "type") = "Tombstone");

   function Masto_ID_MD5 (Value : String) return String;

   function Remote_Account_Statuses
     (Request  : Dasyure_HTTP_Request.Data;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String;
      Actor    : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
      Outbox_URL : constant String := String_Field (Actor, "outbox");
      Limit_Text : constant String := Dasyure_HTTP_Request.Parameter (Request, "limit");
      Exclude_Replies_Text : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "exclude_replies");
      Max_ID_Text : constant String := Dasyure_HTTP_Request.Parameter (Request, "max_id");
      Max_MD5 : constant String :=
        (if Max_ID_Text = "" then "" else Masto_ID_MD5 (Lower (Max_ID_Text)));
      Skip_Until_Max : Boolean := Max_MD5 /= "";
      Limit : Integer := 20;
      Count : Natural := 0;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First_Result : Boolean := True;

      procedure Set_Limit is
      begin
         if Limit_Text /= "" then
            Limit := Integer'Value (Limit_Text);
         end if;

         if Limit = 0 or else Limit > 40 then
            Limit := 20;
         end if;
      exception
         when others =>
            Limit := 20;
      end Set_Limit;

      function Extract_Post (Item : Dasyure_JSON.Value) return Dasyure_JSON.Value is
         Kind : constant String := String_Field (Item, "type");
      begin
         if Dasyure_JSON.Kind (Item) /= Dasyure_JSON.Object_Value then
            return Dasyure_JSON.Create_Null;
         end if;

         if Kind = "Create" or else Kind = "Announce" then
            declare
               Embedded : constant Dasyure_JSON.Value := Object_Field (Item, "object");
            begin
               if Dasyure_JSON.Kind (Embedded) = Dasyure_JSON.Object_Value then
                  return Embedded;
               end if;

               return Dasyure_JSON.Create_Null;
            end;
         end if;

         return Item;
      end Extract_Post;

      function Collection_Items (URL : String) return Dasyure_JSON.Value is
         Collection : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
         Status_Code : Integer;
      begin
         if URL = "" then
            return Dasyure_JSON.Create_Array;
         end if;

         Status_Code :=
           Dasyure_S2S_HTTP.ActivityPub_Request
             (Config, User, URL, Collection);
         if Status_Code < 200
           or else Status_Code > 299
           or else Dasyure_JSON.Kind (Collection) /= Dasyure_JSON.Object_Value
         then
            return Dasyure_JSON.Create_Array;
         end if;

         if Dasyure_JSON.Has_Field (Collection, "orderedItems")
           and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Collection, "orderedItems")) =
             Dasyure_JSON.Array_Value
         then
            return Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Field (Collection,
              "orderedItems")));
         elsif Dasyure_JSON.Has_Field (Collection, "items")
           and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Collection, "items")) =
             Dasyure_JSON.Array_Value
         then
            return Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Field (Collection,
              "items")));
         end if;

         declare
            First_URL : constant String := String_Field (Collection, "first");
            Page : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
         begin
            if First_URL = "" then
               return Dasyure_JSON.Create_Array;
            end if;

            Status_Code :=
              Dasyure_S2S_HTTP.ActivityPub_Request
                (Config, User, First_URL, Page);
            if Status_Code < 200
              or else Status_Code > 299
              or else Dasyure_JSON.Kind (Page) /= Dasyure_JSON.Object_Value
            then
               return Dasyure_JSON.Create_Array;
            end if;

            if Dasyure_JSON.Has_Field (Page, "orderedItems")
              and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Page, "orderedItems")) =
                Dasyure_JSON.Array_Value
            then
               return Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Field (Page,
                 "orderedItems")));
            elsif Dasyure_JSON.Has_Field (Page, "items")
              and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Page, "items"))
                = Dasyure_JSON.Array_Value
            then
               return Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Field (Page,
                 "items")));
            end if;
         end;

         return Dasyure_JSON.Create_Array;
      end Collection_Items;
   begin
      if not Is_Authenticated (Auth_UID)
        or else Outbox_URL = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return "[]";
      end if;

      Set_Limit;

      declare
         Items : constant Dasyure_JSON.Value := Collection_Items (Outbox_URL);
      begin
         for Index in 1 .. Length (Items) loop
            exit when Integer (Count) >= Limit;

            declare
               Post : constant Dasyure_JSON.Value := Extract_Post (Get (Items, Index));
               Kind : constant String := String_Field (Post, "type");
               ID   : constant String := String_Field (Post, "id");
            begin
               --  An outbox gives its own server's posts, by its people.
               if not Is_Remote_Status_Type (Kind)
                 or else ID = ""
                 or else not Dasyure_Inbound_Signature_Helpers.Same_Origin
                   (ID, String_Field (Actor, "id"))
                 or else not Dasyure_Delete_Evidence.Owner_Speaks_For (Post)
                 or else
                   (Exclude_Replies_Text = "true"
                    and then String_Field (Post, "inReplyTo") /= "")
               then
                  null;
               elsif Skip_Until_Max then
                  if Masto_ID_MD5 (Status_ID (Config, ID)) = Max_MD5 then
                     Skip_Until_Max := False;
                  end if;
               else
                  declare
                     Ignored : constant Boolean :=
                       Dasyure_Storage.Add_Object (Config, ID, Post);
                     Payload : constant String := Status (Config, Post, Auth_UID);
                  begin
                     if Payload /= "" then
                        if not First_Result then
                           Append (Result, ",");
                        end if;
                        First_Result := False;
                        Append (Result, Payload);
                        Count := Count + 1;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Remote_Account_Statuses;

   function Status_Delete
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/statuses/";
      Masto_ID : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      MD5 : constant String := Masto_ID_MD5 (Masto_ID);
      Object : Dasyure_JSON.Value;
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if Masto_ID = ""
        or else MD5 = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, MD5, Object)
        or else Is_Tombstone (Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      declare
         ID : constant String := String_Field (Object, "id");
      begin
         if not Is_Own_Status (User, Object) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         end if;

         declare
            Payload : constant String := Status (Config, Object, Auth_UID);
         begin
            if Payload = ""
              or else not Dasyure_Queue.Delete_Status
                (Config, User, Object, ID)
            then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
            end if;

            Dasyure_Delivery_Receipts.Remove
              (To_String (Config.Basedir), Auth_UID, GNAT.MD5.Digest (ID));
            return Dasyure_HTTP_Response.Build ("application/json", Payload);
         end;
      end;
   end Status_Delete;

   function Profile_Delete
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/profile/";
      Field : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if Field /= "avatar" and then Field /= "header" then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      declare
         Fields : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
      begin
         Dasyure_JSON.Set_Field (Fields, Field, "");

         if not Dasyure_Storage.Set_User_Fields (User, Fields) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         declare
            Updated_User : Dasyure_Storage.User;
         begin
            if Dasyure_Storage.Open_User (Config, Auth_UID, Updated_User)
              and then not Dasyure_Queue.Enqueue_Actor_Update
                (Config, Updated_User)
            then
               Dasyure_Log.Error_XULF
                 (Context => "mastoapi.profile",
                  Event   => "enqueue-failed",
                  Reason  => "profile-delete-actor-update-enqueue-failed",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 2779,
                  Extra   =>
                    Dasyure_Log.Field ("uid", Auth_UID)
                    & Dasyure_Log.Field ("retry", "true"));
            end if;
         end;

         return Dasyure_HTTP_Response.Build
           ("application/json", Credentials (Config, Auth_UID));
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.profile",
            Event   => "failed",
            Reason  => "profile-delete-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 2789,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Profile_Delete;

   function Follow_Requests
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      use Dasyure_JSON;
      Dir : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "user"), UID),
           "pending");
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First  : Boolean := True;
      Search_Started : Boolean := False;
   begin
      if not Dasyure_FS.Exists (Dir) then
         return "[]";
      end if;

      Dasyure_FS.Start_Search (Search, Dir, "*.json");
      Search_Started := True;
      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);
         declare
            Path : constant String := Ada.Directories.Full_Name (Ent);
            Pending : constant Dasyure_JSON.Value := Read (Read_File (Path));
            Actor_ID : constant String := String_Field (Pending, "actor");
            Actor_Object : Dasyure_JSON.Value;
         begin
            if Actor_ID /= ""
              and then Dasyure_Storage.Get_Object
                (Config, Actor_ID, Actor_Object)
            then
               declare
                  Payload : constant String :=
                    Account (Config, Actor_Object, UID);
               begin
                  if Payload /= "" then
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append (Result, Payload);
                  end if;
               end;
            end if;
         end;
      end loop;
      Dasyure_FS.End_Search (Search);

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         if Search_Started then
            Dasyure_FS.End_Search (Search);
         end if;
         return "[]";
   end Follow_Requests;

   function Follow_Request_Action_Post
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/follow_requests/";
      Rest : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      MD5 : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op : constant String :=
        (if Slash = 0 then "" else Rest (Slash + 1 .. Rest'Last));
      Actor_Object : Dasyure_JSON.Value;
      Pending : Dasyure_JSON.Value;
      User : Dasyure_Storage.User;
      OK : Boolean := False;
   begin
      if not Is_Authenticated (Auth_UID) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if MD5 = ""
        or else Op = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, Lower (MD5), Actor_Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      declare
         Actor : constant String := String_Field (Actor_Object, "id");
         Pending_Path : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (User.Basedir), "pending"),
              Lower (MD5) & ".json");
      begin
         if Actor = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         end if;

         if Op = "authorize" then
            if Dasyure_FS.Exists (Pending_Path) then
               Pending := Dasyure_JSON.Read (Read_File (Pending_Path));
               OK := Dasyure_Queue.Authorize_Follow_Request
                 (Config, User, Actor, Pending);
            end if;
         elsif Op = "reject" then
            if Dasyure_FS.Exists (Pending_Path) then
               Pending := Dasyure_JSON.Read (Read_File (Pending_Path));
               OK := Dasyure_Queue.Reject_Follow_Request
                 (User, Actor, Pending);
            end if;
         end if;
      end;

      if OK then
         declare
            Payload : constant String :=
              Relationship (Config, Auth_UID, MD5);
         begin
            if Payload /= "" then
               return Dasyure_HTTP_Response.Build ("application/json", Payload);
            end if;
         end;
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Follow_Request_Action_Post;

   function Tag_Response
     (Config : Dasyure_Server_Config.Server_Config;
      Tag    : String) return String
   is
   begin
      return
        "{""name"":"
        & JSON_String (Tag)
        & ",""url"":"
        & JSON_String
          ("https://" & To_String (Config.Host) & "?t=" & Tag)
        & ",""history"":[]}";
   end Tag_Response;

   function Tag_Action_Post
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/tags/";
      Rest : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      Tag : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op : constant String :=
        (if Slash = 0 then "" else Rest (Slash + 1 .. Rest'Last));
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if Tag = ""
        or else Op = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
      end if;

      if Op /= "follow" and then Op /= "unfollow" then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
      end if;

      declare
         Wanted : constant String := "#" & Tag;

         procedure Put_Tag (User_Config : in out Dasyure_JSON.Value) is
            Existing : constant Dasyure_JSON.Value :=
              Array_Field (User_Config, "followed_hashtags");
            Updated : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
            There  : Boolean := False;
         begin
            for Index in 1 .. Length (Existing) loop
               declare
                  Item : constant Dasyure_JSON.Value := Get (Existing, Index);
                  Value : constant String :=
                    (if Dasyure_JSON.Kind (Item)
                      = Dasyure_JSON.String_Value then String'(Dasyure_JSON.Get
                      (Item))
                     else "");
               begin
                  if Lower (Value) /= Lower (Wanted) then
                     Append (Updated, Item);
                  elsif Op = "follow" and then not There then
                     Append (Updated, Item);
                     There := True;
                  end if;
               end;
            end loop;

            if Op = "follow" and then not There then
               Append (Updated, Create (Wanted));
            end if;

            Dasyure_JSON.Set_Field
              (User_Config, "followed_hashtags", Updated);
         end Put_Tag;
      begin
         if not Dasyure_Storage.Update_User_JSON (User, Put_Tag'Access) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         return Dasyure_HTTP_Response.Build ("application/json", Tag_Response (Config, Tag));
      end;
   end Tag_Action_Post;

   function Announcements
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      use Dasyure_JSON;
      Path : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "announcement.txt");
      User_JSON_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "user"), UID),
           "user.json");
      Text : Unbounded_String;
      User_Config : Dasyure_JSON.Value;
      Last_Announcement : Long_Long_Integer := 0;
      Timestamp : Long_Long_Integer;
      Timestamp_Text : Unbounded_String;
      ID_Text : Unbounded_String;
      Published_At : Unbounded_String;
   begin
      if not Dasyure_FS.Exists (Path) then
         return "[]";
      end if;

      Text := To_Unbounded_String (Read_Raw_File (Path));
      if Length (Text) = 0 or else Length (Text) > 2048 then
         return "[]";
      end if;

      User_Config := Read (Read_File (User_JSON_Path));
      Last_Announcement :=
        Long_Long_Integer
          (Number_Field (User_Config, "last_announcement", 0));
      Timestamp := Unix_Seconds_Of (Dasyure_FS.Modification_Time (Path));
      Timestamp_Text := To_Unbounded_String (Integer_Image (Timestamp));

      if Timestamp <= Last_Announcement then
         return "[]";
      end if;

      if Length (Timestamp_Text) > 2 then
         ID_Text := To_Unbounded_String
           (Slice (Timestamp_Text, 1, 2));
      else
         ID_Text := Timestamp_Text;
      end if;

      Published_At := To_Unbounded_String
        (if Last_Announcement = 0
         then ISO_UTC (Ada.Calendar.Clock)
         else ISO_UTC_From_Unix (Last_Announcement));

      return
        "[{""id"":"
        & JSON_String (To_String (ID_Text))
        & ",""content"":"
        & JSON_String ("<p>" & To_String (Text) & "</p>")
        & ",""starts_at"":null,""ends_at"":null,""all_day"":true,"
        & """published_at"":"
        & JSON_String (To_String (Published_At))
        & ",""updated_at"":"
        & JSON_String (To_String (Published_At))
        & ",""read"":false,"
        & """mentions"":[],""statuses"":[],""tags"":[],""emojis"":[],"
        & """reactions"":[]}]";
   exception
      when others =>
         return "[]";
   end Announcements;

   function Masto_Status_Source
     (Config    : Dasyure_Server_Config.Server_Config;
      Status_ID : String;
      Object    : Dasyure_JSON.Value) return String
   is
      pragma Unreferenced (Config);
   begin
      return
        "{""id"":"
        & JSON_String (Status_ID)
        & ",""text"":"
        & JSON_String (String_Field (Object, "sourceContent"))
        & ",""spoiler_text"":"
        & JSON_String (String_Field (Object, "summary"))
        & "}";
   end Masto_Status_Source;

   function In_Reply_ID (Object : Dasyure_JSON.Value) return String is
      use Dasyure_JSON;
   begin
      if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value and then Dasyure_JSON.Has_Field
        (Object, "inReplyTo")
      then
         declare
            Value : constant Dasyure_JSON.Value := Dasyure_JSON.Field (Object, "inReplyTo");
         begin
            if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
               return String'(Dasyure_JSON.Get (Value));
            elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Object_Value then
               return String_Field (Value, "id");
            end if;
         end;
      end if;

      return "";
   end In_Reply_ID;

   --  Whether Viewer_UID, "" for nobody, is shown Object: a public or
   --  unlisted post to anybody; otherwise to its author, to those it is
   --  addressed to and, when it is addressed to the followers, to them.
   function May_Read
     (Config     : Dasyure_Server_Config.Server_Config;
      Viewer_UID : String;
      Object     : Dasyure_JSON.Value) return Boolean
   is
      Scope : constant String := Visibility (Object);
      Owner : constant String := Actor_ID (Object);
      Viewer : Dasyure_Storage.User;

      function Addressed (To_Whom : String) return Boolean is
      begin
         for Name of Addressing loop
            declare
               Field : constant String := To_String (Name);
            begin
               if Dasyure_JSON.Has_Field (Object, Field)
                 and then Value_Contains
                   (Dasyure_JSON.Field (Object, Field), To_Whom)
               then
                  return True;
               end if;
            end;
         end loop;
         return False;
      end Addressed;

      --  What reached the viewer's own timeline was sent to them, and a
      --  post is chosen for the gallery only by who may read it: that
      --  stays when they no longer follow its author.
      function Received return Boolean is
         ID        : constant String := String_Field (Object, "id");
         Delivered : Dasyure_JSON.Value;
      begin
         return Dasyure_Storage.Get_Timeline_Object_By_MD5
             (Viewer, GNAT.MD5.Digest (ID), Delivered)
           or else Dasyure_Gallery.Contains (Config, Viewer_UID, ID);
      end Received;
   begin
      if Scope = "public" or else Scope = "unlisted" then
         return True;
      end if;
      if Viewer_UID = ""
        or else not Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer)
      then
         return False;
      end if;

      declare
         Me : constant String := To_String (Viewer.Actor);
      begin
         if Owner = Me or else Addressed (Me) then
            return True;
         elsif Owner = "" or else not Addressed (Owner & "/followers") then
            return Received;
         end if;

         declare
            Author_UID : constant String :=
              Local_UID_From_Actor (Config, Owner);
            Author : Dasyure_Storage.User;
            Follow : Dasyure_JSON.Value;
         begin
            --  A local author's own list says who follows them; for a
            --  remote one, the Accept their server answered with.
            if Author_UID /= ""
              and then Dasyure_Storage.Open_User (Config, Author_UID, Author)
            then
               return Dasyure_Storage.Is_Follower (Author, Me);
            end if;
            return
              (Dasyure_Storage.Get_Following (Viewer, Owner, Follow)
               and then String_Field (Follow, "type") = "Accept")
              or else Received;
         end;
      end;
   end May_Read;

   function Status_Context
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Object : Dasyure_JSON.Value) return String
   is
      use Dasyure_JSON;
      Ancestors : String_Vectors.Vector;
      Descendants : String_Vectors.Vector;
      --  Two posts can say that they answer each other: a post met before
      --  ends the climb, and is not gone down from again.
      Seen : String_Sets.Set;
      Viewer : Dasyure_Storage.User;
      Viewer_Ready : constant Boolean :=
        UID /= "" and then Dasyure_Storage.Open_User (Config, UID, Viewer);

      --  Whom the viewer blocked is left out of the thread, for this
      --  viewer only; the replies to them stay.
      function Shown (Item : Dasyure_JSON.Value) return String is
        (if not May_Read (Config, UID, Item)
           or else
             (Viewer_Ready
              and then Dasyure_Storage.Is_Blocked (Viewer, Actor_ID (Item)))
         then ""
         else Status (Config, Item, UID));

      procedure Add_Descendants (Parent : Dasyure_JSON.Value) is
         Parent_ID : constant String := String_Field (Parent, "id");
         Children : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Object_Children (Config, Parent_ID);
      begin
         if Dasyure_JSON.Kind (Children) = Dasyure_JSON.Array_Value then
            declare
               Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Children);
            begin
               for Index in 1 .. Length (Arr) loop
                  declare
                     Child_ID : constant String :=
                       (if Dasyure_JSON.Kind (Get (Arr, Index)) = Dasyure_JSON.String_Value
                        then String'(Dasyure_JSON.Get (Get (Arr, Index)))
                        else String_Field (Get (Arr, Index), "id"));
                     Child : Dasyure_JSON.Value;
                  begin
                     if Child_ID /= ""
                       and then not Seen.Contains (Child_ID)
                       and then Dasyure_Storage.Get_Object
                         (Config, Child_ID, Child)
                     then
                        Seen.Include (Child_ID);
                        declare
                           Payload : constant String := Shown (Child);
                        begin
                           if Payload /= "" then
                              Descendants.Append
                                (To_Unbounded_String (Payload));
                           end if;
                        end;
                        Add_Descendants (Child);
                     end if;
                  end;
               end loop;
            end;
         end if;
      end Add_Descendants;

      function Join (Items : String_Vectors.Vector) return String is
         Result : Unbounded_String := To_Unbounded_String ("[");
         First  : Boolean := True;
      begin
         if not Items.Is_Empty then
            for Cursor in Items.First_Index .. Items.Last_Index loop
               if not First then
                  Append (Result, ",");
               end if;
               First := False;
               Append (Result, To_String (Items.Element (Cursor)));
            end loop;
         end if;

         Append (Result, "]");
         return To_String (Result);
      end Join;

      Parent_ID : Unbounded_String := To_Unbounded_String (In_Reply_ID (Object));
   begin
      --  What this server lacks of the thread is read for the next time
      --  it is opened (FEP-f228).
      if Viewer_Ready then
         Dasyure_Thread_Backfill.Ask (Config, Viewer, Object);
      end if;

      Seen.Include (String_Field (Object, "id"));
      while Parent_ID /= Null_Unbounded_String
        and then not Seen.Contains (To_String (Parent_ID))
      loop
         Seen.Include (To_String (Parent_ID));
         declare
            Parent : Dasyure_JSON.Value;
         begin
            exit when not Dasyure_Storage.Get_Object
              (Config, To_String (Parent_ID), Parent);

            declare
               Payload : constant String := Shown (Parent);
            begin
               if Payload /= "" then
                  Ancestors.Prepend (To_Unbounded_String (Payload));
               end if;
            end;

            Parent_ID := To_Unbounded_String (In_Reply_ID (Parent));
         end;
      end loop;

      Add_Descendants (Object);

      return
        "{""ancestors"":"
        & Join (Ancestors)
        & ",""descendants"":"
        & Join (Descendants)
        & "}";
   exception
      when others =>
         return "{""ancestors"":[],""descendants"":[]}";
   end Status_Context;

   function Status_Actors
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Suffix : String;
      Viewer_UID : String) return String
   is
      ID : constant String := String_Field (Object, "id");
      MD5 : constant String := GNAT.MD5.Digest (ID);
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (Config.Basedir), "object"),
           MD5 & Suffix);
      Lines : constant String_Vectors.Vector := Read_Trimmed_Lines (Path);
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
   begin
      if Lines.Is_Empty then
         return "[]";
      end if;

      for Cursor in Lines.First_Index .. Lines.Last_Index loop
         declare
            Actor_ID : constant String := To_String (Lines.Element (Cursor));
            Actor_Object : Dasyure_JSON.Value;
         begin
            if Dasyure_Storage.Get_Object
                (Config, Actor_ID, Actor_Object)
            then
               declare
                  Payload : constant String :=
                    Account (Config, Actor_Object, Viewer_UID);
               begin
                  if Payload /= "" then
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append (Result, Payload);
                  end if;
               end;
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Status_Actors;

   function Markers_Path
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
   begin
      return Ada.Directories.Compose
        (Ada.Directories.Compose
           (Ada.Directories.Compose (To_String (Config.Basedir), "user"), UID),
         "markers.json");
   end Markers_Path;

   function Marker_Entry (Last_Read_ID : String) return Dasyure_JSON.Value is
      use Dasyure_JSON;
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      Dasyure_JSON.Set_Field (Result, "last_read_id", Last_Read_ID);
      Dasyure_JSON.Set_Field (Result, "version", Integer'(0));
      Dasyure_JSON.Set_Field (Result, "updated_at", Integer_Image (Unix_Seconds) & ".000000");
      return Result;
   end Marker_Entry;

   function Markers_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String) return String
   is
      use Dasyure_JSON;
      Stored   : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Result   : Dasyure_JSON.Value := Create_Object;
      Path     : constant String := Markers_Path (Config, UID);
      Index    : Positive := 1;
   begin
      if Dasyure_HTTP_Request.Parameter (Request, "timeline[]") = "" then
         return "{}";
      end if;

      if Dasyure_FS.Exists (Path) then
         Stored := Read (Read_File (Path));
      end if;

      loop
         declare
            Timeline : constant String :=
              Dasyure_HTTP_Request.Parameter (Request, "timeline[]", Index);
         begin
            exit when Timeline = "";

            if Dasyure_JSON.Kind (Stored) = Dasyure_JSON.Object_Value
              and then Dasyure_JSON.Has_Field (Stored, Timeline)
              and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Stored, Timeline)) =
                Dasyure_JSON.Object_Value
            then
               declare
                  Marker : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Stored, Timeline);
               begin
                  Dasyure_JSON.Set_Field (Result, Timeline, Marker);
               end;
            end if;

            Index := Index + 1;
         end;
      end loop;

      return Write (Result);
   exception
      when others =>
         return "{}";
   end Markers_Get;

   function Nested_Post_Parameter
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value;
      Parent  : String;
      Child   : String) return String
   is
      Flat : constant String :=
        Post_Parameter (Request, Payload, JSON, Parent & "[" & Child & "]");
      Obj  : constant Dasyure_JSON.Value := Object_Field (JSON, Parent);
   begin
      if Flat /= "" then
         return Flat;
      end if;

      return String_Field (Obj, Child);
   end Nested_Post_Parameter;

   function Markers_Set
     (Config        : Dasyure_Server_Config.Server_Config;
      UID           : String;
      Home_Marker   : String;
      Notify_Marker : String) return String
   is
      use Dasyure_JSON;
      Path    : constant String := Markers_Path (Config, UID);
      Stored  : Dasyure_JSON.Value := Create_Object;
      Written : Dasyure_JSON.Value := Create_Object;
   begin
      if Dasyure_FS.Exists (Path) then
         declare
            Existing : constant Dasyure_JSON.Value := Read (Read_File (Path));
         begin
            if Dasyure_JSON.Kind (Existing) = Dasyure_JSON.Object_Value then
               Stored := Existing;
            end if;
         end;
      end if;

      if Home_Marker /= "" then
         declare
            Marker : constant Dasyure_JSON.Value := Marker_Entry (Home_Marker);
         begin
            Dasyure_JSON.Set_Field (Stored, "home", Marker);
            Dasyure_JSON.Set_Field (Written, "home", Marker);
         end;
      end if;

      if Notify_Marker /= "" then
         declare
            Marker : constant Dasyure_JSON.Value := Marker_Entry (Notify_Marker);
         begin
            Dasyure_JSON.Set_Field (Stored, "notifications", Marker);
            Dasyure_JSON.Set_Field (Written, "notifications", Marker);
         end;
      end if;

      if Home_Marker /= "" or else Notify_Marker /= "" then
         if not Write_File (Path, Write (Stored) & ASCII.LF) then
            return "{}";
         end if;
      end if;

      return Write (Written);
   exception
      when others =>
         return "{}";
   end Markers_Set;

   function Status_By_Path
     (URI     : String;
      Config  : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Rest : constant String := Path (Path'First + 17 .. Path'Last);
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      Status_ID_Text : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op : constant String :=
        (if Slash = 0 then "" else Rest (Slash + 1 .. Rest'Last));
      MD5 : constant String := Masto_ID_MD5 (Status_ID_Text);
      Object : Dasyure_JSON.Value;
      User : Dasyure_Storage.User;
      Signed_In : constant Boolean := Is_Authenticated (Auth_UID);
      --  What nobody signed in may ask of a public post.
      Public_Read : constant Boolean :=
        Op = "" or else Op = "context" or else Op = "reblogged_by"
        or else Op = "favourited_by";
   begin
      if (not Signed_In and then not Public_Read)
        or else
          (Signed_In
           and then not Dasyure_Storage.Open_User (Config, Auth_UID, User))
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
      end if;

      --  Where the copies of one's own post went: the receipts are in the
      --  author's folder, so nobody else's are ever read.  The web UI
      --  asks; no client does.
      if Op = "deliveries" then
         declare
            Found  : Boolean;
            Counts : constant Dasyure_Delivery_Receipts.State_Counts :=
              Dasyure_Delivery_Receipts.Count
                (To_String (Config.Basedir), Auth_UID, MD5, Found);
         begin
            if not Found then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
            end if;
            return Dasyure_HTTP_Response.Build
              ("application/json",
               Dasyure_Delivery_Receipts.Deliveries_JSON (Counts));
         end;
      end if;

      --  Canonical data wins for point reads and editing.  A pre-v2 remote
      --  cache remains a compatibility source only when no canonical object
      --  is available.
      if not Dasyure_Storage.Get_Object_By_MD5 (Config, MD5, Object)
        and then
          (not Signed_In
           or else not Dasyure_Storage.Get_Timeline_Object_By_MD5
             (User, MD5, Object))
      then
         Dasyure_Log.Warn_XULF
           (Context => "mastoapi.status",
            Event   => "lookup-miss",
            Reason  => "status-not-in-user-or-shared-cache",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 3912,
            Site    => "xulf-bd5ae8ef-87ad-4d0c-b50e-94ab1c29e0d8",
            Extra   =>
              Dasyure_Log.Field ("action", "resolve-status")
              & Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field ("masto-id", Status_ID_Text)
              & Dasyure_Log.Field ("md5", MD5)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,uid,masto-id,md5,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      --  This is the path GET /api/v1/statuses/<id> actually takes.
      --  Two other subprograms in this file open with the same prefix
      --  and serve other things; the check went on those first and the
      --  deleted post kept answering 200 here.
      --  Hidden and missing answer alike.
      if Is_Tombstone (Object)
        or else not May_Read (Config, Auth_UID, Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if Op = "" then
         declare
            Payload : constant String := Status (Config, Object, Auth_UID);
         begin
            if Payload /= "" then
               return Dasyure_HTTP_Response.Build ("application/json", Payload);
            end if;
         end;
      elsif Op = "source" then
         if not Is_Own_Status (User, Object) then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         end if;
         return Dasyure_HTTP_Response.Build
           ("application/json",
            Masto_Status_Source (Config, Status_ID_Text, Object));
      elsif Op = "context" then
         return Dasyure_HTTP_Response.Build
           ("application/json", Status_Context (Config, Auth_UID, Object));
      elsif Op = "reblogged_by" then
         return Dasyure_HTTP_Response.Build
           ("application/json",
            Status_Actors (Config, Object, "_a.idx", Auth_UID));
      elsif Op = "favourited_by" then
         return Dasyure_HTTP_Response.Build
           ("application/json",
            Status_Actors (Config, Object, "_l.idx", Auth_UID));
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Status_By_Path;

   function Status_Action_Post
     (URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Rest : constant String := Path (Path'First + 17 .. Path'Last);
      First_Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      Status_ID_Text : constant String :=
        (if First_Slash = 0 then Rest else Rest (Rest'First .. First_Slash - 1));
      After_ID : constant String :=
        (if First_Slash = 0 then "" else Rest (First_Slash + 1 .. Rest'Last));
      Second_Slash : constant Natural := Ada.Strings.Fixed.Index (After_ID, "/");
      Op : constant String :=
        (if Second_Slash = 0 then After_ID
         else After_ID (After_ID'First .. Second_Slash - 1));
      Emoji : constant String :=
        (if Second_Slash = 0 then ""
         else After_ID (Second_Slash + 1 .. After_ID'Last));
      MD5 : constant String := Masto_ID_MD5 (Status_ID_Text);
      Object : Dasyure_JSON.Value;
      User : Dasyure_Storage.User;
      ID : Unbounded_String;
      OK : Boolean := False;
      Out_Object : Dasyure_JSON.Value;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      if Dasyure_Storage.Get_Timeline_Object_By_MD5 (User, MD5, Object) then
         null;
      elsif not Dasyure_Storage.Get_Object_By_MD5 (Config, MD5, Object) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      ID := To_Unbounded_String (String_Field (Object, "id"));
      if ID = Null_Unbounded_String
        or else not May_Read (Config, Auth_UID, Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if Op = "favourite" then
         OK := Dasyure_Queue.Like_Object (Config, User, To_String (ID));
      elsif Op = "unfavourite" then
         OK := Dasyure_Queue.Unlike_Object (Config, User, To_String (ID));
      elsif Op = "dislike" then
         OK := Dasyure_Queue.Dislike_Object (Config, User, To_String (ID));
      elsif Op = "undislike" then
         OK := Dasyure_Queue.Undislike_Object
           (Config, User, To_String (ID));
      elsif Op = "react" and then Emoji /= "" then
         OK := Dasyure_Queue.Emoji_React_Object
           (Config, User, To_String (ID), Emoji);
         if OK
           and then Dasyure_Storage.Get_Object
             (Config,
              To_String (User.Actor)
              & "/e/"
              & GNAT.MD5.Digest (To_String (ID)),
              Out_Object)
         then
            declare
               Payload : constant String :=
                 Status (Config, Out_Object, Auth_UID);
            begin
               if Payload /= "" then
                  return Dasyure_HTTP_Response.Build ("application/json", Payload);
               end if;
            end;
         end if;
         OK := False;
      elsif Op = "unreact" and then Emoji /= "" then
         OK := Dasyure_Queue.Emoji_Unreact_Object
           (Config, User, To_String (ID), Emoji);
      elsif Op = "reblog" then
         OK := Dasyure_Queue.Boost_Object (Config, User, To_String (ID));
      elsif Op = "unreblog" then
         OK := Dasyure_Queue.Unboost_Object (Config, User, To_String (ID));
      elsif Op = "quotes" then
         --  quotes/<id of the quote>/revoke, answered with the quote.
         declare
            Slash : constant Natural :=
              Ada.Strings.Fixed.Index (Emoji, "/revoke");
            Known : Boolean := False;
         begin
            if Slash > Emoji'First
              and then Slash + 6 = Emoji'Last
              and then Dasyure_Storage.Get_Object_By_MD5
                (Config, Masto_ID_MD5 (Emoji (Emoji'First .. Slash - 1)),
                 Out_Object)
              and then May_Read (Config, Auth_UID, Out_Object)
              and then Dasyure_Quotes.Quoted_ID (Out_Object) = To_String (ID)
            then
               OK := Dasyure_Quote_Consent.Withdraw
                 (Config, User, String_Field (Out_Object, "id"), Known);
            end if;
            if OK and then not Known then
               OK := False;
            elsif OK then
               return Dasyure_HTTP_Response.Build
                 ("application/json", Status (Config, Out_Object, Auth_UID));
            end if;
         end;
      elsif Op = "bookmark" then
         if not Dasyure_Storage.Bookmark_Object
           (Config, User, To_String (ID))
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
         end if;
         OK := True;
      elsif Op = "unbookmark" then
         OK := Dasyure_Storage.Unbookmark_Object (User, To_String (ID));
      elsif Op = "pin" then
         if not Dasyure_Storage.Pin_Object
           (Config, User, To_String (ID))
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
         end if;
         declare
            Ignored : constant Boolean :=
              Dasyure_Queue.Pin_Featured (Config, User, To_String (ID));
         begin
            null;
         end;
         OK := True;
      elsif Op = "unpin" then
         OK := Dasyure_Storage.Unpin_Object (User, To_String (ID));
         if OK then
            declare
               Ignored : constant Boolean :=
                 Dasyure_Queue.Unpin_Featured (Config, User, To_String (ID));
            begin
               null;
            end;
         end if;
      end if;

      --  A vote on a post is also an opinion about where the post came
      --  from.  Only local readers count, and only about remote hosts:
      --  what this instance thinks of itself is not reputation.
      --
      --  Recording it must never fail the action the reader asked for.
      --  They pressed a button and the button did its job; an opinion
      --  we failed to file is our problem, so it is logged and the
      --  answer is unchanged.
      if OK
        and then Op in "favourite" | "unfavourite" | "dislike" | "undislike"
      then
         declare
            Host : constant String :=
              Dasyure_URL_Helpers.Hostname_From_URL (To_String (ID));
         begin
            if Host /= "" and then Host /= To_String (Config.Host) then
               if not Dasyure_Instance_Reputation.Vote
                 (Base => To_String (Config.Basedir),
                  Host => Host,
                  UID  => Auth_UID,
                  Kind =>
                    (if Op in "dislike" | "undislike"
                     then Dasyure_Instance_Reputation.Disliked
                     else Dasyure_Instance_Reputation.Liked),
                  Undo => Op in "unfavourite" | "undislike")
               then
                  Dasyure_Log.Error_XULF
                    (Context => "instance.reputation",
                     Event   => "vote-not-recorded",
                     Reason  => "storage-write-failed",
                     File    => "src/http/dasyure_mastoapi.adb",
                     Line    => 4063,
                     Site    => "xulf-3f1c9a77-0c2e-4d3b-9d21-6b0f4a5c8e13",
                     Extra   =>
                       Dasyure_Log.Field ("action", Op)
                       & Dasyure_Log.Field ("host", Host)
                       & Dasyure_Log.Field ("uid", Auth_UID)
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields => "action,host,uid,retry");
               end if;
            end if;
         end;
      end if;

      if OK then
         declare
            Payload : constant String := Status (Config, Object, Auth_UID);
         begin
            if Payload /= "" then
               return Dasyure_HTTP_Response.Build ("application/json", Payload);
            end if;
         end;
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Status_Action_Post;

   function Index_Count
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Suffix : String) return Natural;
   function Index_Contains
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Suffix : String;
      Actor  : String) return Boolean;

   --  A post written in a language the "only" list does not take is
   --  left out: its own language, or a boosted post's.  "de" takes
   --  de-AT too, "de_AT" only de-AT.  A post that names no language
   --  stays, and so does one the reader wrote,
   --  boosted, or is named in, or a direct one.
   function Language_Excluded
     (Item     : Dasyure_JSON.Value;
      Only, Me : String) return Boolean
   is
      use Dasyure_JSON;
      Boosted : constant Boolean :=
        String_Field (Object_Field (Item, "reblog"), "id") /= "";
      Shown   : constant Dasyure_JSON.Value :=
        (if Boosted then Object_Field (Item, "reblog") else Item);

      function Normal (Code : String) return String is
         Result : String := Lower (Code);
      begin
         for C of Result loop
            if C = '_' then
               C := '-';
            end if;
         end loop;
         return Result;
      end Normal;

      Lang    : constant String := Normal (String_Field (Shown, "language"));
      Dash    : constant Natural := Ada.Strings.Fixed.Index (Lang, "-");
      Primary : constant String :=
        (if Dash = 0 then Lang else Lang (Lang'First .. Dash - 1));

      --  The language is in this list.
      function Listed (List : String) return Boolean is
         First : Positive := List'First;
      begin
         for Index in List'Range loop
            if List (Index) in ' ' | ',' | ';' | ASCII.HT
              or else Index = List'Last
            then
               declare
                  Last : constant Natural :=
                    (if List (Index) in ' ' | ',' | ';' | ASCII.HT
                     then Index - 1 else Index);
                  Code : constant String := List (First .. Last);
               begin
                  if Code /= ""
                    and then (Code = Lang
                              or else (Ada.Strings.Fixed.Index (Code, "-") = 0
                                       and then Code = Primary))
                  then
                     return True;
                  end if;
               end;
               First := Index + 1;
            end if;
         end loop;
         return False;
      end Listed;

      Only_List : constant String := Normal (Only);
      Mentions : constant Dasyure_JSON.Value := Field (Shown, "mentions");
   begin
      if Lang = ""
        or else String_Field (Object_Field (Item, "account"), "uri") = Me
        or else String_Field (Object_Field (Shown, "account"), "uri") = Me
        or else String_Field (Shown, "visibility") = "direct"
      then
         return False;
      end if;
      if Kind (Mentions) = Array_Value then
         for Index in 1 .. Length (Mentions) loop
            if String_Field (Get (Mentions, Index), "url") = Me then
               return False;
            end if;
         end loop;
      end if;
      return Ada.Strings.Fixed.Trim (Only_List, Ada.Strings.Both) /= ""
        and then not Listed (Only_List);
   end Language_Excluded;

   function Materialized_Timeline_Response
     (Request              : Dasyure_HTTP_Request.Data;
      Config               : Dasyure_Server_Config.Server_Config;
      UID                  : String;
      Timeline             : Dasyure_Local_Delivery.Timeline_Kind;
      Endpoint             : String;
      Filter_Notifications : Boolean := False;
      List_ID              : String := "";
      Viewer_UID           : String := "";
      Home_Filtering       : Boolean := False;
      Reader_UID           : String := "") return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      package Home_Filter renames Dasyure_Home_Filter_Helpers;

      function Flag (Name : String) return Boolean is
        (Home_Filtering
         and then Lower (Dasyure_HTTP_Request.Parameter (Request, Name))
           in "true" | "1");

      --  Mastodon 5's Home filters (doc/block-rules.md).
      Filters : constant Home_Filter.Home_Filters :=
        (Exclude_Direct  => Flag ("exclude_direct"),
         Exclude_Reblogs => Flag ("exclude_reblogs"),
         Exclude_Quotes  => Flag ("exclude_quotes"),
         Exclude_Replies => Flag ("exclude_replies"));

      --  A quote always has its state (With_Quote), shown or not.
      function Quoted (Item : Dasyure_JSON.Value) return Boolean is
        (String_Field (Object_Field (Item, "quote"), "state") /= "");

      function Kind_Of (Item : Dasyure_JSON.Value) return Home_Filter.Post_Kind is
         Reply_Account : constant String :=
           String_Field (Item, "in_reply_to_account_id");
      begin
         return
           (Direct           => String_Field (Item, "visibility") = "direct",
            --  Object_Field gives an empty object for a field that is
            --  missing or null: a boost or a quote has one with an id.
            Reblog           =>
              String_Field (Object_Field (Item, "reblog"), "id") /= "",
            Quote            => Quoted (Item),
            --  A parent not stored here leaves the account unknown:
            --  taken as a reply to somebody else.
            Reply_To_Another =>
              String_Field (Item, "in_reply_to_id") /= ""
              and then (Reply_Account = ""
                        or else Reply_Account
                          /= String_Field (Object_Field (Item, "account"), "id")));
      end Kind_Of;
      --  Whose likes, boosts, hates and gallery the posts are shown with.
      --  The posts of an account are read by others too, and by nobody
      --  known: there it is whoever asks (Reader_UID), never the account.
      State_UID     : constant String :=
        (if Timeline = Dasyure_Local_Delivery.Authored_Timeline
         then Reader_UID
         elsif Viewer_UID /= "" then Viewer_UID
         else UID);
      --  Entries are viewer-neutral; favourited/reblogged come from the
      --  membership arrays and the viewer's handle at read time.
      Viewer_Handle : constant String :=
        (if State_UID = "" then ""
         else "@" & State_UID & "@" & To_String (Config.Host));
      --  The actor of State_UID, "" for nobody.
      State_Actor   : Unbounded_String;
      User          : Dasyure_Storage.User;
      Target        : Dasyure_Local_Delivery.Delivery_Target;
      Cursor        : Dasyure_Local_Delivery.Timeline_Cursor;
      Next_Cursor   : Dasyure_Local_Delivery.Timeline_Cursor;
      Cursor_State  : Dasyure_Local_Delivery.Cursor_Status;
      Window_State  : Dasyure_Local_Delivery.Window_Status;
      Items         : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Visible_Items : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Has_More      : Boolean := False;
      ETag          : Unbounded_String := Null_Unbounded_String;
      Generation    : Natural := 0;
      Limit         : Positive := 20;
      Secret        : Unbounded_String := Null_Unbounded_String;
      Wire_Cursor   : constant String := Dasyure_HTTP_Request.Parameter (Request, "cursor");
      Next_Wire     : Unbounded_String := Null_Unbounded_String;
      Result        : Dasyure_HTTP_Response.Data;
      Include_Types : String_Vectors.Vector;
      Exclude_Types : String_Vectors.Vector;
      Members       : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Viewer        : Dasyure_Storage.User;
      Viewer_Ready  : Boolean := False;
      --  The reader's "Show only posts written in these languages", for
      --  Home and the federated timeline; "" for the others, and for all.
      Only          : Unbounded_String;
      Reader_Actor  : Unbounded_String;

      --  The federated timeline is one for everybody and nothing is left
      --  out of it: a post by whom the viewer blocked, as author or
      --  booster, carries a warn filter for this viewer, read from the
      --  view the worker keeps (doc/block-rules.md).
      procedure Mark_Blocked (Item : in out Dasyure_JSON.Value) is
         Filter  : Dasyure_JSON.Value := Create_Object;
         Result  : Dasyure_JSON.Value := Create_Object;
         Context : Dasyure_JSON.Value := Create_Array;
         List    : Dasyure_JSON.Value := Create_Array;
      begin
         if not Viewer_Ready
           or else not Dasyure_Federated_View.Marked
             (Config, Viewer_UID, Item)
         then
            return;
         end if;
         Append (Context, Create ("public"));
         Set_Field (Filter, "id", "blocked-account");
         Set_Field (Filter, "title", "Blocked account");
         Set_Field (Filter, "context", Context);
         Set_Field (Filter, "expires_at", Create_Null);
         Set_Field (Filter, "filter_action", "warn");
         Set_Field (Filter, "keywords", Create_Array);
         Set_Field (Filter, "statuses", Create_Array);
         Set_Field (Result, "filter", Filter);
         Set_Field (Result, "keyword_matches", Create_Null);
         Set_Field (Result, "status_matches", Create_Null);
         Append (List, Result);
         Set_Field (Item, "filtered", List);
      end Mark_Blocked;

      --  A copy is a picture of the post taken when it came: a post shown
      --  inside a boost -- somebody's, or the viewer's own -- is never
      --  touched by the likes and boosts that follow, so the viewer's own
      --  like vanished on reading Home again.  The viewer's like and boost
      --  and the counts are read here from the object's indexes, as the
      --  single status does; a count already higher in the copy stays.
      --  What the indexes changed, page by page: it goes into the entity
      --  tag, which reads only the copies' names -- a browser sends the
      --  tag back and a 304 would bring the old like state again.
      Applied : Unbounded_String;

      procedure Overlay_Indexes (Item : in out Dasyure_JSON.Value) is
         Actor : constant String := To_String (State_Actor);

         procedure One (Status : in out Dasyure_JSON.Value) is
            URI : constant String := String_Field (Status, "uri");
         begin
            if URI = "" then
               return;
            end if;
            declare
               Likes : constant Natural := Index_Count (Config, URI, "_l.idx");
               Boosts : constant Natural := Index_Count (Config, URI, "_a.idx");
            begin
               if Likes > Number_Field (Status, "favourites_count") then
                  Set_Field (Status, "favourites_count", Integer (Likes));
               end if;
               if Boosts > Number_Field (Status, "reblogs_count") then
                  Set_Field (Status, "reblogs_count", Integer (Boosts));
               end if;
            end;
            if Actor /= "" then
               if Index_Contains (Config, URI, "_l.idx", Actor) then
                  Set_Field (Status, "favourited", True);
               end if;
               if Index_Contains (Config, URI, "_a.idx", Actor) then
                  Set_Field (Status, "reblogged", True);
               end if;
            end if;
            Set_In_Gallery (Config, State_UID, URI, Status);
            Append
              (Applied,
               URI & Integer'Image (Number_Field (Status, "favourites_count"))
               & Integer'Image (Number_Field (Status, "reblogs_count"))
               & (if Boolean_Field (Status, "favourited") then "F" else "f")
               & (if Boolean_Field (Status, "reblogged") then "R" else "r")
               & (if Boolean_Field (Status, "disliked") then "D" else "d")
               & (if Boolean_Field (Status, "in_gallery") then "G" else "g")
               & ASCII.LF);
         end One;
      begin
         if Kind (Item) /= Object_Value then
            return;
         end if;
         One (Item);
         --  The post inside a boost, and the one a notification is about.
         for Name in 1 .. 2 loop
            declare
               Inner_Name : constant String :=
                 (if Name = 1 then "reblog" else "status");
            begin
               if Has_Field (Item, Inner_Name)
                 and then Kind (Field (Item, Inner_Name)) = Object_Value
               then
                  declare
                     Inner : Dasyure_JSON.Value := Field (Item, Inner_Name);
                  begin
                     One (Inner);
                     Set_Field (Item, Inner_Name, Inner);
                  end;
               end if;
            end;
         end loop;
      exception
         --  The picture is shown as it is rather than nothing, and said.
         when Error : others =>
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.timeline",
               Event   => "counts-not-read",
               Reason  => Ada.Exceptions.Exception_Name (Error),
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 1,
               Site    => "xulf-93e47172-fdd4-4e4f-8c80-0555699c548b",
               Extra   => Dasyure_Log.Field ("retry", "next-read"),
               Required_Fields => "retry");
      end Overlay_Indexes;

      function Member (Actor : String) return Boolean is
         Digest : constant String := GNAT.MD5.Digest (Actor);
      begin
         if Actor = "" then
            return False;
         end if;
         for Index in 1 .. Length (Members) loop
            declare
               Value : constant Dasyure_JSON.Value := Get (Members, Index);
            begin
               if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value
                 and then Lower (String'(Dasyure_JSON.Get (Value))) = Digest
               then
                  return True;
               end if;
            end;
         end loop;
         return False;
      end Member;

      function List_Selected (Item : Dasyure_JSON.Value) return Boolean is
         Account : constant Dasyure_JSON.Value := Object_Field (Item, "account");
         Author : constant String := String_Field (Account, "uri");
         Announcers : Dasyure_JSON.Value;
      begin
         if Member (Author) then
            return List_Status_Selected (True, False);
         end if;
         Announcers := Dasyure_Storage.Object_Announces
           (Config, String_Field (Item, "uri"), Max_List_Reference_Bytes);
         if Dasyure_JSON.Kind (Announcers) = Dasyure_JSON.Array_Value then
            if Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (
              Announcers))) > Max_List_References
            then
               raise Constraint_Error with "list announcer bound exceeded";
            end if;
            for Index in 1 .. Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Announcers))) loop
               declare
                  Actor : constant Dasyure_JSON.Value :=
                    Get (Dasyure_JSON.Value'(Dasyure_JSON.Get (Announcers)), Index);
               begin
                  if Dasyure_JSON.Kind (Actor) = Dasyure_JSON.String_Value
                    and then Member (String'(Dasyure_JSON.Get (Actor)))
                  then
                     return List_Status_Selected (False, True);
                  end if;
               end;
            end loop;
         end if;
         return List_Status_Selected (False, False);
      end List_Selected;

      --  "Hide" takes a post, and whoever boosts it, out of the timelines
      --  that are the reader's alone.  The federated one is one for
      --  everybody and nothing is left out of it.
      function Hidden (Item : Dasyure_JSON.Value) return Boolean is
         function Is_Hidden (URI : String) return Boolean is
           (URI /= "" and then Dasyure_Storage.Is_Hidden (User, URI));
      begin
         return Timeline in Dasyure_Local_Delivery.Home_Timeline
             | Dasyure_Local_Delivery.Groups_Timeline
           and then
             (Is_Hidden (String_Field (Item, "uri"))
              or else Is_Hidden
                (String_Field (Object_Field (Item, "reblog"), "uri")));
      end Hidden;

      function Timeline_Name return String is
      begin
         case Timeline is
            when Dasyure_Local_Delivery.Federated_Timeline =>
               return "federated";
            when Dasyure_Local_Delivery.Home_Timeline =>
               return "home";
            when Dasyure_Local_Delivery.Notifications_Timeline =>
               return "notifications";
            when Dasyure_Local_Delivery.Groups_Timeline =>
               return "groups";
            when Dasyure_Local_Delivery.Authored_Timeline =>
               return "authored";
         end case;
      end Timeline_Name;

      function Window_Status_Name return String is
      begin
         case Window_State is
            when Dasyure_Local_Delivery.Window_Read =>
               return "read";
            when Dasyure_Local_Delivery.Window_Empty =>
               return "empty";
            when Dasyure_Local_Delivery.Window_Invalid_Target =>
               return "invalid-target";
            when Dasyure_Local_Delivery.Window_Invalid_Cursor =>
               return "invalid-cursor";
            when Dasyure_Local_Delivery.Window_Invalid_Limit =>
               return "invalid-limit";
            when Dasyure_Local_Delivery.Window_Corrupt =>
               return "corrupt";
            when Dasyure_Local_Delivery.Window_IO_Error =>
               return "io-error";
         end case;
      end Window_Status_Name;

      function Trimmed_Image (Value : Positive) return String is
        (Ada.Strings.Fixed.Trim (Positive'Image (Value), Ada.Strings.Left));

      procedure Read_Multi_Parameter
        (Name   : String;
         Values : in out String_Vectors.Vector)
      is
         Index : Positive := 1;
      begin
         loop
            declare
               Value : constant String :=
                 Dasyure_HTTP_Request.Parameter (Request, Name, Index);
            begin
               exit when Value = "";
               Values.Append (To_Unbounded_String (Value));
            end;
            Index := Index + 1;
         end loop;
      end Read_Multi_Parameter;

      function Contains
        (Values : String_Vectors.Vector;
         Value  : String) return Boolean
      is
      begin
         for Item of Values loop
            if To_String (Item) = Value then
               return True;
            end if;
         end loop;
         return False;
      end Contains;

      function Notification_Selected (Item : Dasyure_JSON.Value) return Boolean is
         Kind : constant String := String_Field (Item, "type");
      begin
         return Dasyure_JSON.Kind (Item) = Dasyure_JSON.Object_Value
           and then Kind /= ""
           and then not Contains (Exclude_Types, Kind)
           and then
             (Include_Types.Is_Empty or else Contains (Include_Types, Kind));
      exception
         when others =>
            return False;
      end Notification_Selected;

      function Next_Link (Wire : String) return String is
         Query : Unbounded_String :=
           To_Unbounded_String
             (To_String (Config.Baseurl)
              & Endpoint
              & "?limit="
              & Trimmed_Image (Limit)
              & "&cursor="
              & Dasyure_Escaping_Helpers.URL_Query_Encode (Wire));

         procedure Add_Parameters
           (Name   : String;
            Values : String_Vectors.Vector)
         is
         begin
            for Value of Values loop
               Append (Query, "&" & Name & "=");
               Append
                 (Query,
                  Dasyure_Escaping_Helpers.URL_Query_Encode
                    (To_String (Value)));
            end loop;
         end Add_Parameters;
      begin
         if Filter_Notifications then
            Add_Parameters ("types%5B%5D", Include_Types);
            Add_Parameters ("exclude_types%5B%5D", Exclude_Types);
         end if;
         --  The next page is filtered as this one.
         if Filters.Exclude_Direct then
            Append (Query, "&exclude_direct=true");
         end if;
         if Filters.Exclude_Reblogs then
            Append (Query, "&exclude_reblogs=true");
         end if;
         if Filters.Exclude_Quotes then
            Append (Query, "&exclude_quotes=true");
         end if;
         if Filters.Exclude_Replies then
            Append (Query, "&exclude_replies=true");
         end if;
         return "<" & To_String (Query) & ">; rel=""next""";
      end Next_Link;

      procedure Log_Result (Reason : String) is
      begin
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.materialized-timeline",
            Event   => "result",
            Reason  => Reason,
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Site    => "xulf-e5550aa7-5072-4cac-b47e-705d1c07161e",
            Extra   =>
              Dasyure_Log.Field ("action", "read-window")
              & Dasyure_Log.Field ("endpoint", Endpoint)
              & Dasyure_Log.Field ("timeline", Timeline_Name)
              & Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
              & Dasyure_Log.Field
                ("cursor-present",
                 (if Wire_Cursor = "" then "false" else "true"))
              & Dasyure_Log.Field ("window-status", Window_Status_Name)
              & Dasyure_Log.Field ("items-read", Length (Items))
              & Dasyure_Log.Field ("items-emitted", Length (Visible_Items))
              & Dasyure_Log.Field ("limit", Limit)
              & Dasyure_Log.Field ("generation", Generation)
              & Dasyure_Log.Field ("has-more", (if Has_More then "true" else "false"))
              & Dasyure_Log.Field
                ("retry",
                 (if Window_State =
                    Dasyure_Local_Delivery.Window_IO_Error
                  then "true"
                  else "false")),
            Required_Fields =>
              "action,endpoint,timeline,uid,cursor-present,window-status,"
              & "items-read,items-emitted,limit,generation,has-more,retry");
      end Log_Result;
   begin
      declare
         Limit_Text : constant String := Dasyure_HTTP_Request.Parameter (Request, "limit");
         Parsed     : Integer := 20;
      begin
         if Limit_Text /= "" then
            Parsed := Integer'Value (Limit_Text);
         end if;
         if Parsed < 1
           or else Parsed > Dasyure_Local_Delivery.Max_Window_Items
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "{}", "application/json");
         end if;
         Limit := Positive (Parsed);
      exception
         when others =>
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "{}", "application/json");
      end;

      if Timeline = Dasyure_Local_Delivery.Federated_Timeline then
         Target := Dasyure_Local_Delivery.Federated_Target (Config);
         Viewer_Ready := Viewer_UID /= ""
           and then Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer);
         if Viewer_Ready then
            Only := Viewer.Only_Langs;
            Reader_Actor := Viewer.Actor;
         end if;
      elsif UID = ""
        or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "{}", "application/json");
      else
         Target := Dasyure_Local_Delivery.User_Target (User, Timeline);
         if Timeline = Dasyure_Local_Delivery.Home_Timeline then
            Only := User.Only_Langs;
            Reader_Actor := User.Actor;
         end if;
      end if;

      if Viewer_Ready then
         State_Actor := Viewer.Actor;
      elsif State_UID = UID then
         State_Actor := User.Actor;
      elsif State_UID /= "" then
         declare
            Reader : Dasyure_Storage.User;
         begin
            if Dasyure_Storage.Open_User (Config, State_UID, Reader) then
               State_Actor := Reader.Actor;
            end if;
         end;
      end if;

      Secret := To_Unbounded_String (Dasyure_Keystore.Read_Master_Key (Config));
      if Secret = Null_Unbounded_String then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S503, "{}", "application/json");
      end if;

      if Wire_Cursor = "" then
         Cursor := Dasyure_Local_Delivery.First_Cursor (Target);
      else
         Dasyure_Local_Delivery.Decode_Cursor
           (Target,
            To_String (Secret),
            Wire_Cursor,
            Cursor,
            Cursor_State);
         case Cursor_State is
            when Dasyure_Local_Delivery.Cursor_Ready =>
               null;
            when Dasyure_Local_Delivery.Cursor_Invalid_Target =>
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "{}", "application/json");
            when Dasyure_Local_Delivery.Cursor_Invalid_Wire =>
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S400, "{}", "application/json");
            when Dasyure_Local_Delivery.Cursor_Invalid_Secret
               | Dasyure_Local_Delivery.Cursor_Operational_Error =>
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S503, "{}", "application/json");
         end case;
      end if;

      if Filter_Notifications then
         Read_Multi_Parameter ("types[]", Include_Types);
         Read_Multi_Parameter ("exclude_types[]", Exclude_Types);
      end if;

      if List_ID /= "" then
         Members := Dasyure_Storage.List_Members
           (User, List_ID, Max_List_Reference_Bytes);
         if Length (Members) > Max_List_References then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S503, "{}", "application/json");
         end if;
      end if;

      Dasyure_Local_Delivery.Read_Window
        (Target,
         Cursor,
         Limit,
         Items,
         Next_Cursor,
         Has_More,
         ETag,
         Generation,
         Window_State);

      case Window_State is
         when Dasyure_Local_Delivery.Window_Read =>
            null;
         when Dasyure_Local_Delivery.Window_Empty =>
            Items := Dasyure_JSON.Create_Array;
            Has_More := False;
         when Dasyure_Local_Delivery.Window_Invalid_Cursor
            | Dasyure_Local_Delivery.Window_Invalid_Limit =>
            Log_Result ("invalid-materialized-window-request");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "{}", "application/json");
         when Dasyure_Local_Delivery.Window_Invalid_Target =>
            Log_Result ("invalid-materialized-timeline-target");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "{}", "application/json");
         when Dasyure_Local_Delivery.Window_Corrupt =>
            Log_Result ("materialized-timeline-corrupt");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "{}", "application/json");
         when Dasyure_Local_Delivery.Window_IO_Error =>
            Log_Result ("materialized-timeline-io-error");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S503, "{}", "application/json");
      end case;

      for Index in 1 .. Length (Items) loop
         declare
            Item : Dasyure_JSON.Value := Get (Items, Index);
         begin
            if not Home_Filter.Shown (Filters, Kind_Of (Item))
              or else (Length (Only) > 0 and then Language_Excluded
                (Item, To_String (Only), To_String (Reader_Actor)))
              or else Hidden (Item)
            then
               null;
            elsif (if List_ID /= "" then List_Selected (Item)
                   elsif Filter_Notifications then Notification_Selected (Item)
                   else True)
            then
               Dasyure_Status_Projection.Overlay_Viewer (Item, Viewer_Handle);
               Overlay_Indexes (Item);
               Dasyure_Status_Projection.Refresh_Quote
                 (Config, (if Viewer_Ready then Viewer else User), Item,
                  Applied);
               Mark_Blocked (Item);
               Append (Visible_Items, Item);
            end if;
         end;
      end loop;

      if Has_More then
         Dasyure_Local_Delivery.Encode_Cursor
           (Target,
            To_String (Secret),
            Next_Cursor,
            Next_Wire,
            Cursor_State);
         case Cursor_State is
            when Dasyure_Local_Delivery.Cursor_Ready =>
               if Next_Wire = Null_Unbounded_String then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S500, "{}", "application/json");
               end if;
            when Dasyure_Local_Delivery.Cursor_Invalid_Target
               | Dasyure_Local_Delivery.Cursor_Invalid_Secret
               | Dasyure_Local_Delivery.Cursor_Invalid_Wire
               | Dasyure_Local_Delivery.Cursor_Operational_Error =>
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S503, "{}", "application/json");
         end case;
      end if;

      declare
         Entity_Tag : constant String :=
           (if List_ID /= "" or else ETag = Null_Unbounded_String
              or else Viewer_Ready or else Home_Filter.Any (Filters)
              or else Length (Only) > 0
            then ""
            elsif Length (Applied) = 0 then To_String (ETag)
            else '"' & GNAT.MD5.Digest (To_String (ETag) & To_String (Applied))
                 & '"');
         If_None_Match : constant String :=
           Dasyure_HTTP_Fields.Get_Values
             (Dasyure_HTTP_Request.Header (Request), "if-none-match");
      begin
         if Entity_Tag /= "" and then If_None_Match = Entity_Tag then
            Result := Dasyure_HTTP_Response.Build
              (Content_Type => "application/json",
               Message_Body => String'(""),
               Status_Code  => Dasyure_HTTP_Messages.S304);
         else
            Result := Dasyure_HTTP_Response.Build
              (Content_Type => "application/json",
               Message_Body =>
                 String'(Write (Visible_Items)));
         end if;

         Dasyure_HTTP_Response.Add_Header
           (Result, "Cache-Control", "private, no-cache");
         if Entity_Tag /= "" then
            Dasyure_HTTP_Response.Add_Header (Result, "ETag", Entity_Tag);
         end if;
         if Has_More then
            Dasyure_HTTP_Response.Add_Header
              (Result, "Link", Next_Link (To_String (Next_Wire)));
         end if;
      end;

      Log_Result
        (if Window_State = Dasyure_Local_Delivery.Window_Empty
         then "materialized-timeline-empty"
         else "materialized-timeline-read");
      return Result;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.materialized-timeline",
            Event   => "failed",
            Reason  => "materialized-timeline-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Site    => "xulf-14f55cc5-61df-4d59-be4b-a71930af9a1c",
            Extra   =>
              Dasyure_Log.Field ("action", "read-window")
              & Dasyure_Log.Field ("endpoint", Endpoint)
              & Dasyure_Log.Field ("timeline", Timeline_Name)
              & Dasyure_Log.Field ("uid", (if UID = "" then "n/a" else UID))
              & Dasyure_Log.Field ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "action,endpoint,timeline,uid,error,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S503, "{}", "application/json");
   end Materialized_Timeline_Response;

   function Notifications_Clear
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean
   is
      User : Dasyure_Storage.User;
   begin
      if UID = "" or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return False;
      end if;

      --  The local worker owns the notifications timeline; the request
      --  is durable and this returns once it is queued, not once it ran.
      return Dasyure_Queue_Publisher.Publish_Clear_Notifications
        (To_String (Config.Basedir), UID);
   exception
      when others =>
         return False;
   end Notifications_Clear;

   --  Mastodon's POST /api/v1/notifications/:id/dismiss: the one
   --  notification goes the way every timeline entry goes, by a delete
   --  through the local-delivery publisher at its next mutation key.
   function Notification_Dismiss
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      ID     : String) return Dasyure_HTTP_Response.Data
   is
      User      : Dasyure_Storage.User;
      Target    : Dasyure_Local_Delivery.Delivery_Target;
      Identity  : Unbounded_String;
      Found     : Dasyure_Local_Delivery.Window_Status;
      Candidate : constant String :=
        Dasyure_Local_Purge_Publisher.Candidate_Order_Key;

      function Failed (Reason : String) return Dasyure_HTTP_Response.Data is
      begin
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.notifications",
            Event   => "dismiss-failed",
            Reason  => Reason,
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("notification-id", ID)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,notification-id,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S503, "{}", "application/json");
      end Failed;

      Not_Found : constant Dasyure_HTTP_Response.Data :=
        Dasyure_HTTP_Response.Acknowledge
          (Dasyure_HTTP_Messages.S404,
           "{""error"":""Record not found""}", "application/json");
   begin
      if ID = "" or else not Dasyure_Storage.Open_User (Config, UID, User)
      then
         return Not_Found;
      end if;
      Target := Dasyure_Local_Delivery.User_Target
        (User, Dasyure_Local_Delivery.Notifications_Timeline);
      Dasyure_Local_Delivery.Find_Notification
        (Target, ID, Identity, Found);
      case Found is
         when Dasyure_Local_Delivery.Window_Read =>
            null;
         when Dasyure_Local_Delivery.Window_Empty =>
            return Not_Found;
         when others =>
            return Failed
              (Dasyure_Local_Delivery.Window_Status'Image (Found));
      end case;

      if not Dasyure_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => UID,
         Parent_Job_ID   =>
           "dismiss:" & GNAT.MD5.Digest (To_String (Identity))
           & ":" & Candidate,
         Timeline        => Dasyure_Local_Delivery.Notifications_Timeline,
         Operation       => Dasyure_Local_Delivery.Delete_Operation,
         Entry_Key       => Candidate,
         Mutation_Key    => Candidate,
         Entry_ID        => To_String (Identity),
         Object_ID       => To_String (Identity),
         Revision        => "",
         Projection_Type => Dasyure_Local_Delivery.Notification_Projection,
         Projection      => Dasyure_JSON.Create_Object,
         Resolution      => Dasyure_Local_Delivery.Existing_Resolution)
      then
         return Failed ("delete-not-published");
      end if;
      return Dasyure_HTTP_Response.Build ("application/json", "{}");
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.notifications",
            Event   => "dismiss-failed",
            Reason  => "exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field ("notification-id", ID)
              & Dasyure_Log.Field
                  ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,notification-id,error,retry");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S503, "{}", "application/json");
   end Notification_Dismiss;

   function Push_Subscription_Post
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      JSON     : Dasyure_JSON.Value;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Alerts : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Endpoint : constant String :=
        Nested_Post_Parameter (Request, Payload, JSON, "subscription", "endpoint");
      Result : Dasyure_JSON.Value := Create_Object;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if Dasyure_JSON.Kind (Object_Field (JSON, "data")) = Dasyure_JSON.Object_Value then
         Alerts := Object_Field (Object_Field (JSON, "data"), "alerts");
      end if;

      Result := Dasyure_JSON.With_Field (Result, "id", Dasyure_JSON.Create ("1"));
      Dasyure_JSON.Set_Field (Result, "alerts", Alerts);
      Dasyure_JSON.Set_Field (Result, "endpoint", Endpoint);
      Dasyure_JSON.Set_Field (Result, "server_key", Random_String ("push"));

      return Dasyure_HTTP_Response.Build
        ("application/json", String'(Write (Result)));
   end Push_Subscription_Post;

   function Followed_Tags
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return String
   is
      use Dasyure_JSON;
      User_JSON_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
              UID),
           "user.json");
      User_Config : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      Tags_Config : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Seen        : Unbounded_String := To_Unbounded_String ("#");
      Result      : Unbounded_String := To_Unbounded_String ("[");
      First       : Boolean := True;
   begin
      if Dasyure_FS.Exists (User_JSON_Path) then
         User_Config := Read (Read_File (User_JSON_Path));
         Tags_Config := Array_Field (User_Config, "followed_hashtags");
      end if;

      for Index in 1 .. Length (Tags_Config) loop
         declare
            Item : constant Dasyure_JSON.Value := Get (Tags_Config, Index);
         begin
            if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value then
               declare
                  Hashtag : constant String := String'(Dasyure_JSON.Get (Item));
               begin
                  --  Once, if an older version kept it twice.
                  if Hashtag'Length > 1 and then Hashtag (Hashtag'First) = '#'
                    and then Ada.Strings.Unbounded.Index
                      (Seen, Lower (Hashtag) & "#") = 0
                  then
                     Append
                       (Seen,
                        Lower (Hashtag (Hashtag'First + 1 .. Hashtag'Last))
                        & "#");
                     if not First then
                        Append (Result, ",");
                     end if;
                     First := False;
                     Append
                       (Result,
                        "{""name"":"
                        & JSON_String
                            (Hashtag (Hashtag'First + 1 .. Hashtag'Last))
                        & ",""url"":"
                        & JSON_String
                            ("https://"
                             & To_String (Config.Host)
                             & "?t="
                             & Hashtag
                               (Hashtag'First + 1 .. Hashtag'Last))
                        & ",""history"":[]}");
                  end if;
               end;
            end if;
         end;
      end loop;

      Append (Result, "]");
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Followed_Tags;

   function Tag_Search_Exists
     (Config : Dasyure_Server_Config.Server_Config;
      Query  : String) return Boolean
   is
      Tag : constant String :=
        Dasyure_String_Helpers.Strip_Single_Leading_Hash (Query);
      Lower_Tag : constant String := Lower (Tag);
      MD5 : constant String := GNAT.MD5.Digest (Lower_Tag);
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "tag"),
              MD5 (MD5'First .. MD5'First + 1)),
           MD5 & ".idx");
   begin
      return Lower_Tag /= "" and then Dasyure_FS.Exists (Path);
   exception
      when others =>
         return False;
   end Tag_Search_Exists;

   function Search_Result
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String) return String
   is
      use Dasyure_JSON;
      Q      : constant String := Dasyure_HTTP_Request.Parameter (Request, "q");
      Kind   : constant String := Dasyure_HTTP_Request.Parameter (Request, "type");
      Offset : constant String := Dasyure_HTTP_Request.Parameter (Request, "offset");
      --  Mastodon's resolve: only when asked does a search reach out to
      --  other servers (WebFinger for a handle, a fetch for a URL).
      --  Without it the search answers from what is already here.
      Resolve : constant Boolean :=
        Lower (Dasyure_HTTP_Request.Parameter (Request, "resolve"))
          in "true" | "1";
      --  A number a client sent, or Default when it sent none or not one.
      function Number (Text : String; Default : Natural) return Natural is
      begin
         return (if Text = "" then Default else Natural'Value (Text));
      exception
         when others =>
            return Default;
      end Number;

      Limit : constant Natural :=
        Natural'Min
          (Number (Dasyure_HTTP_Request.Parameter (Request, "limit"), 20),
           40);
      Skip : constant Natural := Number (Offset, 0);
      User   : Dasyure_Storage.User;
      Accounts : Unbounded_String := To_Unbounded_String ("[");
      Statuses : Unbounded_String := To_Unbounded_String ("[");
      Hashtags : Unbounded_String := To_Unbounded_String ("[");

      procedure Try_Fetch_URL is
         Object : Dasyure_JSON.Value;
         Actor  : Dasyure_JSON.Value;
         Status_Code : Integer;
      begin
         if not Resolve or else Q = "" or else not Starts_With (Q, "https://") then
            return;
         end if;

         if Dasyure_Storage.Timeline_Object_Exists (User, Q) then
            return;
         end if;

         Status_Code :=
           Dasyure_S2S_HTTP.ActivityPub_Request
             (Config, User, Q, Object);
         if Status_Code < 200 or else Status_Code > 299 then
            return;
         end if;

         declare
            Attributed : constant String := Actor_ID (Object);
         begin
            --  The address asked answers for its own server's posts, and
            --  they for its people: neither for another's.
            if Attributed = ""
              or else not Dasyure_Inbound_Signature_Helpers.Same_Origin
                (Q, String_Field (Object, "id"))
              or else not Dasyure_Delete_Evidence.Owner_Speaks_For (Object)
            then
               return;
            end if;

            Status_Code :=
              Dasyure_S2S_HTTP.Actor_Request
                (Config, User, Attributed, Actor);
            if Status_Code >= 200 and then Status_Code <= 299 then
               if not Dasyure_Storage.Object_Exists (Config, Attributed) then
                  declare
                     Ignored : constant Boolean :=
                       Dasyure_Storage.Add_Object
                         (Config, Attributed, Actor);
                  begin
                     null;
                  end;
               end if;

               declare
                  Ignored : constant Boolean :=
                    Dasyure_Storage.Object_Exists (Config, Q)
                    or else Dasyure_Storage.Add_Object
                      (Config, Q, Object);
               begin
                  null;
               end;
            end if;
         end;
      exception
         when others =>
            null;
      end Try_Fetch_URL;

      procedure Add_Account_Search is
         Actor_URL : Dasyure_Storage.Text;
         WF_UID    : Dasyure_Storage.Text;
         Actor     : Dasyure_JSON.Value;
         Status_Code : Integer;
      begin
         if not Resolve or else Q = "" then
            return;
         end if;

         Status_Code :=
           Dasyure_S2S_HTTP.Webfinger_Request_Signed
             (Config, User, Q, Actor_URL, WF_UID);

         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.search",
            Event   => "webfinger-result",
            Reason  => "account-search-webfinger",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 4111,
            Site    => "xulf-64d266f1-719b-5621-b7f4-a65c360b35a7",
            Extra   =>
              Dasyure_Log.Field ("query", Q)
              & Dasyure_Log.Field
                ("status",
                 Ada.Strings.Fixed.Trim
                   (Integer'Image (Status_Code), Ada.Strings.Left))
              & Dasyure_Log.Field ("actor", To_String (Actor_URL))
              & Dasyure_Log.Field ("uid", To_String (WF_UID))
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "query,status,actor,uid,retry");

         if Status_Code < 200 or else Status_Code > 299
           or else To_String (Actor_URL) = ""
         then
            return;
         end if;

         Status_Code :=
           Dasyure_S2S_HTTP.Actor_Request
             (Config, User, To_String (Actor_URL), Actor);

         if Status_Code >= 200 and then Status_Code <= 299 then
            declare
               Payload : constant String := Account (Config, Actor, UID);
            begin
               if Payload /= "" then
                  Append (Accounts, Payload);
               end if;
            end;

            if not Dasyure_Storage.Object_Exists
              (Config, To_String (Actor_URL))
            then
               declare
                  Ignored : constant Boolean :=
                    Dasyure_Storage.Add_Object
                      (Config, To_String (Actor_URL), Actor);
               begin
                  null;
               end;
            end if;
         end if;
      exception
         when others =>
            null;
      end Add_Account_Search;

      procedure Add_Hashtag_Search is
         --  The name of a hashtag has no hash, however it was asked for:
         --  its page is made from it.
         Tag : constant String :=
           Dasyure_String_Helpers.Strip_Single_Leading_Hash (Q);
      begin
         if Tag_Search_Exists (Config, Q) then
            Append
              (Hashtags,
               "{""name"":"
               & JSON_String (Tag)
               & ",""url"":"
               & JSON_String
                   ("https://" & To_String (Config.Host) & "?t=" & Tag)
               & ",""history"":[]}");
         end if;
      end Add_Hashtag_Search;

      --  A query that is the address of something here, fetched just
      --  now or before, is answered with that thing: the post, or the
      --  account.  It is what a client pasting a link asks for, and how
      --  a FEP-3b86 Object link opens.
      Addressed : Boolean := False;

      procedure Add_Addressed is
         Object : Dasyure_JSON.Value;
      begin
         if not Starts_With (Q, "https://")
           or else not Dasyure_Storage.Get_Object (Config, Q, Object)
         then
            return;
         end if;
         declare
            Kind_Name : constant String := String_Field (Object, "type");
         begin
            if Kind_Name in "Person" | "Service" | "Group" | "Application"
                          | "Organization"
            then
               if Kind = "" or else Kind = "accounts" then
                  declare
                     Payload : constant String := Account (Config, Object, UID);
                  begin
                     if Payload /= "" then
                        Append (Accounts, Payload);
                        Addressed := True;
                     end if;
                  end;
               end if;
            elsif Kind = "" or else Kind = "statuses" then
               declare
                  Payload : constant String := Status (Config, Object, UID);
               begin
                  if Payload /= "" then
                     Append (Statuses, Payload);
                     Addressed := True;
                  end if;
               end;
            end if;
         end;
      exception
         when others =>
            null;
      end Add_Addressed;

      procedure Add_Status_Search is
         Matches : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Content_Search
             (Config, User, Q,
              Show => (if Limit = 0 then 20 else Limit),
              Skip => Skip);
         First : Boolean := True;
      begin
         for Index in 1 .. Length (Matches) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Matches, Index);
               Object : Dasyure_JSON.Value;
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                 and then Dasyure_Storage.Get_Object_By_MD5
                   (Config, String'(Dasyure_JSON.Get (Item)), Object)
               then
                  declare
                     Payload : constant String := Status (Config, Object, UID);
                  begin
                     if Payload /= "" then
                        if not First then
                           Append (Statuses, ",");
                        end if;
                        First := False;
                        Append (Statuses, Payload);
                     end if;
                  end;
               end if;
            end;
         end loop;
      exception
         when others =>
            null;
      end Add_Status_Search;
   begin
      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "{""accounts"":[],""statuses"":[],""hashtags"":[]}";
      end if;

      --  Accounts and hashtags are one page; the posts go on, the
      --  next page after the matches already shown.
      if Skip = 0 then
         Try_Fetch_URL;
         Add_Addressed;

         if Q /= "" and then not Addressed then
            if Kind = "" or else Kind = "accounts" then
               Add_Account_Search;
            end if;

            if Kind = "" or else Kind = "hashtags" then
               Add_Hashtag_Search;
            end if;
         end if;
      end if;

      if Q /= "" and then not Addressed
        and then (Kind = "" or else Kind = "statuses")
      then
         Add_Status_Search;
      end if;

      Append (Accounts, "]");
      Append (Statuses, "]");
      Append (Hashtags, "]");

      return
        "{""accounts"":"
        & To_String (Accounts)
        & ",""statuses"":"
        & To_String (Statuses)
        & ",""hashtags"":"
        & To_String (Hashtags)
        & "}";
   exception
      when others =>
         return "{""accounts"":[],""statuses"":[],""hashtags"":[]}";
   end Search_Result;

   function Too_Long return Dasyure_HTTP_Response.Data is
     (Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S422,
         "{""error"":""Validation failed: Text character limit exceeded""}",
         "application/json"));

   --  A stored document holds no string over the JSON boundary's limit, and
   --  the sanitizer drops a longer text whole.  Markup and escaping make a
   --  text several times longer than the characters counted: such a post is
   --  refused, not answered "try again" nor shown empty.
   function Fits_Storage (Note : Dasyure_JSON.Value) return Boolean is
      Limit : constant := Dasyure_Sanitization_Helpers.Max_String_Value_Bytes;

      function Fits (HTML : String) return Boolean is
        (HTML'Length
           <= Dasyure_Html_Sanitizer_Helpers.Max_Sanitize_Input_Length
         and then Dasyure_Html_Sanitizer_Helpers.Sanitize_Content
           (HTML)'Length <= Limit);

      Source : constant String := String_Field (Note, "sourceContent");
   begin
      --  A local reader is served the source rendered again from Markdown
      --  (Dasyure_Status_Projection), longer than what federates.
      return Source'Length <= Limit
        and then String_Field (Note, "summary")'Length <= Limit
        and then Fits (String_Field (Note, "content"))
        and then
          (String_Field (Object_Field (Note, "source"), "mediaType")
             /= "text/markdown"
           or else Fits (Dasyure_Markdown_Render.To_HTML (Source)));
   end Fits_Storage;

   function Create_Status_Once
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String;
      Made_ID  : out Unbounded_String) return Dasyure_HTTP_Response.Data
   is
      User : Dasyure_Storage.User;
      Content : constant String :=
        Post_Parameter (Request, Payload, Data, "status");
      Content_Type : constant String :=
        Post_Parameter (Request, Payload, Data, "content_type");
      Initial_Reply : constant String :=
        Post_Parameter (Request, Payload, Data, "in_reply_to_id");
      Visibility : constant String :=
        Post_Parameter (Request, Payload, Data, "visibility");
      Summary : constant String :=
        Post_Parameter (Request, Payload, Data, "spoiler_text");
      Scheduled_At : constant String :=
        Post_Parameter (Request, Payload, Data, "scheduled_at");
      Store_As_Draft : constant Boolean :=
        Dasyure_Request_Auth.Is_Private_UI_Request (Request)
        and then
          Post_Parameter
            (Request, Payload, Data, "dasyure_draft") = "true";
      Language : constant String :=
        Post_Parameter (Request, Payload, Data, "language");
      --  The group chosen in the web UI's menu: an actor URL.
      Group : constant String :=
        Post_Parameter (Request, Payload, Data, "dasyure_group");
      --  The status quoted, as Mastodon's API names it.
      Quoted_Status_ID : constant String :=
        Post_Parameter (Request, Payload, Data, "quoted_status_id");
      Poll_Options : constant String :=
        Post_Parameters
          (Request, Payload, Data, "poll[options][]", ';');
      Poll_End_Text : constant String :=
        Post_Parameter (Request, Payload, Data, "poll[expires_in]");
      Poll_Multiple : constant String :=
        Post_Parameter (Request, Payload, Data, "poll[multiple]");
      Initial_Media_IDS : constant String :=
        Post_Parameters (Request, Payload, Data, "media_ids", ASCII.LF);
      Media_IDS : constant String :=
        (if Initial_Media_IDS /= "" then Initial_Media_IDS
         else Post_Parameters
           (Request, Payload, Data, "media_ids[]", ASCII.LF));
      Initial_Remote_Attachment_URLs : constant String :=
        (if Dasyure_Request_Auth.Is_Private_UI_Request (Request)
         then Post_Parameters
           (Request, Payload, Data, "dasyure_attachment_urls", ASCII.LF)
         else "");
      Remote_Attachment_URLs : constant String :=
        (if Initial_Remote_Attachment_URLs /= "" then Initial_Remote_Attachment_URLs
         elsif Dasyure_Request_Auth.Is_Private_UI_Request (Request)
         then Post_Parameters
           (Request, Payload, Data, "dasyure_attachment_urls[]", ASCII.LF)
         else "");
      Initial_Remote_Attachment_Descriptions : constant String :=
        (if Dasyure_Request_Auth.Is_Private_UI_Request (Request)
         then Post_Parameters
           (Request, Payload, Data,
            "dasyure_attachment_descriptions", ASCII.LF)
         else "");
      Remote_Attachment_Descriptions : constant String :=
        (if Initial_Remote_Attachment_Descriptions /= ""
         then Initial_Remote_Attachment_Descriptions
         elsif Dasyure_Request_Auth.Is_Private_UI_Request (Request)
         then Post_Parameters
           (Request, Payload, Data,
            "dasyure_attachment_descriptions[]", ASCII.LF)
         else "");
      --  A quote goes to the author's followers, whatever was asked.
      Scope : constant String :=
        (if Quoted_Status_ID /= "" then "followers"
         elsif Visibility = "unlisted" then "unlisted"
         elsif Visibility = "public" or else Visibility = "" then "public"
         elsif Visibility = "private" then "followers"
         else "mentioned");
      In_Reply_To : Unbounded_String := Null_Unbounded_String;
      Parent : Dasyure_JSON.Value;
      Quoted : Dasyure_JSON.Value;
      Note : Dasyure_JSON.Value;
      ID : Unbounded_String;

      function Static_Meta (Static_ID : String) return String is
         Path : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (User.Basedir), "static"),
              Static_ID & ".txt");
      begin
         if Static_ID = ""
           or else Ada.Strings.Fixed.Index (Static_ID, "/") /= 0
           or else Ada.Strings.Fixed.Index (Static_ID, "..") /= 0
         then
            return "";
         end if;

         return Ada.Strings.Fixed.Trim
           (Read_File (Path), Ada.Strings.Both);
      end Static_Meta;

      function Attachment_Text return String is
         Result : Unbounded_String;
         Start  : Positive := Media_IDS'First;

         function Is_Remote_Attachment_URL (Value : String) return Boolean is
         begin
            return Starts_With (Value, "https://")
              or else Starts_With (Value, "http://");
         end Is_Remote_Attachment_URL;

         function Description_At (Index : Positive) return String is
            Cursor : Positive := Remote_Attachment_Descriptions'First;
            Current : Positive := 1;
         begin
            if Remote_Attachment_Descriptions = "" then
               return "";
            end if;

            while Cursor <= Remote_Attachment_Descriptions'Last loop
               declare
                  Stop : Natural := Cursor;
               begin
                  while Stop <= Remote_Attachment_Descriptions'Last
                    and then Remote_Attachment_Descriptions (Stop) /= ASCII.LF
                  loop
                     Stop := Stop + 1;
                  end loop;

                  if Current = Index then
                     return Remote_Attachment_Descriptions (Cursor .. Stop - 1);
                  end if;

                  exit when Stop > Remote_Attachment_Descriptions'Last;
                  Cursor := Stop + 1;
                  Current := Current + 1;
               end;
            end loop;

            return "";
         end Description_At;
      begin
         if Poll_End_Text /= "" or else Poll_Options /= "" then
            return "";
         end if;

         while Media_IDS /= "" and then Start <= Media_IDS'Last loop
            declare
               Stop : Natural := Start;
            begin
               while Stop <= Media_IDS'Last
                 and then Media_IDS (Stop) /= ASCII.LF
               loop
                  Stop := Stop + 1;
               end loop;

               declare
                  Media_ID : constant String := Media_IDS (Start .. Stop - 1);
               begin
                  if Media_ID /= "" then
                     Append
                       (Result,
                        To_String (User.Actor)
                        & "/s/"
                        & Media_ID
                        & ASCII.HT
                        & Static_Meta (Media_ID)
                        & ASCII.LF);
                  end if;
               end;

               exit when Stop > Media_IDS'Last;
               Start := Stop + 1;
            end;
         end loop;

         if Remote_Attachment_URLs /= "" then
            declare
               Remote_Start : Positive := Remote_Attachment_URLs'First;
               Remote_Index : Positive := 1;
            begin
               while Remote_Start <= Remote_Attachment_URLs'Last loop
                  declare
                     Stop : Natural := Remote_Start;
                  begin
                     while Stop <= Remote_Attachment_URLs'Last
                       and then Remote_Attachment_URLs (Stop) /= ASCII.LF
                     loop
                        Stop := Stop + 1;
                     end loop;

                     declare
                        URL : constant String :=
                          Ada.Strings.Fixed.Trim
                            (Remote_Attachment_URLs
                               (Remote_Start .. Stop - 1),
                             Ada.Strings.Both);
                     begin
                        if Is_Remote_Attachment_URL (URL) then
                           Append
                             (Result,
                              URL
                              & ASCII.HT
                              & Description_At (Remote_Index)
                              & ASCII.LF);
                        end if;
                     end;

                     exit when Stop > Remote_Attachment_URLs'Last;
                     Remote_Start := Stop + 1;
                     Remote_Index := Remote_Index + 1;
                  end;
               end loop;
            end;
         end if;

         return To_String (Result);
      end Attachment_Text;

      function End_Seconds return Natural is
      begin
         if Poll_End_Text = "" then
            return 0;
         end if;

         return Natural'Value (Poll_End_Text);
      exception
         when others =>
            return 0;
      end End_Seconds;

      function Get_Reply_Parent
        (Masto_ID : String;
         Object   : out Dasyure_JSON.Value) return Boolean
      is
         MD5 : constant String := Masto_ID_MD5 (Masto_ID);
      begin
         if MD5 = "" then
            Object := Dasyure_JSON.Create_Null;
            return False;
         end if;

         return Dasyure_Storage.Get_Object_By_MD5 (Config, MD5, Object)
           or else Dasyure_Storage.Get_Timeline_Object_By_MD5
             (User, MD5, Object);
      end Get_Reply_Parent;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_String_Helpers.Within_Status_Limit
        (Post_Parameter (Request, Payload, Data, "spoiler_text"), Content)
      then
         return Too_Long;
      end if;

      if Initial_Reply /= "" and then Get_Reply_Parent (Initial_Reply, Parent) then
         In_Reply_To := To_Unbounded_String (String_Field (Parent, "id"));
      end if;

      --  Only a group User follows, and only a post: a poll has no group.
      if Group /= "" then
         declare
            Choices : constant Dasyure_JSON.Value :=
              Dasyure_Queue.Followed_Group_Choices (Config, User);
            Followed : Boolean := False;
         begin
            for Index in 1 .. Dasyure_JSON.Length (Choices) loop
               Followed := Followed
                 or else String_Field
                   (Dasyure_JSON.Element (Choices, Index), "id") = Group;
            end loop;
            if not Followed or else Poll_Options /= "" then
               Dasyure_Log.Info_XULF
                 (Context => "mastoapi.status",
                  Event   => "reject",
                  Reason  =>
                    (if Followed then "group-with-poll"
                     else "group-not-followed"),
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 5143,
                  Site    => "xulf-c069ac8b-fb64-4dc4-bfee-ccc7adbd18d5",
                  Extra   =>
                    Dasyure_Log.Field ("uid", Auth_UID)
                    & Dasyure_Log.Field ("group", Group),
                  Required_Fields => "uid,group");
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S422, "" & ASCII.LF,
                  "application/json");
            end if;
         end;
      end if;

      --  Only a post one can see and anyone may repost: public or
      --  unlisted.  A poll and a group post carry no quote.
      if Quoted_Status_ID /= "" then
         declare
            Found : constant Boolean :=
              Get_Reply_Parent (Quoted_Status_ID, Quoted);
            Why : constant String :=
              (if Poll_Options /= "" then "quote-with-poll"
               elsif Group /= "" then "quote-with-group"
               elsif not Found then "quote-not-found"
               elsif Dasyure_Mastoapi.Visibility (Quoted)
                       not in "public" | "unlisted"
               then "quote-not-public"
               else "");
         begin
            if Why /= "" then
               Dasyure_Log.Info_XULF
                 (Context => "mastoapi.status",
                  Event   => "reject",
                  Reason  => Why,
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 5170,
                  Site    => "xulf-5b0d3c8e-61f2-4a7e-9a14-c2e8f0b7d391",
                  Extra   =>
                    Dasyure_Log.Field ("uid", Auth_UID)
                    & Dasyure_Log.Field ("quoted", Quoted_Status_ID),
                  Required_Fields => "uid,quoted");
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S422, "" & ASCII.LF,
                  "application/json");
            end if;
         end;
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.status",
         Event   => "create-request",
         Reason  => "status-create-request",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 4493,
         Site    => "xulf-fe8039ec-7207-4087-8c2f-fd5367fdc050",
         Extra   =>
           Dasyure_Log.Field ("action", "create-status")
           & Dasyure_Log.Field ("uid", Auth_UID)
           & Dasyure_Log.Field ("actor", To_String (User.Actor))
           & Dasyure_Log.Field ("visibility", Visibility)
           & Dasyure_Log.Field ("scope", Scope)
           & Dasyure_Log.Field ("content-bytes", Content'Length)
           & Dasyure_Log.Field
             ("content-has-mention",
              (if Ada.Strings.Fixed.Index (Content, "@") = 0
               then "false" else "true"))
           & Dasyure_Log.Field
             ("media-count",
              (if Media_IDS = ""
               then 0
               else Ada.Strings.Fixed.Count (Media_IDS, "" & ASCII.LF) + 1))
           & Dasyure_Log.Field
             ("remote-media-count",
              (if Remote_Attachment_URLs = ""
               then 0
               else Ada.Strings.Fixed.Count
                 (Remote_Attachment_URLs, "" & ASCII.LF) + 1))
           & Dasyure_Log.Field
             ("poll-options-present",
              (if Poll_Options = "" then "false" else "true"))
           & Dasyure_Log.Field
             ("scheduled-at",
              (if Scheduled_At = "" then "n/a" else Scheduled_At))
           & Dasyure_Log.Field
             ("store-as-draft",
              (if Store_As_Draft then "true" else "false"))
           & Dasyure_Log.Field
             ("language", (if Language = "" then "n/a" else Language))
           & Dasyure_Log.Field
             ("client-reply-id",
              (if Initial_Reply = "" then "n/a" else Initial_Reply))
           & Dasyure_Log.Field
             ("reply-resolved",
              (if To_String (In_Reply_To) = "" then "false" else "true"))
           & Dasyure_Log.Field
             ("in-reply-to",
              (if To_String (In_Reply_To) = ""
               then "n/a" else To_String (In_Reply_To)))
           & Dasyure_Log.Field
             ("parent-id",
              (if To_String (In_Reply_To) = ""
               then "n/a" else String_Field (Parent, "id")))
           & Dasyure_Log.Field
             ("parent-type",
              (if To_String (In_Reply_To) = ""
               then "n/a" else String_Field (Parent, "type")))
           & Dasyure_Log.Field
             ("parent-actor",
              (if To_String (In_Reply_To) = ""
               then "n/a" else String_Field (Parent, "attributedTo")))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields =>
           "action,uid,actor,visibility,scope,content-bytes,"
           & "content-has-mention,media-count,remote-media-count,"
           & "poll-options-present,scheduled-at,store-as-draft,language,"
           & "client-reply-id,reply-resolved,in-reply-to,parent-id,"
           & "parent-type,parent-actor,retry");

      if Poll_Options /= "" and then Poll_End_Text /= "" then
         Note :=
           Dasyure_Queue.Msg_Question
             (Config,
              User,
              Content,
              Poll_Options,
              End_Seconds,
              Poll_Multiple = "true",
              Attachment_Text,
              Content_Type);

      else
         Note :=
           Dasyure_Queue.Msg_Note
             (Config,
              User,
              Content,
              Scope,
              To_String (In_Reply_To),
              Scheduled_At,
              Language,
              Attachment_Text,
              Content_Type,
              Group => Group);
         if Quoted_Status_ID /= "" then
            Note := Dasyure_Queue.Msg_Quote
              (Note, String_Field (Quoted, "id"));
         end if;
      end if;

      if Summary /= "" then
         Dasyure_Queue.Set_Content_Warning (Note, Summary);
      end if;

      if not Fits_Storage (Note) then
         return Too_Long;
      end if;

      if Poll_Options /= "" and then Poll_End_Text /= ""
        and then not Dasyure_Storage.Enqueue_Close_Question
        (User, Dasyure_Queue.Object_ID (Note), Integer (End_Seconds))
      then
         --  This answered 500 with an empty body and wrote nothing
         --  down, so a poll that could not be created left no trace
         --  at all: the page showed an empty error and the log was
         --  silent.  Every other failure on this path says why.
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.status",
            Event   => "enqueue-failed",
            Reason  => "close-question-enqueue-failed",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 5158,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("object-id", Dasyure_Queue.Object_ID (Note))
              & Dasyure_Log.Field ("end-seconds", Integer (End_Seconds))
              & Dasyure_Log.Field ("retry", "true"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
      end if;

      if Scheduled_At /= "" then
         Dasyure_JSON.Set_Field (Note, "published", Scheduled_At);
      end if;

      ID := To_Unbounded_String (Dasyure_Queue.Object_ID (Note));
      if To_String (ID) = "" then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
      end if;

      if Store_As_Draft then
         if not Dasyure_Storage.Store_Draft_Object
           (Config, User, To_String (ID), Note)
         then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.status",
               Event   => "store-failed",
               Reason  => "draft-store-failed",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 4619,
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("object-id", To_String (ID))
                 & Dasyure_Log.Field ("mode", "draft")
                 & Dasyure_Log.Field ("retry", "true"));
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;
      elsif Scheduled_At /= "" then
         if not Dasyure_Storage.Schedule_Object
           (Config, User, To_String (ID), Note)
         then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.status",
               Event   => "schedule-failed",
               Reason  => "status-schedule-store-failed",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 4628,
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("object-id", To_String (ID))
                 & Dasyure_Log.Field ("scheduled-at", Scheduled_At)
                 & Dasyure_Log.Field ("retry", "true"));
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;
      else
         if Dasyure_Storage.Add_Object (Config, To_String (ID), Note) then
            --  The status exists: a repeat of this request is answered
            --  with it from now on, whatever comes after.
            Made_ID := ID;
         else
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.status",
               Event   => "store-failed",
               Reason  => "status-canonical-store-failed",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 4637,
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("object-id", To_String (ID))
                 & Dasyure_Log.Field ("visibility", Visibility)
                 & Dasyure_Log.Field ("scope", Scope)
                 & Dasyure_Log.Field ("retry", "true"));
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         if not Dasyure_Queue.Enqueue_Note_Activity
           (Config, User, Note, "Create")
         then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.status",
               Event   => "enqueue-failed",
               Reason  => "status-create-enqueue-failed",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 4646,
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("object-id", To_String (ID))
                 & Dasyure_Log.Field ("visibility", Visibility)
                 & Dasyure_Log.Field ("scope", Scope)
                 & Dasyure_Log.Field ("retry", "true"));
            --  The spool is busy (doc/spool-memory.md): 429, and a repeat
            --  of the request is answered with the status made.
            declare
               Busy : Dasyure_HTTP_Response.Data :=
                 Dasyure_HTTP_Response.Acknowledge
                   (Dasyure_HTTP_Messages.S429,
                    "{""error"":""spool busy, try again later""}" & ASCII.LF,
                    "application/json");
            begin
               Dasyure_HTTP_Response.Update_Header
                 (Busy, "Retry-After", "30");
               return Busy;
            end;
         end if;
      end if;

      --  A post for several communities is one post per community, each
      --  with its own id, its own queue file and its own life: a Lemmy
      --  post lives in the one community its audience names.
      if not Store_As_Draft
        and then To_String (In_Reply_To) = ""
        and then Poll_Options = ""
      then
         declare
            Communities : constant Dasyure_JSON.Value :=
              Dasyure_Queue.Mentioned_Communities (Config, Note);
            First : constant String := String_Field (Note, "audience");
         begin
            for Index in 1 .. Dasyure_JSON.Length (Communities) loop
               declare
                  Community : constant String :=
                    Dasyure_JSON.Get
                      (Dasyure_JSON.Get (Communities, Index));
                  Copy : Dasyure_JSON.Value;
                  Copy_ID : Unbounded_String;
                  Done : Boolean := False;
               begin
                  if Community /= First then
                     Copy :=
                       Dasyure_Queue.Msg_Note
                         (Config,
                          User,
                          Content,
                          Scope,
                          "",
                          Scheduled_At,
                          Language,
                          Attachment_Text,
                          Content_Type,
                          Community => Community);
                     if Summary /= "" then
                        Dasyure_Queue.Set_Content_Warning (Copy, Summary);
                     end if;
                     if Scheduled_At /= "" then
                        Dasyure_JSON.Set_Field (Copy, "published", Scheduled_At);
                     end if;
                     Copy_ID := To_Unbounded_String (Dasyure_Queue.Object_ID (Copy));
                     Done :=
                       To_String (Copy_ID) /= ""
                       and then String_Field (Copy, "audience") = Community
                       and then
                         (if Scheduled_At /= ""
                          then Dasyure_Storage.Schedule_Object
                                 (Config, User, To_String (Copy_ID), Copy)
                          else Dasyure_Storage.Add_Object
                                 (Config, To_String (Copy_ID), Copy)
                               and then Dasyure_Queue.Enqueue_Note_Activity
                                 (Config, User, Copy, "Create"));
                     if Done then
                        Dasyure_Log.Info_XULF
                          (Context => "mastoapi.status",
                           Event   => "crossposted",
                           Reason  =>
                             (if Scheduled_At /= "" then "scheduled"
                              else "published-and-queued"),
                           File    => "src/http/dasyure_mastoapi.adb",
                           Line    => 1,
                           Site    => "xulf-6b2e9d47-1c8a-4f35-b7d0-9e4a2c61f853",
                           Extra   =>
                             Dasyure_Log.Field ("uid", Auth_UID)
                             & Dasyure_Log.Field ("object-id", To_String (Copy_ID))
                             & Dasyure_Log.Field ("first-object-id", To_String (ID))
                             & Dasyure_Log.Field ("community", Community)
                             & Dasyure_Log.Field ("retry", "false"),
                           Required_Fields =>
                             "uid,object-id,first-object-id,community,retry");
                     else
                        Dasyure_Log.Error_XULF
                          (Context => "mastoapi.status",
                           Event   => "crosspost-failed",
                           Reason  => "community-post-not-stored-or-queued",
                           File    => "src/http/dasyure_mastoapi.adb",
                           Line    => 1,
                           Extra   =>
                             Dasyure_Log.Field ("uid", Auth_UID)
                             & Dasyure_Log.Field
                                 ("object-id",
                                  (if To_String (Copy_ID) = "" then "n/a"
                                   else To_String (Copy_ID)))
                             & Dasyure_Log.Field ("first-object-id", To_String (ID))
                             & Dasyure_Log.Field ("community", Community)
                             & Dasyure_Log.Field ("retry", "false"));
                     end if;
                  end if;
               end;
            end loop;
         end;
      end if;

      --  C2S border: one INFO line per status accepted from a client.
      Dasyure_Log.Info_XULF
        (Context => "mastoapi.status",
         Event   => "created",
         Reason  =>
           (if Store_As_Draft then "stored-as-draft"
            elsif Scheduled_At /= "" then "scheduled"
            else "published-and-queued"),
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 1,
         Site    => "xulf-3f9b7c21-6e4a-4d85-b2c7-8a1d5e0f6b93",
         Extra   =>
           Dasyure_Log.Field ("uid", Auth_UID)
           & Dasyure_Log.Field ("object-id", To_String (ID))
           & Dasyure_Log.Field ("visibility", Visibility)
           & Dasyure_Log.Field ("scope", Scope)
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "uid,object-id,visibility,scope,retry");

      return Dasyure_HTTP_Response.Build
        ("application/json",
         With_Private_State
           (Status (Config, Note, Auth_UID),
            (if Store_As_Draft then "draft"
             elsif Scheduled_At /= "" then "scheduled"
             else "")));
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.status",
            Event   => "failed",
            Reason  => "status-create-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 4662,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field ("visibility", Visibility)
              & Dasyure_Log.Field ("scope", Scope)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Create_Status_Once;

   --  A status request is done once per identity (doc/spool-memory.md,
   --  "Every publication has a logical identity"): the Idempotency-Key
   --  header, scoped to the account, or one derived from the request.
   function Create_Status
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      package Idem renames Dasyure_C2S_Idempotency;
      use type Idem.Decision;
      Base : constant String := To_String (Config.Basedir);
      Generation : constant String := Dasyure_Spool_V2_Runtime.Generation;
      Key : constant String :=
        (if Is_Authenticated (Auth_UID)
         then Idem.Identity
           (Auth_UID,
            Dasyure_HTTP_Request.Header (Request, "Idempotency-Key"),
            "POST", "/api/v1/statuses", Payload,
            Config.C2S_Derived_Idempotency)
         else "");
      Decided : Idem.Decision;
      Made : Unbounded_String;
      Made_ID : Unbounded_String;
      Answer : Dasyure_HTTP_Response.Data;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      Idem.Reserve (Base, Generation, Auth_UID, Key, Decided, Made);
      case Decided is
         when Idem.In_Flight =>
            Answer := Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S429,
               "{""error"":""the same request is under way""}" & ASCII.LF,
               "application/json");
            Dasyure_HTTP_Response.Update_Header
              (Answer, "Retry-After", "30");
            return Answer;
         when Idem.Done =>
            declare
               Note : Dasyure_JSON.Value;
            begin
               if Dasyure_Storage.Get_Object
                 (Config, To_String (Made), Note)
               then
                  return Dasyure_HTTP_Response.Build
                    ("application/json", Status (Config, Note, Auth_UID));
               end if;
            end;
            --  What it made is gone: the request is done again.
            Idem.Abandon (Base, Generation, Auth_UID, Key);
            Idem.Reserve (Base, Generation, Auth_UID, Key, Decided, Made);
         when Idem.Fresh | Idem.No_Identity =>
            null;
      end case;
      Answer := Create_Status_Once
        (Request, Payload, Data, Config, Auth_UID, Made_ID);
      if Decided = Idem.Fresh then
         if Length (Made_ID) > 0 then
            Idem.Finish
              (Base, Generation, Auth_UID, Key, To_String (Made_ID),
               Long_Long_Integer
                 (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds));
         else
            Idem.Abandon (Base, Generation, Auth_UID, Key);
         end if;
      end if;
      return Answer;
   exception
      when others =>
         if Decided = Idem.Fresh then
            Idem.Abandon (Base, Generation, Auth_UID, Key);
         end if;
         raise;
   end Create_Status;

   function Poll_Vote_Post
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/polls/";
      Rest : constant String :=
        (if Path'Length > Prefix'Length
         then Path (Path'First + Prefix'Length .. Path'Last)
         else "");
      Slash : constant Natural := Ada.Strings.Fixed.Index (Rest, "/");
      Masto_ID : constant String :=
        (if Slash = 0 then Rest else Rest (Rest'First .. Slash - 1));
      Op_Rest : constant String :=
        (if Slash = 0 or else Slash = Rest'Last
         then ""
         else Rest (Slash + 1 .. Rest'Last));
      Op_Slash : constant Natural := Ada.Strings.Fixed.Index (Op_Rest, "/");
      Op : constant String :=
        (if Op_Slash = 0
         then Op_Rest
         else Op_Rest (Op_Rest'First .. Op_Slash - 1));
      MD5 : constant String := Masto_ID_MD5 (Masto_ID);
      Content_Type : constant String := Dasyure_HTTP_Request.Content_Type (Request);
      User : Dasyure_Storage.User;
      Question : Dasyure_JSON.Value;

      function ISO_Closed (Value : String) return Boolean is
      begin
         return Value /= "" and then Value < ISO_UTC (Ada.Calendar.Clock);
      exception
         when others =>
            return False;
      end ISO_Closed;

      function JSON_String_Array_Parameter (Name : String) return Dasyure_JSON.Value is
         Result : Dasyure_JSON.Value := Create_Array;
      begin
         if Dasyure_JSON.Kind (Data) = Dasyure_JSON.Object_Value
           and then Dasyure_JSON.Has_Field (Data, Name)
           and then Dasyure_JSON.Kind (Dasyure_JSON.Get (Data, Name))
             = Dasyure_JSON.Array_Value
         then
            return Dasyure_JSON.Get (Data, Name);
         elsif Dasyure_HTTP_In_Helpers.Is_Form_Content_Type
           (Content_Type)
         then
            declare
               Values : constant String :=
                 Dasyure_Form_Boundary.Parameters
                   (Payload, Name, ASCII.LF);
               Count : Natural := 0;
               Start : Positive := Values'First;
            begin
               if Values = "" then
                  return Dasyure_JSON.Create_Null;
               end if;

               for Ch of Values loop
                  if Ch = ASCII.LF then
                     Count := Count + 1;
                  end if;
               end loop;

               if Count = 0 and then not Ends_With (Name, "[]") then
                  return Dasyure_JSON.Create_Null;
               end if;

               while Start <= Values'Last loop
                  declare
                     Stop : Natural := Start;
                  begin
                     while Stop <= Values'Last
                       and then Values (Stop) /= ASCII.LF
                     loop
                        Stop := Stop + 1;
                     end loop;

                     Append (Result, Create (Values (Start .. Stop - 1)));

                     exit when Stop > Values'Last;
                     Start := Stop + 1;
                  end;
               end loop;

               return Result;
            end;
         end if;

         return Dasyure_JSON.Create_Null;
      end JSON_String_Array_Parameter;

      function Choice_Index (Value : Dasyure_JSON.Value) return Integer is
      begin
         if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
            return Integer'Value (String'(Dasyure_JSON.Get (Value)));
         elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Integer_Value then
            return Integer'(Dasyure_JSON.Get (Value));
         end if;

         return -1;
      exception
         when others =>
            return -1;
      end Choice_Index;
   begin
      if not Is_Authenticated (Auth_UID) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
      end if;

      if Masto_ID = "" or else MD5 = "" then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
      end if;

      if (not Dasyure_Storage.Get_Timeline_Object_By_MD5 (User, MD5, Question)
          and then not Dasyure_Storage.Get_Object_By_MD5
            (Config, MD5, Question))
        or else not May_Read (Config, Auth_UID, Question)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      declare
         ID : constant String := String_Field (Question, "id");
         Closed_Value : constant String := String_Field (Question, "closed");
         End_Time : constant String := String_Field (Question, "endTime");
         Is_Closed : constant Boolean :=
           ISO_Closed (Closed_Value) or else ISO_Closed (End_Time);
         Already_Voted : constant Boolean :=
           Dasyure_Queue.Question_Voted_By_User (Config, User, ID);
      begin

         if Is_Closed or else Already_Voted then
            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.poll",
               Event   => "vote-rejected",
               Reason  =>
                 (if Is_Closed then "poll-closed" else "already-voted"),
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 5399,
               Site    => "xulf-85cb3427-33e0-4805-a2e9-a01d13e04257",
               Extra   =>
                 Dasyure_Log.Field ("action", "submit-poll-vote")
                 & Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("poll-id", ID)
                 & Dasyure_Log.Field
                   ("closed", (if Is_Closed then "true" else "false"))
                 & Dasyure_Log.Field
                   ("already-voted",
                    (if Already_Voted then "true" else "false"))
                 & Dasyure_Log.Field ("accepted", "false")
                 & Dasyure_Log.Field ("retry", "false"),
               Required_Fields =>
                 "action,uid,poll-id,closed,already-voted,accepted,retry");
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
         end if;
      end;

      if Op = "votes" then
         declare
            Choices : Dasyure_JSON.Value := JSON_String_Array_Parameter ("choices[]");
         begin
            if Dasyure_JSON.Kind (Choices) /= Dasyure_JSON.Array_Value then
               Choices := JSON_String_Array_Parameter ("choices");
            end if;

            if Dasyure_JSON.Kind (Choices) = Dasyure_JSON.Array_Value then
               declare
                  Options : Dasyure_JSON.Value := Array_Field (Question, "oneOf");
                  ID : constant String := String_Field (Question, "id");
                  Choice_Array : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Choices);
               begin
                  if Length (Options) = 0 then
                     Options := Array_Field (Question, "anyOf");
                  end if;

                  if Length (Options) = 0 or else ID = "" then
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
                  end if;

                  declare
                     Option_Array : constant Dasyure_JSON.Value := Options;
                  begin
                     for Index in 1 .. Length (Choice_Array) loop
                        declare
                           Choice : constant Integer :=
                             Choice_Index (Get (Choice_Array, Index));
                           Option : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
                        begin
                           if Index > 1 then
                              delay 0.020;
                           end if;

                           if Choice >= 0
                             and then Choice + 1 <= Integer (Length (Option_Array))
                           then
                              Option := Get
                                (Option_Array, Positive (Choice + 1));

                              declare
                                 Name : constant String :=
                                   String_Field (Option, "name");
                              begin
                                 if Name /= "" then
                                    declare
                                       Vote : Dasyure_JSON.Value :=
                                          Dasyure_Queue.Msg_Note
                                           (Config,
                                            User,
                                            "",
                                            "public",
                                            ID,
                                            "",
                                            "",
                                            "");
                                    begin
                                       Dasyure_JSON.Set_Field (Vote, "name", Name);

                                       if not Dasyure_Storage.Add_Object
                                         (Config,
                                          Dasyure_Queue.Object_ID (Vote),
                                          Vote)
                                       then
                                          Dasyure_Log.Error_XULF
                                            (Context => "mastoapi.poll",
                                             Event   => "store-failed",
                                             Reason  =>
                                               "poll-vote-canonical-store-failed",
                                             File    =>
                                               "src/http/dasyure_mastoapi.adb",
                                             Line    => 4949,
                                             Extra   =>
                                               Dasyure_Log.Field
                                                 ("uid", Auth_UID)
                                               & Dasyure_Log.Field
                                                 ("object-id",
                                                  Dasyure_Queue.Object_ID
                                                    (Vote))
                                               & Dasyure_Log.Field
                                                 ("retry", "true"));
                                          return Dasyure_HTTP_Response.Acknowledge
                                            (Dasyure_HTTP_Messages.S500,
                                             "" & ASCII.LF,
                                             "application/json");
                                       end if;

                                       if not Dasyure_Storage.Enqueue_Message
                                         (User,
                                          Dasyure_Queue.Msg_Create
                                            (User, Vote))
                                       then
                                          Dasyure_Log.Error_XULF
                                            (Context => "mastoapi.poll",
                                             Event   => "enqueue-failed",
                                             Reason  => "poll-vote-enqueue-failed",
                                             File    =>
                                               "src/http/dasyure_mastoapi.adb",
                                             Line    => 4966,
                                             Extra   =>
                                               Dasyure_Log.Field
                                                 ("uid", Auth_UID)
                                               & Dasyure_Log.Field
                                                 ("object-id",
                                                  Dasyure_Queue.Object_ID
                                                    (Vote))
                                               & Dasyure_Log.Field
                                                 ("retry", "true"));
                                          return Dasyure_HTTP_Response.Acknowledge
                                            (Dasyure_HTTP_Messages.S500,
                                             "" & ASCII.LF,
                                             "application/json");
                                       end if;
                                    end;
                                 end if;
                              end;
                           end if;
                        end;
                     end loop;

                     return Dasyure_HTTP_Response.Build
                       ("application/json",
                        Poll
                          (Config,
                           Question,
                           To_String (User.Actor),
                           True));
                  end;
               end;
            end if;
         end;
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.poll",
            Event   => "failed",
            Reason  => "poll-vote-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 4994,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Poll_Vote_Post;

   function Status_Update_Put
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Path : constant String := Strip_Query (URI);
      Prefix : constant String := "/api/v1/statuses/";
      Masto_ID : constant String :=
        Path (Path'First + Prefix'Length .. Path'Last);
      MD5 : constant String := Masto_ID_MD5 (Masto_ID);
      User : Dasyure_Storage.User;
      Msg : Dasyure_JSON.Value;
      Content : constant String :=
        Post_Parameter (Request, Payload, Data, "status");
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if Masto_ID = "" or else MD5 = "" then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_String_Helpers.Within_Status_Limit
        (Post_Parameter (Request, Payload, Data, "spoiler_text"), Content)
      then
         return Too_Long;
      end if;

      --  Owner edits are based exclusively on the canonical object.  The
      --  materialized timeline is a projection, never an editing source.
      if not Dasyure_Storage.Get_Object_By_MD5 (Config, MD5, Msg)
        or else Is_Tombstone (Msg)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      if not Is_Own_Status (User, Msg) then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      Msg := Dasyure_Queue.Msg_Update_Note_Content
        (Config, User, Msg, Content);
      --  The title of a post in a community is its content warning, as
      --  when it was written.
      if String_Field (Msg, "type") = "Page" then
         Dasyure_Queue.Set_Content_Warning
           (Msg, Post_Parameter (Request, Payload, Data, "spoiler_text"));
      end if;
      if not Fits_Storage (Msg) then
         return Too_Long;
      end if;

      declare
         ID : constant String := String_Field (Msg, "id");
         Is_Draft : constant Boolean :=
           ID /= "" and then Dasyure_Storage.Is_Draft_Object (User, ID);
         Is_Scheduled : constant Boolean :=
           ID /= ""
           and then Dasyure_Storage.Is_Scheduled_Object (User, ID);
      begin
         if ID = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         if Is_Draft then
            if not Dasyure_Storage.Store_Draft_Object
              (Config, User, ID, Msg)
            then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
            end if;
         elsif Is_Scheduled then
            if not Dasyure_Storage.Schedule_Object
              (Config, User, ID, Msg)
            then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
            end if;
         elsif not Dasyure_Queue.Enqueue_Note_Activity
           (Config, User, Msg, "Update")
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json",
            With_Private_State
              (Status (Config, Msg, Auth_UID),
               (if Is_Draft then "draft"
                elsif Is_Scheduled then "scheduled"
                else "")));
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.status",
            Event   => "update-failed",
            Reason  => "status-update-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 5089,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field ("masto-id", Masto_ID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Status_Update_Put;

   function Static_Name_OK (Name : String) return Boolean is
   begin
      return Dasyure_Path_Safety_Helpers.Is_Safe_Static_Name (Name);
   end Static_Name_OK;

   function Static_Path
     (User : Dasyure_Storage.User;
      Name : String) return String
   is
   begin
      return
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (User.Basedir), "static"),
           Name);
   end Static_Path;

   function Static_Meta_Path
     (User : Dasyure_Storage.User;
      Name : String) return String
   is
   begin
      return Static_Path (User, Name & ".txt");
   end Static_Meta_Path;

   function Media_Response
     (User        : Dasyure_Storage.User;
      Media_ID    : String;
      Description : String;
      Content_Type : String := "") return Dasyure_HTTP_Response.Data
   is
      URL : constant String := To_String (User.Actor) & "/s/" & Media_ID;
      Lower_Content_Type : constant String := Lower (Content_Type);
      -- Falls back to the canonical extension table (not a hand-picked
      -- .mp4/.mp3/.webm list) when the client didn't declare a usable
      -- Content-Type, so this stays in sync with whatever extensions
      -- Dasyure_String_Helpers.Media_Type_By_Ext recognizes.
      Fallback_Mime : constant String :=
        Dasyure_String_Helpers.Media_Type_By_Ext (Media_ID);
      Kind : constant String :=
        (if Lower_Content_Type = "video/webm"
         or else Starts_With (Lower_Content_Type, "video/webm;")
         or else Lower_Content_Type = "audio/webm"
         or else Starts_With (Lower_Content_Type, "audio/webm;")
         then "gifv"
         elsif Starts_With (Lower_Content_Type, "video/")
         then "video"
         elsif Starts_With (Lower_Content_Type, "audio/")
         then "audio"
         elsif Starts_With (Lower_Content_Type, "image/")
         then "image"
         elsif Fallback_Mime = "video/webm"
         then "gifv"
         elsif Starts_With (Fallback_Mime, "video/")
         then "video"
         elsif Starts_With (Fallback_Mime, "audio/")
         then "audio"
         elsif Starts_With (Fallback_Mime, "image/")
         then "image"
         else "image");
   begin
      return Dasyure_HTTP_Response.Build
        ("application/json",
         "{""id"":"
         & JSON_String (Media_ID)
         & ",""type"":"
         & JSON_String (Kind)
         & ",""url"":"
         & JSON_String (URL)
         & ",""preview_url"":"
         & JSON_String (URL)
         & ",""remote_url"":"
         & JSON_String (URL)
         & ",""description"":"
         & JSON_String (Description)
         & "}");
   end Media_Response;

   function Filename_Extension (Filename : String) return String is
   begin
      return Dasyure_Content_Type_Helpers.Safe_Extension_From_Filename
        (Filename);
   end Filename_Extension;

   function Uploaded_Field_Name
     (Item : Dasyure_HTTP_Request.Data; Name : String) return String
     renames Dasyure_HTTP_Request.Uploaded_Field_Name;
   function Uploaded_Field_Path
     (Item : Dasyure_HTTP_Request.Data; Name : String) return String
     renames Dasyure_HTTP_Request.Uploaded_Field_Path;
   function Uploaded_Field_Content_Type
     (Item : Dasyure_HTTP_Request.Data; Name : String) return String
     renames Dasyure_HTTP_Request.Uploaded_Field_Content_Type;

   function Stored_File_Size_Safe
     (Path : String;
      Max  : Natural) return Boolean
   is
      Size : Ada.Directories.File_Size;
   begin
      if Path = "" or else not Dasyure_FS.Exists (Path) then
         return False;
      end if;

      Size := Dasyure_FS.Size (Path);
      return Size > 0 and then Size <= Ada.Directories.File_Size (Max);
   exception
      when others =>
         return False;
   end Stored_File_Size_Safe;

   function Upload_Data_Size_Safe
     (Source  : String;
      Content : String;
      Max     : Natural) return Boolean
   is
   begin
      if Source /= "" then
         return Stored_File_Size_Safe (Source, Max);
      end if;

      return Dasyure_Form_Helpers.Is_Upload_Size_Safe
        (Content'Length, Max);
   end Upload_Data_Size_Safe;

   function Profile_Upload_Safe
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Name    : String;
      Max     : Natural) return Boolean
   is
      Uploaded_Name : constant String := Uploaded_Field_Name (Request, Name);
      Source : constant String := Uploaded_Field_Path (Request, Name);
   begin
      if Uploaded_Name /= "" or else Source /= "" then
         return Uploaded_Name /= ""
           and then Source /= ""
           and then Dasyure_Form_Helpers.Is_Image_Filename_Safe
             (Uploaded_Name)
           and then Stored_File_Size_Safe (Source, Max);
      end if;

      declare
         Boundary : constant String :=
           Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
         Filename : constant String :=
           Multipart_Filename (Payload, Boundary, Name);
         Payload_Size : constant Natural :=
           (if Boundary /= "" and then Filename /= ""
            then Multipart_Field_Size (Payload, Boundary, Name)
            else 0);
      begin
         return Filename /= ""
           and then Dasyure_Form_Helpers.Is_Image_Filename_Safe (Filename)
           and then Dasyure_Form_Helpers.Is_Upload_Size_Safe
             (Payload_Size, Max);
      end;
   end Profile_Upload_Safe;

   function Copy_Upload_File (Source, Target : String) return Boolean is
   begin
      if Source = "" or else not Dasyure_FS.Exists (Source) then
         return False;
      end if;

      Dasyure_FS.Create_Path
        (Ada.Directories.Containing_Directory (Target));
      Dasyure_FS.Copy_File (Source, Target);
      return True;
   exception
      when others =>
         return False;
   end Copy_Upload_File;

   function Metadata_Text (Value : String) return String is
      Last : Natural := Value'Last;
   begin
      while Last >= Value'First
        and then (Value (Last) = ASCII.CR or else Value (Last) = ASCII.LF)
      loop
         Last := Last - 1;
      end loop;

      if Last < Value'First then
         return "" & ASCII.LF;
      end if;

      return Value (Value'First .. Last) & ASCII.LF;
   end Metadata_Text;

   function Patch_Parameter_Exists
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value;
      Name    : String) return Boolean
   is
      Boundary : constant String :=
        Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
   begin
      if Dasyure_JSON.Kind (JSON) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (JSON, Name)
      then
         return True;
      end if;

      declare
         Params : constant Dasyure_HTTP_Parameters.List :=
           Dasyure_HTTP_Request.Parameters (Request);
      begin
         if Dasyure_HTTP_Parameters.Exist (Params, Name) then
            return True;
         end if;
      end;

      if Boundary /= "" then
         --  File parts have already been streamed by AWS into the upload
         --  directory.  Recognize them from the attachment metadata without
         --  rescanning the binary multipart body.  The raw-body fallback is
         --  retained only for callers which actually supplied one.
         return Uploaded_Field_Name (Request, Name) /= ""
           or else (Payload /= ""
                    and then Multipart_Header (Payload, Boundary, Name) /= "");
      end if;

      return Dasyure_Form_Boundary.Parameter_Exists (Payload, Name);
   exception
      when others =>
         return False;
   end Patch_Parameter_Exists;

   function Patch_Parameter
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value;
      Name    : String) return String
   is
      use Dasyure_JSON;
      Boundary : constant String :=
        Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
   begin
      if Dasyure_JSON.Kind (JSON) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (JSON,
        Name)
      then
         declare
            Value : constant Dasyure_JSON.Value := Dasyure_JSON.Get (JSON, Name);
         begin
            if Dasyure_JSON.Kind (Value) = Dasyure_JSON.String_Value then
               return String'(Dasyure_JSON.Get (Value));
            elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Boolean_Value then
               return (if Boolean'(Dasyure_JSON.Get (Value)) then "true" else "false");
            elsif Dasyure_JSON.Kind (Value) = Dasyure_JSON.Integer_Value then
               return Integer_Image (Long_Long_Integer (Integer'(Dasyure_JSON.Get (Value))));
            end if;
         end;
      end if;

      declare
         Params : constant Dasyure_HTTP_Parameters.List :=
           Dasyure_HTTP_Request.Parameters (Request);
      begin
         if Dasyure_HTTP_Parameters.Exist (Params, Name) then
            return Dasyure_HTTP_Parameters.Get (Params, Name);
         end if;
      end;

      if Boundary /= "" then
         if Payload /= ""
           and then Multipart_Header (Payload, Boundary, Name) /= ""
         then
            return Multipart_Field (Payload, Boundary, Name);
         end if;

         return "";
      end if;

      return Dasyure_Form_Boundary.Parameter (Payload, Name);
   exception
      when others =>
         return "";
   end Patch_Parameter;

   function Field_Attributes_Metadata
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      JSON    : Dasyure_JSON.Value) return String
   is
      Result : Unbounded_String;
   begin
      for Index in 0 .. 31 loop
         declare
            Prefix : constant String :=
              "fields_attributes["
              & Integer_Image (Long_Long_Integer (Index))
              & "]";
            Name_Key : constant String := Prefix & "[name]";
            Value_Key : constant String := Prefix & "[value]";
            Field_Name : constant String :=
              Patch_Parameter (Request, Payload, JSON, Name_Key);
            Field_Value : constant String :=
              Patch_Parameter (Request, Payload, JSON, Value_Key);
         begin
            if Field_Name /= "" then
               if Length (Result) > 0 then
                  Append (Result, ASCII.LF);
               end if;

               Append (Result, Field_Name & "=" & Field_Value);
            end if;
         end;
      end loop;

      return To_String (Result);
   end Field_Attributes_Metadata;

   function Store_Profile_Image
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      User    : Dasyure_Storage.User;
      Name    : String) return String
   is
      Boundary : constant String :=
        Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
      Uploaded_Name : constant String := Uploaded_Field_Name (Request, Name);
      Filename : constant String :=
        (if Uploaded_Name /= ""
         then Uploaded_Name
         else Multipart_Filename (Payload, Boundary, Name));
      Source   : constant String := Uploaded_Field_Path (Request, Name);
      Payload_Bounds : constant Multipart_Field_Bounds :=
        (if Source = "" and then Boundary /= "" and then Filename /= ""
         then Multipart_Field_Range (Payload, Boundary, Name)
         else (Found => False, First | Last => 0));
      Payload_Size : constant Natural :=
        (if Payload_Bounds.Found
         then Payload_Bounds.Last - Payload_Bounds.First + 1
         else 0);
      Ext      : constant String :=
        (if Filename = "" or else Filename = Name
         then ".jpg"
         else Filename_Extension (Filename));
      Image_ID : constant String :=
        Random_String (Name) & (if Ext = "" then ".jpg" else Ext);
      Target   : constant String := Static_Path (User, Image_ID);
   begin
      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.profile_image",
         Event   => "upload",
         Reason  => "profile-image-field-present",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 5367,
         Site    => "xulf-622715ca-67c3-4c32-86cd-7d608e451e04",
         Extra   =>
           Dasyure_Log.Field ("field", Name)
           & Dasyure_Log.Field
             ("filename", (if Filename = "" then "n/a" else Filename))
           & Dasyure_Log.Field
             ("source", (if Source = "" then "payload" else "attachment"))
           & Dasyure_Log.Field
             ("multipart", Boolean'Image (Boundary /= ""))
           & Dasyure_Log.Field
             ("boundary-present", Boolean'Image (Boundary /= ""))
           & Dasyure_Log.Field ("target-path", Target),
         Required_Fields =>
           "field,filename,source,multipart,boundary-present,target-path");

         if Filename = ""
           or else
             not Dasyure_Form_Helpers.Is_Image_Filename_Safe (Filename)
           or else
             (if Source /= ""
              then not Stored_File_Size_Safe
                (Source, Dasyure_Form_Helpers.Max_Profile_Image_Bytes)
              else not Payload_Bounds.Found
                or else not Dasyure_Form_Helpers.Is_Upload_Size_Safe
                  (Payload_Size,
                   Dasyure_Form_Helpers.Max_Profile_Image_Bytes))
         then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.profile",
               Event   => "upload-rejected",
               Reason  => "profile-image-upload-unsafe",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 5482,
               Extra   =>
                 Dasyure_Log.Field ("uid", To_String (User.UID))
                 & Dasyure_Log.Field ("field", Name)
                 & Dasyure_Log.Field ("filename", Filename)
                 & Dasyure_Log.Field ("retry", "false"));
            return "";
         end if;

         if Source /= "" then
            if not Copy_Upload_File (Source, Target) then
               return "";
            end if;
         else
            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.profile_image",
               Event   => "payload",
               Reason  => "profile-image-payload-extracted",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 5425,
               Site    => "xulf-88830c4b-d15d-4725-982f-e8991ce81382",
               Extra   =>
                 Dasyure_Log.Field ("field", Name)
                 & Dasyure_Log.Field ("payload-bytes", Payload_Size)
                 & Dasyure_Log.Field ("target-path", Target)
                 & Dasyure_Log.Field
                   ("multipart", Boolean'Image (Boundary /= "")),
               Required_Fields =>
                 "field,payload-bytes,target-path,multipart");

            if not Payload_Bounds.Found
              or else not Write_Raw_File_Range
                (Target,
                 Payload,
                 Payload_Bounds.First,
                 Payload_Bounds.Last)
            then
               return "";
            end if;
         end if;

      return To_String (User.Actor) & "/s/" & Image_ID;
   end Store_Profile_Image;

   function Profile_Image_Upload_Exists
     (Request : Dasyure_HTTP_Request.Data;
      Payload : String;
      Name    : String) return Boolean
   is
      Uploaded_Name : constant String := Uploaded_Field_Name (Request, Name);
   begin
      if Is_Present (Uploaded_Name) then
         return True;
      end if;

      declare
         Boundary : constant String :=
           Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
      begin
         return Is_Present (Multipart_Filename (Payload, Boundary, Name));
      end;
   end Profile_Image_Upload_Exists;

   function Create_Media
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      declare
         Boundary : constant String :=
           Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
         Uploaded_Name : constant String :=
           (if Boundary /= ""
            then Uploaded_Field_Name (Request, "file")
            else "");
         Filename : constant String :=
           (if Uploaded_Name /= ""
            then Uploaded_Name
            else Multipart_Filename (Payload, Boundary, "file"));
         Description : constant String :=
           (if Boundary /= ""
            then Dasyure_HTTP_Request.Parameter (Request, "description")
            else Post_Parameter (Request, Payload, Data, "description"));
         Upload_Path : constant String :=
           (if Boundary /= "" then Uploaded_Field_Path (Request, "file") else "");
         Upload_Content_Type : constant String :=
           (if Boundary /= ""
            then Uploaded_Field_Content_Type (Request, "file")
            else "");
         File_Content : constant String :=
           (if Boundary /= ""
            and then Upload_Path = ""
            then Multipart_Field (Payload, Boundary, "file")
            else "");
      begin
         if Filename = "" then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "application/json");
         end if;

         if not Dasyure_Form_Helpers.Is_Status_Media_Filename_Safe
             (Filename)
           or else not Upload_Data_Size_Safe
             (Upload_Path,
              File_Content,
              Dasyure_Form_Helpers.Max_Media_Bytes)
           or else not Dasyure_Form_Helpers.Is_Text_Safe
             (Description,
              Dasyure_Form_Helpers.Max_Bio_Length,
              Allow_Line_Breaks => True)
         then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.media",
               Event   => "upload-rejected",
               Reason  => "media-upload-unsafe",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 5594,
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("filename", Filename)
                 & Dasyure_Log.Field ("retry", "false"));
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "application/json");
         end if;

         declare
            Media_ID : constant String :=
              "post-" & Random_String ("media") & Filename_Extension (Filename);
            Target_Path : constant String := Static_Path (User, Media_ID);
            Stored : Boolean := False;
            Image_Result : Dasyure_Image_Optimizer.Optimization_Result;
            Optimization_Path : constant String :=
              (if Upload_Path /= "" then Upload_Path else Target_Path);
         begin
            if not Static_Name_OK (Media_ID) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
            end if;

            if Upload_Path = "" then
               Stored := Write_Raw_File (Target_Path, File_Content);
               if not Stored then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
               end if;
            end if;

            Image_Result := Dasyure_Image_Optimizer.Optimize_In_Place
              (Optimization_Path, Filename);
            if not Dasyure_Image_Optimizer.Accepted (Image_Result) then
               if Upload_Path = "" then
                  declare
                     Removed : constant Boolean := Dasyure_FS.Delete_File_Under
                       (Ada.Directories.Containing_Directory (Target_Path),
                        Target_Path);
                     pragma Unreferenced (Removed);
                  begin
                     null;
                  end;
               end if;

               Dasyure_Log.Error_XULF
                 (Context => "mastoapi.media",
                  Event   => "upload-rejected",
                  Reason  => "image-optimization-rejected",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1,
                  Site    => "xulf-e0dd670f-2335-4bf0-81ef-a834604dccf5",
                  Extra   =>
                    Dasyure_Log.Field ("uid", Auth_UID)
                    & Dasyure_Log.Field ("media-id", Media_ID)
                    & Dasyure_Log.Field ("filename", Filename)
                    & Dasyure_Log.Field
                      ("optimizer-status",
                       Dasyure_Image_Optimizer.Optimization_Status'Image
                         (Image_Result.Status))
                    & Dasyure_Log.Field ("filename-preserved", "true")
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields =>
                    "uid,media-id,filename,optimizer-status,"
                    & "filename-preserved,retry");

               return Dasyure_HTTP_Response.Acknowledge
                 ((if Image_Result.Status =
                        Dasyure_Image_Optimizer.Processing_Failed
                   then Dasyure_HTTP_Messages.S500
                   else Dasyure_HTTP_Messages.S400),
                  "" & ASCII.LF,
                  "application/json");
            end if;

            if Upload_Path /= "" then
               Stored := Copy_Upload_File (Upload_Path, Target_Path);
            end if;

            if not Stored
              or else not Write_Raw_File
                (Static_Meta_Path (User, Media_ID), Metadata_Text (Description))
            then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
            end if;

            return Media_Response
              (User, Media_ID, Description, Upload_Content_Type);
         end;
      end;
   end Create_Media;

   function Update_Credentials
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID) then
         return HTML_Unauthorized;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Unauthorized;
      end if;

      declare
         Path : constant String :=
           Ada.Directories.Compose (To_String (User.Basedir), "user.json");

         function Profile_Fields_Provided return Boolean is
            Boundary : constant String :=
              Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request));
         begin
            --  A multipart profile update can contain several megabytes of
            --  image data. Detect the metadata family with one bounded-name
            --  lookup instead of scanning the complete payload 64 times.
            if Boundary /= "" and then Payload /= "" then
               return Ada.Strings.Fixed.Index
                 (Payload, "name=""fields_attributes[") /= 0;
            end if;

            for Index in 0 .. 31 loop
               declare
                  Prefix : constant String :=
                    "fields_attributes["
                    & Integer_Image (Long_Long_Integer (Index))
                    & "]";
               begin
                  if Patch_Parameter_Exists
                    (Request, Payload, Data, Prefix & "[name]")
                    or else Patch_Parameter_Exists
                      (Request, Payload, Data, Prefix & "[value]")
                  then
                     return True;
                  end if;
               end;
            end loop;

            return False;
         end Profile_Fields_Provided;

         Old_JSON : constant Dasyure_JSON.Value := Read (Read_File (Path));
         User_JSON : Dasyure_JSON.Value := Read (Read_File (Path));
         Metadata_Provided : constant Boolean := Profile_Fields_Provided;
         Metadata : constant String :=
           (if Metadata_Provided
            then Field_Attributes_Metadata (Request, Payload, Data)
            else "");
         Avatar_Upload : constant Boolean :=
           Profile_Image_Upload_Exists (Request, Payload, "avatar");
         Header_Upload : constant Boolean :=
           Profile_Image_Upload_Exists (Request, Payload, "header");
         Avatar_URL : Unbounded_String;
         Header_URL : Unbounded_String;

         function Profile_Input_Safe return Boolean is
         begin
            if Patch_Parameter_Exists (Request, Payload, Data, "display_name")
              and then not Dasyure_Form_Helpers.Is_Display_Name_Safe
                (Patch_Parameter (Request, Payload, Data, "display_name"))
            then
               return False;
            end if;

            if Patch_Parameter_Exists (Request, Payload, Data, "note")
              and then not Dasyure_Form_Helpers.Is_Bio_Safe
                (Patch_Parameter (Request, Payload, Data, "note"))
            then
               return False;
            end if;

            if Patch_Parameter_Exists (Request, Payload, Data, "avatar")
              and then not Avatar_Upload
              and then not Dasyure_Form_Helpers.Is_Profile_URL_Safe
                (Patch_Parameter (Request, Payload, Data, "avatar"))
            then
               return False;
            end if;

            if Patch_Parameter_Exists (Request, Payload, Data, "header")
              and then not Header_Upload
              and then not Dasyure_Form_Helpers.Is_Profile_URL_Safe
                (Patch_Parameter (Request, Payload, Data, "header"))
            then
               return False;
            end if;

            if Metadata_Provided
              and then not Dasyure_Form_Helpers.Is_Metadata_Block_Safe
                (Metadata)
            then
               return False;
            end if;

            if Metadata_Provided then
               for Index in 0 .. 31 loop
                  declare
                     Prefix : constant String :=
                       "fields_attributes["
                       & Integer_Image (Long_Long_Integer (Index))
                       & "]";
                     Name_Key : constant String := Prefix & "[name]";
                     Value_Key : constant String := Prefix & "[value]";
                  begin
                     if Patch_Parameter_Exists
                          (Request, Payload, Data, Name_Key)
                       and then
                         not Dasyure_Form_Helpers.Is_Metadata_Name_Safe
                           (Patch_Parameter
                              (Request, Payload, Data, Name_Key))
                     then
                        return False;
                     end if;

                     if Patch_Parameter_Exists
                          (Request, Payload, Data, Value_Key)
                       and then
                         not Dasyure_Form_Helpers.Is_Metadata_Value_Safe
                           (Patch_Parameter
                              (Request, Payload, Data, Value_Key))
                     then
                        return False;
                     end if;
                  end;
               end loop;
            end if;

            if Avatar_Upload
              and then not Profile_Upload_Safe
                (Request,
                 Payload,
                 "avatar",
                 Dasyure_Form_Helpers.Max_Profile_Image_Bytes)
            then
               return False;
            end if;

            if Header_Upload
              and then not Profile_Upload_Safe
                (Request,
                 Payload,
                 "header",
                 Dasyure_Form_Helpers.Max_Profile_Image_Bytes)
            then
               return False;
            end if;

            return True;
         end Profile_Input_Safe;

         procedure Set_String_Param (Param, Field : String) is
         begin
            if Patch_Parameter_Exists (Request, Payload, Data, Param) then
               Dasyure_JSON.Set_Field (User_JSON, Field, Patch_Parameter (Request, Payload, Data,
                 Param));
            end if;
         end Set_String_Param;

         procedure Set_Boolean_Param (Param, Field : String) is
            Value : constant String :=
              Patch_Parameter (Request, Payload, Data, Param);
         begin
            if Patch_Parameter_Exists (Request, Payload, Data, Param) then
               Dasyure_JSON.Set_Field (User_JSON, Field, Value = "true" or else Value = "1");
            end if;
         end Set_Boolean_Param;

         function Changed_String (Field : String) return Boolean is
         begin
            return String_Field (Old_JSON, Field)
              /= String_Field (User_JSON, Field);
         end Changed_String;

         function Should_Publish return Boolean is
         begin
            return Changed_String ("header")
              or else Changed_String ("avatar")
              or else Changed_String ("name")
              or else Changed_String ("bio")
              or else Changed_String ("alias")
              or else Changed_String ("alias_raw")
              or else Changed_String ("metadata")
              or else Changed_String ("latitude")
              or else Changed_String ("longitude");
         end Should_Publish;
      begin
         if Dasyure_JSON.Kind (Old_JSON) /= Dasyure_JSON.Object_Value
           or else Dasyure_JSON.Kind (User_JSON) /= Dasyure_JSON.Object_Value
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         if not Profile_Input_Safe then
            Dasyure_Log.Error_XULF
              (Context => "mastoapi.update_credentials",
               Event   => "rejected",
               Reason  => "unsafe-input",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 5835,
               Site    => "xulf-ed8694a0-531a-4770-adc1-3ecb7839e56e",
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("retry", "false"));
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "application/json");
         end if;

         if Avatar_Upload then
            Avatar_URL := To_Unbounded_String
              (Store_Profile_Image (Request, Payload, User, "avatar"));
            if Avatar_URL = Null_Unbounded_String then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "application/json");
            end if;
         end if;

         if Header_Upload then
            Header_URL := To_Unbounded_String
              (Store_Profile_Image (Request, Payload, User, "header"));
            if Header_URL = Null_Unbounded_String then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S400, "" & ASCII.LF, "application/json");
            end if;
         end if;

         Set_String_Param ("display_name", "name");
         Set_String_Param ("note", "bio");
         Set_Boolean_Param ("bot", "bot");
         Set_Boolean_Param ("locked", "approve_followers");

         if Patch_Parameter_Exists
           (Request, Payload, Data, "source[sensitive]")
         then
            Dasyure_JSON.Set_Field (User_JSON, "cw",
               (if Patch_Parameter
                   (Request, Payload, Data, "source[sensitive]") = "true"
                then "open"
                else ""));
         end if;

         if Patch_Parameter_Exists
           (Request, Payload, Data, "source[privacy]")
         then
            Dasyure_JSON.Set_Field (User_JSON, "private",
               Patch_Parameter
                 (Request, Payload, Data, "source[privacy]") = "private");
         end if;

         if Metadata_Provided then
            Dasyure_JSON.Set_Field (User_JSON, "metadata", Metadata);
         end if;

         if Avatar_URL /= Null_Unbounded_String then
            Dasyure_JSON.Set_Field (User_JSON, "avatar", To_String (Avatar_URL));
         elsif Patch_Parameter_Exists (Request, Payload, Data, "avatar") then
            Dasyure_JSON.Set_Field (User_JSON, "avatar", Patch_Parameter (Request, Payload, Data,
              "avatar"));
         end if;

         if Header_URL /= Null_Unbounded_String then
            Dasyure_JSON.Set_Field (User_JSON, "header", To_String (Header_URL));
         elsif Patch_Parameter_Exists (Request, Payload, Data, "header") then
            Dasyure_JSON.Set_Field (User_JSON, "header", Patch_Parameter (Request, Payload, Data,
              "header"));
         end if;

         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.update_credentials",
            Event   => "write",
            Reason  => "profile-update-request",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 5802,
            Site    => "xulf-c40743ca-d681-4cd4-9251-e2ba40e81dd5",
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("display-name-present",
                 Boolean'Image
                   (Patch_Parameter_Exists
                      (Request, Payload, Data, "display_name")))
              & Dasyure_Log.Field
                ("note-present",
                 Boolean'Image
                   (Patch_Parameter_Exists (Request, Payload, Data, "note")))
              & Dasyure_Log.Field
                ("metadata-present", Boolean'Image (Metadata_Provided))
              & Dasyure_Log.Field
                ("multipart",
                 Boolean'Image
                   (Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request)) /= ""))
              & Dasyure_Log.Field
                ("content-type", Dasyure_HTTP_Request.Content_Type (Request))
              & Dasyure_Log.Field ("payload-bytes", Payload'Length),
            Required_Fields =>
              "uid,display-name-present,note-present,metadata-present,"
              & "multipart,content-type,payload-bytes");

         if not Dasyure_Storage.Save_User_Changes
           (User, Old_JSON, User_JSON)
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
         end if;

         if Should_Publish then
            declare
               Updated_User : Dasyure_Storage.User;
            begin
               if Dasyure_Storage.Open_User
                 (Config, Auth_UID, Updated_User)
               then
                  if not Dasyure_Queue.Enqueue_Actor_Update
                    (Config, Updated_User)
                  then
                     Dasyure_Log.Error_XULF
                       (Context => "mastoapi.update_credentials",
                        Event   => "enqueue-failed",
                        Reason  => "actor-update-enqueue-failed",
                        File    => "src/http/dasyure_mastoapi.adb",
                        Line    => 5951,
                        Extra   =>
                          Dasyure_Log.Field ("uid", Auth_UID)
                          & Dasyure_Log.Field ("retry", "true"));
                  end if;

                  if not Dasyure_Storage.Enqueue_Verify_Links (Updated_User) then
                     Dasyure_Log.Error_XULF
                       (Context => "mastoapi.update_credentials",
                        Event   => "enqueue-failed",
                        Reason  => "verify-links-enqueue-failed",
                        File    => "src/http/dasyure_mastoapi.adb",
                        Line    => 5956,
                        Extra   =>
                          Dasyure_Log.Field ("uid", Auth_UID)
                          & Dasyure_Log.Field ("retry", "true"));
                  end if;
               end if;
            end;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Credentials (Config, Auth_UID));
      end;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.update_credentials",
            Event   => "failed",
            Reason  => "update-credentials-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 5968,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Update_Credentials;

   Max_Characters_Image : constant String :=
     Ada.Strings.Fixed.Trim
       (Integer'Image (Dasyure_String_Helpers.Max_Status_Characters),
        Ada.Strings.Both);

   function Instance
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      Host  : constant String := To_String (Config.Host);
      Title : constant String :=
        (if To_String (Config.Title) /= "" then To_String (Config.Title) else Host);
      Short : constant String :=
        (if To_String (Config.Short_Description) /= ""
         then To_String (Config.Short_Description)
         else Host);
      Email : constant String :=
        (if To_String (Config.Admin_Email) /= ""
         then To_String (Config.Admin_Email)
         else "admin@localhost");
      Thumb : constant String :=
        To_String (Config.Baseurl) & "/static/dasyure/emblem.png";
      Contact : constant String :=
        (if To_String (Config.Admin_Account) /= ""
         then Local_Account (Config, To_String (Config.Admin_Account))
         else "");
   begin
      return
        "{""uri"":"
        & JSON_String (Host)
        & ",""domain"":"
        & JSON_String (Host)
        & ",""title"":"
        & JSON_String (Title)
        & ",""version"":"
        & JSON_String
          ("4.0.0 (compatible; "
           & Dasyure_Version.Product_Name & " "
           & Dasyure_Version.Full_Version
           & ")")
        & ",""source_url"":"
        & JSON_String (Dasyure_Version.Repository)
        & ",""description"":"
        & JSON_String (Host)
        & ",""short_description"":"
        & JSON_String (Short)
        & ",""thumbnail"":"
        & JSON_String (Thumb)
        & ",""email"":"
        & JSON_String (Email)
        & ",""rules"":[],""languages"":[""en""],"
        -- No WebSocket streaming is implemented (Dasyure_HTTP_Strict
        -- rejects Upgrade: websocket outright); advertise that honestly
        -- rather than a wss:// URL nothing answers on.
        & """urls"":{""streaming_api"":"
        & JSON_String ("")
        & "},""stats"":{""user_count"":0,""status_count"":0,""domain_count"":0},"
        & """registrations"":false,""approval_required"":false,"
        & """invites_enabled"":false,"
        & """configuration"":{"
        & """statuses"":{""characters_reserved_per_url"":32,"
        & """max_characters"":" & Max_Characters_Image
        & ",""max_media_attachments"":4},"
        & """accounts"":{""max_featured_tags"":0},"
        & """media_attachments"":{""image_matrix_limit"":33177600,"
        & """image_size_limit"":16777216,"
        & """video_frame_rate_limit"":120,"
        & """video_matrix_limit"":8294400,"
        & """video_size_limit"":103809024,"
        & """supported_mime_types"":[""image/jpeg"",""image/png"","
        & """image/gif"",""image/webp"",""video/mp4"",""video/webm"","
        & """audio/mpeg""]},"
        & """polls"":{""max_characters_per_option"":50,"
        & """max_expiration"":2629746,""max_options"":8,"
        & """min_expiration"":300},"
        & """reactions"":{""max_reactions"":50}}"
        & (if Contact /= "" then ",""contact_account"":" & Contact else "")
        & "}";
   end Instance;

   --  The same server as /api/v1/instance, in the shape Mastodon 4 gives
   --  it: Elk and Phanpy read this one once signed in.
   function Instance_V2
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      Host  : constant String := To_String (Config.Host);
      Title : constant String :=
        (if To_String (Config.Title) /= "" then To_String (Config.Title) else Host);
      Short : constant String :=
        (if To_String (Config.Short_Description) /= ""
         then To_String (Config.Short_Description)
         else Host);
      Email : constant String :=
        (if To_String (Config.Admin_Email) /= ""
         then To_String (Config.Admin_Email)
         else "admin@localhost");
      Contact : constant String :=
        (if To_String (Config.Admin_Account) /= ""
         then Local_Account (Config, To_String (Config.Admin_Account))
         else "");
   begin
      return
        "{""domain"":"
        & JSON_String (Host)
        & ",""title"":"
        & JSON_String (Title)
        & ",""version"":"
        & JSON_String
          ("4.0.0 (compatible; "
           & Dasyure_Version.Product_Name & " "
           & Dasyure_Version.Full_Version
           & ")")
        & ",""source_url"":"
        & JSON_String (Dasyure_Version.Repository)
        & ",""description"":"
        & JSON_String (Short)
        & ",""usage"":{""users"":{""active_month"":0}},"
        & """thumbnail"":{""url"":"
        & JSON_String
          (To_String (Config.Baseurl) & "/static/dasyure/emblem.png")
        & "},""languages"":[""en""],"
        & """configuration"":{"
        & """urls"":{""streaming"":null},"
        & """vapid"":{""public_key"":"
        & JSON_String (To_String (Config.VKey))
        & "},"
        & """accounts"":{""max_featured_tags"":0,""max_pinned_statuses"":5},"
        & """statuses"":{""max_characters"":" & Max_Characters_Image & ","
        & """max_media_attachments"":4,""characters_reserved_per_url"":32},"
        & """media_attachments"":{""supported_mime_types"":[""image/jpeg"","
        & """image/png"",""image/gif"",""image/webp"",""video/mp4"","
        & """video/webm"",""audio/mpeg""],"
        & """image_size_limit"":16777216,""image_matrix_limit"":33177600,"
        & """video_size_limit"":103809024,""video_frame_rate_limit"":120,"
        & """video_matrix_limit"":8294400},"
        & """polls"":{""max_options"":8,""max_characters_per_option"":50,"
        & """min_expiration"":300,""max_expiration"":2629746},"
        & """translation"":{""enabled"":false}},"
        & """registrations"":{""enabled"":false,""approval_required"":false,"
        & """message"":null},"
        & """api_versions"":{""mastodon"":0},"
        & """contact"":{""email"":"
        & JSON_String (Email)
        & (if Contact /= "" then ",""account"":" & Contact else "")
        & "},""rules"":[]}";
   end Instance_V2;

   function Lookup_Account
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Raw : constant String := Dasyure_HTTP_Request.Parameter (Request, "acct");
      Clean : constant String := Strip_Surrounding_At_Signs (Raw);
      Sep : constant Natural := Ada.Strings.Fixed.Index (Clean, "@");
      UID : constant String :=
        (if Sep = 0 then Clean else Clean (Clean'First .. Sep - 1));
      Host : constant String :=
        (if Sep = 0 then "" else Clean (Sep + 1 .. Clean'Last));
      Payload : constant String :=
        (if UID /= ""
           and then (Host = "" or else Host = To_String (Config.Host))
         then Local_Account (Config, UID, Auth_UID)
         else "");
      User : Dasyure_Storage.User;
      Actor_URL : Dasyure_Storage.Text;
      WF_UID : Dasyure_Storage.Text;
      Actor : Dasyure_JSON.Value;
      Status_Code : Integer;
   begin
      if Payload /= "" then
         return Dasyure_HTTP_Response.Build ("application/json", Payload);
      end if;

      if UID /= ""
        and then Host /= ""
        and then Host /= To_String (Config.Host)
        and then Is_Authenticated (Auth_UID)
        and then Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         Status_Code :=
           Dasyure_S2S_HTTP.Webfinger_Request_Signed
             (Config, User, Clean, Actor_URL, WF_UID);

         if Status_Code >= 200
           and then Status_Code <= 299
           and then To_String (Actor_URL) /= ""
         then
            Status_Code :=
              Dasyure_S2S_HTTP.Actor_Request
                (Config, User, To_String (Actor_URL), Actor);

            if Status_Code >= 200 and then Status_Code <= 299 then
               declare
                  Remote_Payload : constant String := Account (Config, Actor);
               begin
                  if Remote_Payload /= "" then
                     if not Dasyure_Storage.Object_Exists
                       (Config, To_String (Actor_URL))
                     then
                        declare
                           Ignored : constant Boolean :=
                             Dasyure_Storage.Add_Object
                               (Config, To_String (Actor_URL), Actor);
                        begin
                           null;
                        end;
                     end if;

                     return Dasyure_HTTP_Response.Build
                       ("application/json", Remote_Payload);
                  end if;
               end;
            end if;
         end if;
      end if;

      return HTML_Not_Found;
   end Lookup_Account;

   function Account_Search
     (Request  : Dasyure_HTTP_Request.Data;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Query : constant String := Lower (Dasyure_HTTP_Request.Parameter (Request, "q"));
      User_Dir : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "user");
      User   : Dasyure_Storage.User;
      Search : Dasyure_FS.Search_Type;
      Ent    : Ada.Directories.Directory_Entry_Type;
      Started : Boolean := False;
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;
      Seen  : String_Vectors.Vector;

      function Seen_Actor (Actor : String) return Boolean is
      begin
         if Seen.Is_Empty then
            return False;
         end if;

         for Cursor in Seen.First_Index .. Seen.Last_Index loop
            if To_String (Seen.Element (Cursor)) = Actor then
               return True;
            end if;
         end loop;

         return False;
      end Seen_Actor;

      procedure Append_Account
        (Actor_ID : String;
         Payload  : String)
      is
      begin
         if Actor_ID = "" or else Payload = "" or else Seen_Actor (Actor_ID) then
            return;
         end if;

         if not First then
            Append (Result, ",");
         end if;

         First := False;
         Append (Result, Payload);
         Seen.Append (To_Unbounded_String (Actor_ID));
      end Append_Account;

      procedure Search_Contact_List (Cache : String) is
         use Dasyure_JSON;
         Items : constant Dasyure_JSON.Value :=
           Dasyure_Storage.Contact_List (User, Cache);
         Actor_Object : Dasyure_JSON.Value;
      begin
         for Index in 1 .. Length (Items) loop
            declare
               Item : constant Dasyure_JSON.Value := Get (Items, Index);
            begin
               if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                 and then not Seen_Actor (String'(Dasyure_JSON.Get (Item)))
                 and then Dasyure_Storage.Get_Object
                   (Config, String'(Dasyure_JSON.Get (Item)), Actor_Object)
                 and then Starts_With
                   (Lower (String_Field (Actor_Object, "preferredUsername")),
                    Query)
               then
                  Append_Account
                    (String'(Dasyure_JSON.Get (Item)), Account (Config, Actor_Object, Auth_UID));
               end if;
            end;
         end loop;
      exception
         when others =>
            null;
      end Search_Contact_List;
   begin
      if not Is_Authenticated (Auth_UID) or else Query = "" then
         return HTML_Not_Found;
      end if;

      if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
         return HTML_Not_Found;
      end if;

      Search_Contact_List ("following");
      Search_Contact_List ("followers");

      if not Dasyure_FS.Exists (User_Dir) then
         Append (Result, "]");
         return Dasyure_HTTP_Response.Build ("application/json", To_String (Result));
      end if;

      Dasyure_FS.Start_Search
        (Search, User_Dir, "*",
         [Ada.Directories.Directory => True, others => False]);
      Started := True;

      while Dasyure_FS.More_Entries (Search) loop
         Dasyure_FS.Get_Next_Entry (Search, Ent);

         declare
            UID : constant String := Ada.Directories.Simple_Name (Ent);
         begin
            if UID /= "."
              and then UID /= ".."
              and then UID /= Auth_UID
              and then Starts_With (Lower (UID), Query)
            then
               declare
                  Local_User : Dasyure_Storage.User;
                  Payload : constant String :=
                    Local_Account (Config, UID, Auth_UID);
               begin
                  if Dasyure_Storage.Open_User (Config, UID, Local_User) then
                     Append_Account
                       (To_String (Local_User.Actor), Payload);
                  end if;
               end;
            end if;
         end;
      end loop;

      Dasyure_FS.End_Search (Search);
      Append (Result, "]");
      return Dasyure_HTTP_Response.Build ("application/json", To_String (Result));
   exception
      when Error : others =>
         if Started then
            Dasyure_FS.End_Search (Search);
         end if;
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.search",
            Event   => "failed",
            Reason  => "account-search-exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 6197,
            Extra   =>
              Dasyure_Log.Field ("uid", Auth_UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error))
              & Dasyure_Log.Field ("retry", "false"));
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
   end Account_Search;

   function Account_Statuses
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Viewer_UID : String := "") return Dasyure_HTTP_Response.Data;

   function User_Public_Statuses
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean
   is
      use Dasyure_JSON;
      User_JSON : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
              UID),
           "user.json");
      Data : Dasyure_JSON.Value;
   begin
      if not Dasyure_FS.Exists (User_JSON) then
         return False;
      end if;

      Data := Read (Read_File (User_JSON));
      return Dasyure_JSON.Kind (Data) = Dasyure_JSON.Object_Value
        and then Dasyure_JSON.Has_Field (Data, "private")
        and then Dasyure_JSON.Kind (Dasyure_JSON.Field (Data, "private"))
          = Dasyure_JSON.Boolean_Value
        and then not Boolean'(Dasyure_JSON.Get (Data, "private"));
   exception
      when others =>
         return False;
   end User_Public_Statuses;

   function Account_By_Path
     (URI      : String;
      Request  : Dasyure_HTTP_Request.Data;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      Prefix : constant String := "/api/v1/accounts/";
      Path : constant String := Strip_Query (URI);
      Start : constant Natural := Path'First + Prefix'Length;
      Slash : Natural := 0;
   begin
      if Path'Length < Prefix'Length + 1 then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end if;

      for Index in Start .. Path'Last loop
         if Path (Index) = '/' then
            Slash := Index;
            exit;
         end if;
      end loop;

      declare
         UID : constant String :=
           (if Slash = 0 then Path (Start .. Path'Last)
            else Path (Start .. Slash - 1));
         Opt : constant String :=
           (if Slash = 0 then ""
            else Path (Slash + 1 .. Path'Last));
         User : Dasyure_Storage.User;
         Remote_Actor : Dasyure_JSON.Value;
      begin
         if not Resolve_Local_User (Config, UID, User) then
            if Is_Authenticated (Auth_UID)
              and then Dasyure_Storage.Get_Object_By_MD5
                (Config, Lower (UID), Remote_Actor)
            then
               if Opt = "" then
                  declare
                     Payload : constant String := Account (Config, Remote_Actor);
                  begin
                     if Payload /= "" then
                        return Dasyure_HTTP_Response.Build ("application/json", Payload);
                     end if;
                  end;
               elsif Opt = "statuses" then
                  return Dasyure_HTTP_Response.Build
                    ("application/json",
                     Remote_Account_Statuses
                       (Request, Config, Auth_UID, Remote_Actor));
               elsif Opt = "featured_tags"
                 or else Opt = "familiar_followers"
               then
                  return Dasyure_HTTP_Response.Build ("application/json", "[]");
               elsif Opt = "lists" then
                  return Dasyure_HTTP_Response.Build
                    ("application/json",
                     Masto_Lists_For_Account (Config, Auth_UID, Lower (UID)));
               end if;
            end if;

            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         else
            if Opt = "" then
               declare
                  Payload : constant String :=
                    Account_From_User (Config, User, Auth_UID);
               begin
                  if Payload /= "" then
                     return Dasyure_HTTP_Response.Build ("application/json", Payload);
                  end if;
               end;
            elsif Opt = "statuses" then
               if not Is_Authenticated (Auth_UID) and then not User_Public_Statuses
                 (Config, To_String (User.UID))
               then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
               end if;
               return Account_Statuses
                 (Request,
                  Config,
                  To_String (User.UID),
                  Auth_UID);
            elsif Opt = "featured_tags" then
               return Dasyure_HTTP_Response.Build ("application/json", "[]");
            elsif Opt = "following" then
               if not Dasyure_Mental_Health.May_Enumerate_Contacts
                 (Auth_UID, To_String (User.UID))
               then
                  Dasyure_Log.Info_XULF
                    (Context => "mastoapi.contact-list",
                     Event   => "rejected",
                     Reason  => "non-owner-identity-enumeration",
                     File    => "src/http/dasyure_mastoapi.adb",
                     Line    => 1,
                     Site    => "xulf-a1a3ba27-fbd4-4ed2-b45e-c6c483135704",
                     Extra   =>
                       Dasyure_Log.Field ("account_uid", To_String (User.UID))
                       & Dasyure_Log.Field
                           ("viewer_uid",
                            (if not Is_Authenticated (Auth_UID)
                             then "n/a"
                             else Auth_UID))
                       & Dasyure_Log.Field ("collection", "following")
                       & Dasyure_Log.Field ("identity_visibility", "hidden"),
                     Required_Fields =>
                       "account_uid,viewer_uid,collection,identity_visibility");
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
               end if;

               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.contact-list",
                  Event   => "authorized",
                  Reason  => "owner-identity-enumeration",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 1,
                  Site    => "xulf-34435e06-50eb-4a19-b734-068960d6a4ac",
                  Extra   =>
                    Dasyure_Log.Field
                      ("account_uid", To_String (User.UID))
                    & Dasyure_Log.Field ("viewer_uid", Auth_UID)
                    & Dasyure_Log.Field ("collection", "following")
                    & Dasyure_Log.Field
                        ("identity_visibility", "owner-only"),
                  Required_Fields =>
                    "account_uid,viewer_uid,collection,identity_visibility");
               return Dasyure_HTTP_Response.Build
                 ("application/json",
                  Account_Contact_List
                    (Config, To_String (User.UID), "following"));
            elsif Opt = "followers" or else Opt = "familiar_followers" then
               if Opt = "followers" then
                  if not Dasyure_Mental_Health.May_Enumerate_Contacts
                    (Auth_UID, To_String (User.UID))
                  then
                     Dasyure_Log.Info_XULF
                       (Context => "mastoapi.contact-list",
                        Event   => "rejected",
                        Reason  => "non-owner-identity-enumeration",
                        File    => "src/http/dasyure_mastoapi.adb",
                        Line    => 1,
                        Site    => "xulf-d67190ef-259d-45fb-ad04-cd6a05023090",
                        Extra   =>
                          Dasyure_Log.Field
                            ("account_uid", To_String (User.UID))
                          & Dasyure_Log.Field
                              ("viewer_uid",
                               (if not Is_Authenticated (Auth_UID)
                                then "n/a"
                                else Auth_UID))
                          & Dasyure_Log.Field ("collection", "followers")
                          & Dasyure_Log.Field
                              ("identity_visibility", "hidden"),
                        Required_Fields =>
                          "account_uid,viewer_uid,collection,"
                          & "identity_visibility");
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
                  end if;

                  Dasyure_Log.Debug_XULF
                    (Context => "mastoapi.contact-list",
                     Event   => "authorized",
                     Reason  => "owner-identity-enumeration",
                     File    => "src/http/dasyure_mastoapi.adb",
                     Line    => 1,
                     Site    => "xulf-c1cc95db-0661-44e4-ad5b-36df6ba4712d",
                     Extra   =>
                       Dasyure_Log.Field
                         ("account_uid", To_String (User.UID))
                       & Dasyure_Log.Field ("viewer_uid", Auth_UID)
                       & Dasyure_Log.Field ("collection", "followers")
                       & Dasyure_Log.Field
                           ("identity_visibility", "owner-only"),
                     Required_Fields =>
                       "account_uid,viewer_uid,collection,identity_visibility");
                  return Dasyure_HTTP_Response.Build
                    ("application/json",
                     Account_Contact_List
                       (Config, To_String (User.UID), "followers"));
               else
                  return Dasyure_HTTP_Response.Build ("application/json", "[]");
               end if;
            elsif Opt = "lists" then
               return Dasyure_HTTP_Response.Build
                 ("application/json",
                  Masto_Lists_For_Account
                    (Config, Auth_UID, GNAT.MD5.Digest (To_String (User.Actor))));
            end if;
         end if;

         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
      end;

   end Account_By_Path;

   function Extended_Description
     (Config : Dasyure_Server_Config.Server_Config) return String
   is
      Host : constant String := To_String (Config.Host);
      Greeting : constant String :=
        Ada.Directories.Compose (To_String (Config.Basedir), "greeting.html");
      Updated_At : constant String :=
        (if Dasyure_FS.Exists (Greeting)
         then ISO_UTC (Dasyure_FS.Modification_Time (Greeting))
         else ISO_UTC (Ada.Calendar.Clock));
      Content : constant String :=
        "<p><b>"
        & Host
        & "</b> is a <a href=""https://en.wikipedia.org/wiki/Fediverse"">"
        & "Fediverse</a> instance that uses the "
        & "<a href=""https://en.wikipedia.org/wiki/ActivityPub"">"
        & "ActivityPub</a> protocol. In other words, users at this host can "
        & "communicate with people that use software like Mastodon, Pleroma, "
        & "Friendica, etc. all around the world.</p>"
        & ASCII.LF
        & "<p>This server runs the "
        & "<a href=""https://github.com/akamizi/dasyure"">"
        & "dasyure</a> software and there is no automatic sign-up process.</p>"
        & ASCII.LF;
   begin
      return
        "{""updated_at"":"
        & JSON_String (Updated_At)
        & ",""content"":"
        & JSON_String (Content)
        & "}";
   end Extended_Description;

   function User_Cache_Exists
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Cache  : String;
      ID     : String) return Boolean
   is
   begin
      if UID = "" or else ID = "" then
         return False;
      end if;

      declare
         MD5  : constant String := GNAT.MD5.Digest (ID);
         Path : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
                    UID),
                 Cache),
              MD5 & ".json");
      begin
         return Dasyure_FS.Exists (Path);
      end;
   end User_Cache_Exists;

   function Object_Index_Path
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Suffix : String) return String
   is
      Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (To_String (Config.Basedir), "object"),
           GNAT.MD5.Digest (ID) & ".json");
   begin
      return Path (Path'First .. Path'Last - 5) & Suffix;
   end Object_Index_Path;

   function Index_Count
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Suffix : String) return Natural
   is
      Path : constant String := Object_Index_Path (Config, ID, Suffix);
      Lines : constant String_Vectors.Vector := Read_Trimmed_Lines (Path);
   begin
      return Natural (Lines.Length);
   exception
      when others =>
         return 0;
   end Index_Count;

   function Index_Contains
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Suffix : String;
      Actor  : String) return Boolean
   is
      Path : constant String := Object_Index_Path (Config, ID, Suffix);
      Actor_MD5 : constant String := GNAT.MD5.Digest (Actor);
      Lines : constant String_Vectors.Vector := Read_Trimmed_Lines (Path);
   begin
      if Actor = "" then
         return False;
      end if;

      if not Lines.Is_Empty then
         for Cursor in Lines.First_Index .. Lines.Last_Index loop
            declare
               Line : constant String := To_String (Lines.Element (Cursor));
            begin
               if Line = Actor or else Line = Actor_MD5 then
                  return True;
               end if;
            end;
         end loop;
      end if;

      return False;
   exception
      when others =>
         return False;
   end Index_Contains;

   function Children_Count
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Natural
   is
      use Dasyure_JSON;
      Children : constant Dasyure_JSON.Value :=
        Dasyure_Storage.Object_Children (Config, ID);
   begin
      if Dasyure_JSON.Kind (Children) = Dasyure_JSON.Array_Value then
         declare
            Arr : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Children);
         begin
            return Length (Arr);
         end;
      end if;

      return 0;
   exception
      when others =>
         return 0;
   end Children_Count;

   function Reactions
     (Config     : Dasyure_Server_Config.Server_Config;
      ID         : String;
      Viewer_UID : String) return String
   is
      use Dasyure_JSON;

      type Reaction_Record is record
         Name   : Unbounded_String;
         URL    : Unbounded_String;
         Actor  : Unbounded_String;
         Count  : Natural := 0;
         Me     : Boolean := False;
      end record;

      package Reaction_Vectors is new Ada.Containers.Vectors
        (Index_Type   => Natural,
         Element_Type => Reaction_Record);

      Items : Reaction_Vectors.Vector;
      Index : constant Dasyure_JSON.Value :=
        Dasyure_Storage.Object_Emoji_Reacts (Config, ID);
      Viewer : Dasyure_Storage.User;
      Viewer_Ready : constant Boolean :=
        Viewer_UID /= ""
        and then Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer);

      function Reaction_URL (Object : Dasyure_JSON.Value) return String is
         Tags : Dasyure_JSON.Value;
         Tag  : Dasyure_JSON.Value;
         Icon : Dasyure_JSON.Value;
      begin
         if not Dasyure_JSON.Has_Field (Object, "tag")
           or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Object, "tag"))
             /= Dasyure_JSON.Array_Value
         then
            return "";
         end if;

         Tags := Dasyure_JSON.Get (Dasyure_JSON.Field (Object, "tag"));
         if Length (Tags) = 0 then
            return "";
         end if;

         Tag := Get (Tags, 1);
         if Dasyure_JSON.Kind (Tag) /= Dasyure_JSON.Object_Value
           or else not Dasyure_JSON.Has_Field (Tag, "icon")
           or else Dasyure_JSON.Kind (Dasyure_JSON.Field (Tag, "icon"))
             /= Dasyure_JSON.Object_Value
         then
            return "";
         end if;

         Icon := Dasyure_JSON.Field (Tag, "icon");
         return String_Field (Icon, "url");
      exception
         when others =>
            return "";
      end Reaction_URL;

      function Find (Name : String) return Natural is
      begin
         for Position in Items.First_Index .. Items.Last_Index loop
            if To_String (Items (Position).Name) = Name then
               return Position;
            end if;
         end loop;
         return Natural'Last;
      exception
         when Constraint_Error =>
            return Natural'Last;
      end Find;

      Result : Unbounded_String := To_Unbounded_String ("[");
      First  : Boolean := True;
   begin
      if Dasyure_JSON.Kind (Index) /= Dasyure_JSON.Array_Value then
         return "[]";
      end if;

      if Dasyure_JSON.Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Index))) > 0 then
         for Position in
           1 .. Dasyure_JSON.Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Index)))
         loop
            declare
               Ref      : constant String :=
                 String'(Dasyure_JSON.Get (Dasyure_JSON.Get
                   (Dasyure_JSON.Value'(Dasyure_JSON.Get (Index)), Position)));
               Object   : Dasyure_JSON.Value;
               Actor    : Unbounded_String := Null_Unbounded_String;
               Name     : Unbounded_String := Null_Unbounded_String;
               Item_Pos : Natural;
            begin
               if Dasyure_Storage.Get_Object (Config, Ref, Object) then
                  Actor := To_Unbounded_String (Actor_ID (Object));
                  if not (Viewer_Ready
                    and then Dasyure_Storage.Is_Silenced
                      (Viewer, To_String (Actor)))
                    and then (To_String (Actor) = ""
                      or else not Dasyure_Storage.Is_Instance_Blocked
                        (Config, To_String (Actor)))
                  then
                     Name := To_Unbounded_String
                       (String_Field (Object, "content"));
                     if Name /= Null_Unbounded_String then
                        Item_Pos := Find (To_String (Name));
                        if Item_Pos = Natural'Last then
                           Items.Append
                             (Reaction_Record'(Name  => Name,
                               URL   => To_Unbounded_String
                                 (Reaction_URL (Object)),
                               Actor => Actor,
                               Count => 1,
                               Me    => Viewer_Ready
                                 and then To_String (Actor)
                                   = To_String (Viewer.Actor)));
                        else
                           Items (Item_Pos).Count :=
                             Items (Item_Pos).Count + 1;
                           if Viewer_Ready
                             and then To_String (Actor)
                               = To_String (Viewer.Actor)
                           then
                              Items (Item_Pos).Me := True;
                           end if;
                        end if;
                     end if;
                  end if;
               end if;
            exception
               when others =>
                  null;
            end;
         end loop;
      end if;

      for Item of Items loop
         if not First then
            Append (Result, ',');
         end if;
         First := False;

         Append (Result, "{""name"":");
         Append (Result, JSON_String (To_String (Item.Name)));
         if To_String (Item.URL) /= "" then
            Append (Result, ",""shortcode"":");
            Append (Result, JSON_String (To_String (Item.Name)));
            Append (Result, ",""accounts"":");
            if To_String (Item.Actor) = "" then
               Append (Result, "[]");
            else
               Append (Result, "[");
               Append
                 (Result,
                  Account_For_Actor
                    (Config, To_String (Item.Actor), Viewer_UID));
               Append (Result, "]");
            end if;
            Append (Result, ",""me"":");
            Append (Result, (if Item.Me then "true" else "false"));
            Append (Result, ",""url"":");
            Append (Result, JSON_String (To_String (Item.URL)));
            Append (Result, ",""static_url"":");
            Append (Result, JSON_String (To_String (Item.URL)));
         else
            Append (Result, ",""me"":");
            Append (Result, (if Item.Me then "true" else "false"));
         end if;
         Append (Result, ",""visible_in_picker"":true,""count"":");
         Append (Result, JSON_String (Number_Image (Item.Count)));
         Append (Result, "}");
      end loop;

      Append (Result, ']');
      return To_String (Result);
   exception
      when others =>
         return "[]";
   end Reactions;

   function Status
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Viewer_UID : String := "") return String
   is
      use Dasyure_JSON;
      ID : constant String := String_Field (Object, "id");
      Kind : constant String := String_Field (Object, "type");
      Actor : constant String := Actor_ID (Object);
      Acct : constant String :=
        Account_For_Actor (Config, Actor, Viewer_UID);
      In_Reply : constant String :=
        (if Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
          and then Dasyure_JSON.Has_Field
          (Object, "inReplyTo")
         then
           (if Dasyure_JSON.Kind (Dasyure_JSON.Field (Object, "inReplyTo"))
             = Dasyure_JSON.String_Value
            then String'(Dasyure_JSON.Get (Dasyure_JSON.Field (Object, "inReplyTo")))
            elsif Dasyure_JSON.Kind (Dasyure_JSON.Field (Object, "inReplyTo")) =
              Dasyure_JSON.Object_Value
            then String_Field (Dasyure_JSON.Field (Object, "inReplyTo"), "id")
            else "")
         else "");
      Reply_Object : Dasyure_JSON.Value;
      Reply_Status_ID : Unbounded_String := Null_Unbounded_String;
      Reply_Account_ID : Unbounded_String := Null_Unbounded_String;
      Bookmarked : constant Boolean :=
        User_Cache_Exists (Config, Viewer_UID, "bookmark", ID);
      --  The count comes from the membership array on the timeline entry;
      --  here, outside any entry, only the viewer's own vote is known.
      Disliked : constant Boolean :=
        User_Cache_Exists (Config, Viewer_UID, "dislike", ID);
      Pinned : constant Boolean :=
        User_Cache_Exists (Config, Viewer_UID, "pinned", ID);
      Viewer : Dasyure_Storage.User;
      Viewer_Actor : Unbounded_String := Null_Unbounded_String;
      Likes_Count : constant Natural := Index_Count (Config, ID, "_l.idx");
      Announces_Count : constant Natural := Index_Count (Config, ID, "_a.idx");
   begin
      if ID = "" or else Actor = "" or else Acct = "" then
         return "";
      end if;

      if Viewer_UID /= ""
        and then Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer)
      then
         Viewer_Actor := Viewer.Actor;
      end if;

      if In_Reply /= ""
        and then Dasyure_Storage.Get_Object (Config, In_Reply, Reply_Object)
      then
         declare
            Reply_Actor : constant String := Actor_ID (Reply_Object);
         begin
            Reply_Status_ID := To_Unbounded_String
              (Status_ID (Config, String_Field (Reply_Object, "id")));
            if Reply_Actor /= "" then
               Reply_Account_ID := To_Unbounded_String (GNAT.MD5.Digest (Reply_Actor));
            end if;
         end;
      end if;

      declare
         Account_JSON : constant Dasyure_JSON.Value := Read (Acct);
         Tag_Fields : constant Dasyure_JSON.Value :=
           Read ("{""_"":null" & Tags (Object) & "}");
         Projection : Dasyure_JSON.Value :=
           Dasyure_Status_Projection.Build_Base
             (Object, Account_JSON);
         Poll_JSON : constant Dasyure_JSON.Value :=
           (if Kind = "Question"
            then Read
              (Poll (Config, Object, To_String (Viewer_Actor)))
            else Dasyure_JSON.Create_Null);
      begin
         if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value then
            return "";
         end if;
         Dasyure_Status_Projection.Set_Runtime_Fields
           (Projection             => Projection,
            Account                => Account_JSON,
            Media_Attachments      =>
              Read (Media_Attachments (Config, Object)),
            Mentions               => JSON_Field (Tag_Fields, "mentions"),
            Tags                   => JSON_Field (Tag_Fields, "tags"),
            Emojis                 => JSON_Field (Tag_Fields, "emojis"),
            Reactions              =>
              Read (Reactions (Config, ID, Viewer_UID)),
            Poll                   => Poll_JSON,
            Status_ID              => Status_ID (Config, ID),
            Visibility             => Visibility (Object),
            In_Reply_To_ID         => To_String (Reply_Status_ID),
            In_Reply_To_Account_ID => To_String (Reply_Account_ID),
            Favourites_Count       => Likes_Count,
            Favourited             => Index_Contains
              (Config, ID, "_l.idx", To_String (Viewer_Actor)),
            Reblogs_Count          => Announces_Count,
            Reblogged              => Index_Contains
              (Config, ID, "_a.idx", To_String (Viewer_Actor)),
            Replies_Count          => Children_Count (Config, ID),
            Dislikes_Count         => 0,
            Disliked               => Disliked,
            Bookmarked             => Bookmarked,
            Pinned                 => Pinned);
         Set_In_Gallery (Config, Viewer_UID, ID, Projection);
         return Write
           (Dasyure_Status_Projection.Without_Blocked_Quote
              (Config, Viewer,
               Dasyure_Status_Projection.With_Quote
                 (Config, Projection, Object)));
      end;
   end Status;

   function Timeline_Index_Path
     (Config : Dasyure_Server_Config.Server_Config;
      Tag    : String) return String
   is
   begin
      if Tag = "" then
         return "";
      end if;

      declare
         Clean : constant String := Lower (Strip_Leading_Hashes (Tag));
         MD5   : constant String := GNAT.MD5.Digest (Clean);
         Dir   : constant String :=
           Ada.Directories.Compose
             (Ada.Directories.Compose (To_String (Config.Basedir), "tag"),
              MD5 (MD5'First .. MD5'First + 1));
      begin
         return Ada.Directories.Compose (Dir, MD5 & ".idx");
      end;
   end Timeline_Index_Path;

   function Masto_ID_MD5 (Value : String) return String is
   begin
      return Dasyure_Mastoapi_Classification_Helpers.Masto_ID_MD5 (Value);
   end Masto_ID_MD5;

   function Is_From_Private_Local_User
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value) return Boolean
   is
      Actor : constant String := Actor_ID (Object);
      UID : constant String := Local_UID_From_Actor (Config, Actor);
      User_JSON : constant String :=
        (if UID = ""
         then ""
         else Ada.Directories.Compose
           (Ada.Directories.Compose
              (Ada.Directories.Compose (To_String (Config.Basedir), "user"), UID),
            "user.json"));
      User_Config : Dasyure_JSON.Value;
   begin
      if User_JSON = "" or else not Dasyure_FS.Exists (User_JSON) then
         return False;
      end if;

      User_Config := Dasyure_JSON.Read (Read_File (User_JSON));
      return Boolean_Field (User_Config, "private");
   exception
      when others =>
         return False;
   end Is_From_Private_Local_User;

   function Recipients_Contain
     (Object : Dasyure_JSON.Value;
      Viewer : Dasyure_Storage.User) return Boolean
   is
   begin
      return Value_Contains (JSON_Field (Object, "to"), To_String (Viewer.Actor))
        or else
          Value_Contains (JSON_Field (Object, "to"), To_String (Viewer.Actor_Alt))
        or else
          Value_Contains (JSON_Field (Object, "cc"), To_String (Viewer.Actor))
        or else
          Value_Contains (JSON_Field (Object, "cc"), To_String (Viewer.Actor_Alt));
   end Recipients_Contain;

   function Hashtag_Config_Match
     (Viewer : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value;
      Field  : String) return Boolean
   is
      use Dasyure_JSON;
      User_Config_Path : constant String :=
        Ada.Directories.Compose (To_String (Viewer.Basedir), "user.json");
      Config : constant Dasyure_JSON.Value :=
        (if Dasyure_FS.Exists (User_Config_Path)
         then Dasyure_JSON.Read (Read_File (User_Config_Path))
         else Dasyure_JSON.Create_Null);
      Wanted : constant Dasyure_JSON.Value := JSON_Field (Config, Field);
      Tags   : constant Dasyure_JSON.Value := JSON_Field (Object, "tag");
   begin
      if Dasyure_JSON.Kind (Wanted) /= Dasyure_JSON.Array_Value
        or else Dasyure_JSON.Kind (Tags) /=
        Dasyure_JSON.Array_Value
      then
         return False;
      end if;

      declare
         Wanted_Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Wanted);
         Tag_Items    : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Tags);
      begin
         for Tag_Index in 1 .. Length (Tag_Items) loop
            declare
               Tag  : constant Dasyure_JSON.Value := Get (Tag_Items, Tag_Index);
               Name : constant String := Lower (String_Field (Tag, "name"));
            begin
               if String_Field (Tag, "type") = "Hashtag" and then Name /= "" then
                  for Wanted_Index in 1 .. Length (Wanted_Items) loop
                     declare
                        Wanted_Name : constant Dasyure_JSON.Value :=
                          Get (Wanted_Items, Wanted_Index);
                     begin
                        if Dasyure_JSON.Kind (Wanted_Name) = Dasyure_JSON.String_Value
                          and then Lower (String'(Dasyure_JSON.Get (Wanted_Name))) = Name
                        then
                           return True;
                        end if;
                     end;
                  end loop;
               end if;
            end;
         end loop;
      end;

      return False;
   exception
      when others =>
         return False;
   end Hashtag_Config_Match;

   function Home_Allows_Timeline_Object
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Viewer_Ready : Boolean;
      Viewer : Dasyure_Storage.User) return Boolean
   is
      Actor : constant String := Actor_ID (Object);
      Atto  : constant String := Attributed_To (Object);
      Public_Object : constant Boolean := Is_Public (Object);
   begin
      pragma Unreferenced (Config);

      if not Viewer_Ready
        or else Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
        or else Actor = ""
        or else Dasyure_Storage.Is_Silenced (Viewer, Actor)
        or else Dasyure_Storage.Is_Hidden (Viewer, String_Field (Object, "id"))
      then
         return False;
      end if;

      declare
         Self_Authored : constant Boolean := Actor = To_String (Viewer.Actor);
         Author_Followed : constant Boolean :=
           Public_Object
           and then
             (Dasyure_Storage.Is_Following (Viewer, Actor)
              or else
                (Atto /= ""
                 and then Dasyure_Storage.Is_Following (Viewer, Atto)));
      begin
         return Dasyure_Timeline_Privacy_Helpers.S2S_Message_Is_For_User
           (Self_Authored       => Self_Authored,
            Blocked_Hashtag    =>
              Hashtag_Config_Match (Viewer, Object, "blocked_hashtags"),
            Public_Message     => Public_Object,
            Author_Followed    => Author_Followed,
            Explicit_Recipient => Recipients_Contain (Object, Viewer));
      end;
   exception
      when others =>
         return False;
   end Home_Allows_Timeline_Object;

   function Viewer_Allows_Timeline_Object
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Viewer_Ready : Boolean;
      Viewer : Dasyure_Storage.User) return Boolean
   is
      use Dasyure_JSON;
      Kind : constant String := String_Field (Object, "type");
      From : constant String :=
        (if Kind = "Page"
         then String_Field (Object, "audience")
         else Actor_ID (Object));
      ID : constant String := String_Field (Object, "id");
      Announces : Dasyure_JSON.Value;
   begin
      if not Viewer_Ready then
         return True;
      end if;

      if Dasyure_Storage.Is_Silenced (Viewer, From)
        or else Dasyure_Storage.Is_Hidden (Viewer, ID)
      then
         return False;
      end if;

      if From = To_String (Viewer.Actor)
        or else Dasyure_Storage.Is_Following (Viewer, From)
      then
         return True;
      end if;

      Announces := Dasyure_Storage.Object_Announces (Config, ID);
      if Dasyure_JSON.Kind (Announces) = Dasyure_JSON.Array_Value then
         declare
            Items : constant Dasyure_JSON.Value := Dasyure_JSON.Get (Announces);
         begin
            return Length (Items) > 0;
         end;
      end if;

      return False;
   exception
      when others =>
         return False;
   end Viewer_Allows_Timeline_Object;

   function Timeline_Filter_Allows
     (Config : Dasyure_Server_Config.Server_Config;
      Object : Dasyure_JSON.Value;
      Mode : Timeline_Filter_Mode;
      Viewer_Ready : Boolean;
      Viewer : Dasyure_Storage.User) return Boolean
   is
   begin
      case Mode is
         when Public_Filter =>
            return Viewer_Allows_Timeline_Object
              (Config, Object, Viewer_Ready, Viewer);
         when Home_Filter =>
            return Home_Allows_Timeline_Object
              (Config, Object, Viewer_Ready, Viewer);
         when Federated_Filter =>
            if not Dasyure_Addressing.Is_Public_To (Object) then
               return False;
            elsif not Viewer_Ready then
               return True;
            end if;

            declare
               Kind : constant String := String_Field (Object, "type");
               From : constant String :=
                 (if Kind = "Page"
                  then String_Field (Object, "audience")
                  else Actor_ID (Object));
               ID : constant String := String_Field (Object, "id");
            begin
               return not Dasyure_Storage.Is_Silenced (Viewer, From)
                 and then not Dasyure_Storage.Is_Hidden (Viewer, ID);
            end;
      end case;
   exception
      when others =>
         return False;
   end Timeline_Filter_Allows;

   function Timeline_Filter_Name (Mode : Timeline_Filter_Mode) return String is
   begin
      return Dasyure_Timeline_Filter_Helpers.Timeline_Filter_Name (Mode);
   end Timeline_Filter_Name;

   --  The forum view's rule on who sees a post: that of a conversation,
   --  and whom and what the reader left out of Home.  The gallery has what
   --  was hidden there too (Hidden_Too): it was chosen to be seen again.
   function Forum_Shows
     (Config     : Dasyure_Server_Config.Server_Config;
      UID        : String;
      Reader     : Dasyure_Storage.User;
      Object     : Dasyure_JSON.Value;
      Hidden_Too : Boolean := False) return Boolean
   is
      ID     : constant String := String_Field (Object, "id");
      Kind   : constant String := String_Field (Object, "type");
      Author : constant String := Actor_ID (Object);
   begin
      return Is_Timeline_Status_Type (Kind)
        --  A Note with a name is a vote in a poll.
        and then (String_Field (Object, "name") = ""
                  or else Kind in "Page" | "Video" | "Audio" | "Event"
                                | "Article" | "Question")
        and then not Dasyure_Storage.Is_Blocked (Reader, Author)
        and then not Dasyure_Storage.Is_Silenced (Reader, Author)
        and then (Hidden_Too
                  or else not Dasyure_Storage.Is_Hidden (Reader, ID))
        and then not Dasyure_Storage.Is_Instance_Blocked (Config, ID)
        and then May_Read (Config, UID, Object);
   end Forum_Shows;

   function Unix_Now return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   --  A page of the forum view, of Home, of the user's own discussions or of
   --  a hashtag by Path; the next
   --  one is in the Link header.
   function Forum_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Path    : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Of_Tag : constant String := "/api/v1/dasyure/forum/tag/";
      --  Path came decoded, and a browser reads a header as Latin-1.
      Wire_Path : constant String :=
        (if Starts_With (Path, Of_Tag)
         then Of_Tag & Dasyure_Escaping_Helpers.URL_Query_Encode
           (Path (Path'First + Of_Tag'Length .. Path'Last))
         else Path);
      Wire   : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "cursor");
      Reader : Dasyure_Storage.User;
      Failed : exception;
      Code   : Dasyure_HTTP_Messages.Status_Code :=
        Dasyure_HTTP_Messages.S503;

      procedure Fail (Status : Dasyure_HTTP_Messages.Status_Code)
        with No_Return
      is
      begin
         Code := Status;
         raise Failed;
      end Fail;

      function Shown (Object : Dasyure_JSON.Value) return Boolean is
        (Forum_Shows (Config, UID, Reader, Object));

      function Nullable (Text : String) return Dasyure_JSON.Value is
        (if Text = "" then Create_Null else Create (Text));

      function Account_Of (Actor : String) return Dasyure_JSON.Value is
         Text : constant String :=
           (if Actor = "" then ""
            else Account_For_Actor (Config, Actor, UID));
      begin
         return (if Text = "" then Create_Null else Read (Text));
      end Account_Of;

      function Media_Of (Post : Dasyure_JSON.Value)
        return Dasyure_Forum_Helpers.Media_Kind
      is
         List : constant Dasyure_JSON.Value :=
           Array_Field (Post, "media_attachments");
         Kind : constant String :=
           (if Length (List) = 0 then ""
            else String_Field (Get (List, 1), "type"));
      begin
         return
           (if Kind in "image" | "gifv" then Dasyure_Forum_Helpers.Image
            elsif Kind = "video" then Dasyure_Forum_Helpers.Video
            elsif Kind = "audio" then Dasyure_Forum_Helpers.Audio
            elsif String_Field (Object_Field (Post, "poll"), "id") /= ""
            then Dasyure_Forum_Helpers.Poll
            else Dasyure_Forum_Helpers.None);
      end Media_Of;

      --  Null when the post cannot be shown after all.
      function Row (Item : Dasyure_Forum.Discussion)
        return Dasyure_JSON.Value
      is
         Object, Last : Dasyure_JSON.Value;
         Result       : Dasyure_JSON.Value := Create_Object;
      begin
         if not Dasyure_Storage.Get_Object
           (Config, To_String (Item.Lead), Object)
         then
            return Create_Null;
         end if;
         declare
            Text : constant String := Status (Config, Object, UID);
            Post : constant Dasyure_JSON.Value :=
              (if Text = "" then Create_Null else Read (Text));
         begin
            if Text = "" then
               return Create_Null;
            end if;
            Set_Field (Result, "id", String_Field (Post, "id"));
            Set_Field
              (Result, "title",
               Dasyure_Forum_Helpers.Title_Of
                 (Warning => String_Field (Post, "spoiler_text"),
                  HTML    => String_Field (Post, "content"),
                  Media   => Media_Of (Post)));
            Set_Field (Result, "account", Object_Field (Post, "account"));
            Set_Field (Result, "emojis", Array_Field (Post, "emojis"));
            Set_Field
              (Result, "created_at", String_Field (Post, "created_at"));
         end;
         Set_Field
           (Result, "boosted_by", Account_Of (To_String (Item.Boosted_By)));
         Set_Field (Result, "replies_count", Item.Replies);
         Set_Field (Result, "replies_more", Item.More);
         Set_Field (Result, "new_count", Item.New_Count);
         if Item.Last_Reply /= ""
           and then Dasyure_Storage.Get_Object
             (Config, To_String (Item.Last_Reply), Last)
         then
            Set_Field (Result, "last_account", Account_Of (Actor_ID (Last)));
            Set_Field
              (Result, "last_at",
               Nullable (String_Field (Last, "published")));
         else
            Set_Field (Result, "last_account", Create_Null);
            Set_Field (Result, "last_at", Create_Null);
         end if;
         return Result;
      end Row;

      --  The rows of what Next hands out; Next_Wire is asked for only when
      --  others follow.
      function Answer
        (Next      : not null access procedure
           (Limit   : Positive;
            Entries : out Dasyure_Forum.Entry_Vectors.Vector;
            More    : out Boolean);
         Next_Wire : not null access function return String)
         return Dasyure_HTTP_Response.Data
      is
         Answered : constant Boolean :=
           Dasyure_HTTP_Request.Parameter (Request, "answered") = "1";
         Items  : Dasyure_Forum.Discussion_Vectors.Vector;
         More   : Boolean;
         Rows   : Dasyure_JSON.Value := Create_Array;
         Result : Dasyure_HTTP_Response.Data;
      begin
         Dasyure_Forum.Collect
           (Config, To_String (Reader.Actor),
            Dasyure_Forum_Marks.Start (Config, UID, Unix_Now),
            Shown'Access, Next, Items, More, Answered);
         for Item of Items loop
            declare
               One : constant Dasyure_JSON.Value := Row (Item);
            begin
               if Kind (One) = Object_Value then
                  Append (Rows, One);
               end if;
            end;
         end loop;
         Result := Dasyure_HTTP_Response.Build
           ("application/json", String'(Write (Rows)));
         Dasyure_HTTP_Response.Add_Header
           (Result, "Cache-Control", "private, no-cache");
         if More then
            Dasyure_HTTP_Response.Add_Header
              (Result, "Link",
               "<" & To_String (Config.Baseurl) & Wire_Path & "?cursor="
               & Dasyure_Escaping_Helpers.URL_Query_Encode (Next_Wire.all)
               & (if Answered then "&answered=1" else "")
               & ">; rel=""next""");
         end if;
         return Result;
      end Answer;

      function Of_Home return Dasyure_HTTP_Response.Data is
         use all type Dasyure_Local_Delivery.Cursor_Status;
         use all type Dasyure_Local_Delivery.Window_Status;
         Target : constant Dasyure_Local_Delivery.Delivery_Target :=
           Dasyure_Local_Delivery.User_Target
             (Reader, Dasyure_Local_Delivery.Home_Timeline);
         Secret : constant String := Dasyure_Keystore.Read_Master_Key (Config);
         Cursor : Dasyure_Local_Delivery.Timeline_Cursor;
         State  : Dasyure_Local_Delivery.Cursor_Status;
         --  A page can take several windows.
         Names  : Dasyure_Local_Delivery.Timeline_Names;

         procedure Next
           (Limit   : Positive;
            Entries : out Dasyure_Forum.Entry_Vectors.Vector;
            More    : out Boolean)
         is
            Items      : Dasyure_JSON.Value;
            Following  : Dasyure_Local_Delivery.Timeline_Cursor;
            ETag       : Unbounded_String;
            Generation : Natural;
            Window     : Dasyure_Local_Delivery.Window_Status;
         begin
            Entries.Clear;
            Dasyure_Local_Delivery.Read_Window
              (Target, Names, Cursor, Limit, Items, Following, More, ETag,
               Generation, Window);
            case Window is
               when Window_Read =>
                  null;
               when Window_Empty =>
                  More := False;
                  return;
               when Window_Invalid_Cursor | Window_Invalid_Limit =>
                  Fail (Dasyure_HTTP_Messages.S400);
               when Window_Invalid_Target =>
                  Fail (Dasyure_HTTP_Messages.S404);
               when Window_Corrupt =>
                  Fail (Dasyure_HTTP_Messages.S500);
               when Window_IO_Error =>
                  Fail (Dasyure_HTTP_Messages.S503);
            end case;
            Cursor := Following;
            for Index in 1 .. Length (Items) loop
               declare
                  Item    : constant Dasyure_JSON.Value := Get (Items, Index);
                  Boosted : constant String :=
                    String_Field (Object_Field (Item, "reblog"), "uri");
                  --  Who posted it, or boosted it.
                  From    : constant String :=
                    String_Field (Object_Field (Item, "account"), "uri");
               begin
                  if not Language_Excluded
                    (Item, To_String (Reader.Only_Langs),
                     To_String (Reader.Actor))
                    and then
                      (Boosted = ""
                       or else not
                         (Dasyure_Storage.Is_Blocked (Reader, From)
                          or else Dasyure_Storage.Is_Silenced (Reader, From)))
                  then
                     Entries.Append
                       (if Boosted = ""
                        then Dasyure_Forum.Entry_Item'
                          (URI        => To_Unbounded_String
                             (String_Field (Item, "uri")),
                           Boosted_By => Null_Unbounded_String)
                        else Dasyure_Forum.Entry_Item'
                          (URI        => To_Unbounded_String (Boosted),
                           Boosted_By => To_Unbounded_String (From)));
                  end if;
               end;
            end loop;
         end Next;

         function Next_Wire return String is
            Result : Unbounded_String;
         begin
            Dasyure_Local_Delivery.Encode_Cursor
              (Target, Secret, Cursor, Result, State);
            if State /= Cursor_Ready or else Result = "" then
               Fail (Dasyure_HTTP_Messages.S503);
            end if;
            return To_String (Result);
         end Next_Wire;
      begin
         if Secret = "" then
            Fail (Dasyure_HTTP_Messages.S503);
         elsif Wire = "" then
            Cursor := Dasyure_Local_Delivery.First_Cursor (Target);
         else
            Dasyure_Local_Delivery.Decode_Cursor
              (Target, Secret, Wire, Cursor, State);
            case State is
               when Cursor_Ready =>
                  null;
               when Cursor_Invalid_Target =>
                  Fail (Dasyure_HTTP_Messages.S404);
               when Cursor_Invalid_Wire =>
                  Fail (Dasyure_HTTP_Messages.S400);
               when Cursor_Invalid_Secret | Cursor_Operational_Error =>
                  Fail (Dasyure_HTTP_Messages.S503);
            end case;
         end if;
         return Answer (Next'Access, Next_Wire'Access);
      end Of_Home;

      --  An index has a post's md5 on each line, the newest last; a "-" in
      --  the place of the first digit is a post taken away.  The cursor is
      --  the md5 on the last line read.  Own: the posts are the reader's,
      --  who sees those that are not public too.
      function Of_Index
        (Lines : String_Vectors.Vector;
         Own   : Boolean) return Dasyure_HTTP_Response.Data
      is
         Left    : Natural := Natural (Lines.Length);  --  to read, from 0
         Last_At : Unbounded_String;

         function Same (Line, MD5 : String) return Boolean is
           (Line'Length = MD5'Length
            and then Line (Line'First + 1 .. Line'Last)
              = MD5 (MD5'First + 1 .. MD5'Last));

         procedure Next
           (Limit   : Positive;
            Entries : out Dasyure_Forum.Entry_Vectors.Vector;
            More    : out Boolean) is
         begin
            Entries.Clear;
            for Count in 1 .. Limit loop
               exit when Left = 0;
               Left := Left - 1;
               Last_At := Lines (Left);
               declare
                  Object : Dasyure_JSON.Value;
               begin
                  if Element (Last_At, 1) /= '-'
                    and then Dasyure_Storage.Get_Object_By_MD5
                      (Config, Lower (To_String (Last_At)), Object)
                    and then
                      (Own
                       or else
                         (Is_Public (Object)
                          and then not Is_From_Private_Local_User
                            (Config, Object)))
                    and then Shown (Object)
                  then
                     Entries.Append
                       (Dasyure_Forum.Entry_Item'
                          (URI        => To_Unbounded_String
                             (String_Field (Object, "id")),
                           Boosted_By => Null_Unbounded_String));
                  end if;
               end;
            end loop;
            More := Left > 0;
         end Next;

         --  A post taken away has lost its first digit: any will do.
         function Next_Wire return String is
            Result : String := To_String (Last_At);
         begin
            if Result (Result'First) = '-' then
               Result (Result'First) := '0';
            end if;
            return Result;
         end Next_Wire;
      begin
         if Wire /= "" then
            if Wire'Length /= 32 or else not Is_Hex_String (Wire) then
               Fail (Dasyure_HTTP_Messages.S400);
            end if;
            while Left > 0 and then not Same (To_String (Lines (Left - 1)), Wire)
            loop
               Left := Left - 1;
            end loop;
            Left := Natural'Max (Left, 1) - 1;
         end if;
         return Answer (Next'Access, Next_Wire'Access);
      end Of_Index;

      function Own_Posts return String_Vectors.Vector is
         Result : String_Vectors.Vector;
      begin
         for Line of Dasyure_Own_Posts.Read (Config, UID) loop
            Result.Append (Line);
         end loop;
         return Result;
      end Own_Posts;
   begin
      if not Is_Authenticated (UID)
        or else not Dasyure_Storage.Open_User (Config, UID, Reader)
      then
         return HTML_Unauthorized;
      end if;
      return
        (if Starts_With (Path, Of_Tag)
         then Of_Index
           (Read_Trimmed_Lines
              (Timeline_Index_Path
                 (Config, Path (Path'First + Of_Tag'Length .. Path'Last))),
            Own => False)
         elsif Path = "/api/v1/dasyure/forum/yours"
         then Of_Index (Own_Posts, Own => True)
         else Of_Home);
   exception
      when Failed =>
         return Dasyure_HTTP_Response.Acknowledge
           (Code, "{}", "application/json");
   end Forum_Page;

   --  A page of the posts UID chose, the last published first; the next one
   --  is in the Link header.  A post not to be shown now -- its author
   --  blocked, its pictures taken away -- keeps its place on disk; one that
   --  is no longer there loses it.
   function Gallery_Page
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      use type Dasyure_Storage.Object_Probe_Status;
      Page_Size : constant := 40;
      Wire      : constant String :=
        Dasyure_HTTP_Request.Parameter (Request, "cursor");
      Reader    : Dasyure_Storage.User;
      Chosen    : Dasyure_Gallery.Item_Vectors.Vector;
      Complete  : Boolean;
      First     : Natural := 1;
      Last      : Natural := 0;  --  of those on the page
      More      : Boolean := False;
      Photos    : Natural := 0;
      Rows      : Dasyure_JSON.Value := Create_Array;
      Answer    : Dasyure_JSON.Value := Create_Object;
      Result    : Dasyure_HTTP_Response.Data;

      --  The pictures of the post, 0 when it is not to be shown.
      function Pictures
        (ID : String; Object : out Dasyure_JSON.Value) return Natural
      is
         Gone : Boolean;
      begin
         if Dasyure_Storage.Get_Object (Config, ID, Object) then
            Gone := Is_Tombstone (Object);
         else
            Gone := Dasyure_Storage.Probe_Object (Config, ID)
              = Dasyure_Storage.Object_Missing;
            if not Gone then
               return 0;
            end if;
         end if;
         if Gone then
            --  Said in the log when it fails, and tried at the next reading.
            if Dasyure_Gallery.Remove (Config, UID, ID) then
               null;
            end if;
            return 0;
         end if;
         return
           (if Forum_Shows (Config, UID, Reader, Object, Hidden_Too => True)
            then Image_Count (Read (Media_Attachments (Config, Object)))
            else 0);
      end Pictures;
   begin
      if not Is_Authenticated (UID)
        or else not Dasyure_Request_Auth.Is_Private_UI_Request (Request)
        or else not Dasyure_Storage.Open_User (Config, UID, Reader)
      then
         return HTML_Unauthorized;
      end if;
      Dasyure_Gallery.List (Config, UID, Chosen, Complete);
      if not Complete then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S503, "{}", "application/json");
      end if;
      if Wire /= "" then
         First := Dasyure_Gallery.First_After (Chosen, Wire);
         if First = 0 then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S400, "{}", "application/json");
         end if;
      end if;

      for Index in First .. Chosen.Last_Index loop
         declare
            Object : Dasyure_JSON.Value;
            Count  : constant Natural :=
              Pictures (To_String (Chosen (Index).ID), Object);
         begin
            if Count > 0 then
               Photos := Photos + Count;
               if Length (Rows) < Page_Size then
                  declare
                     Text : constant String := Status (Config, Object, UID);
                     Row  : Dasyure_JSON.Value := Create_Object;
                  begin
                     if Text /= "" then
                        Set_Field
                          (Row, "published",
                           Create
                             (Interfaces.Integer_64
                                (Chosen (Index).Published)));
                        Set_Field (Row, "status", Read (Text));
                        Append (Rows, Row);
                        Last := Index;
                     end if;
                  end;
               else
                  More := True;
                  --  Only the first page counts them all.
                  exit when Wire /= "";
               end if;
            end if;
         end;
      end loop;

      if Wire = "" then
         Set_Field (Answer, "total", Photos);
      end if;
      Set_Field (Answer, "items", Rows);
      Result := Dasyure_HTTP_Response.Build
        ("application/json", String'(Write (Answer)));
      Dasyure_HTTP_Response.Add_Header
        (Result, "Cache-Control", "private, no-cache");
      if More then
         Dasyure_HTTP_Response.Add_Header
           (Result, "Link",
            "<" & To_String (Config.Baseurl)
            & "/api/v1/dasyure/gallery?cursor="
            & Dasyure_Gallery.Cursor_Of (Chosen (Last))
            & ">; rel=""next""");
      end if;
      return Result;
   end Gallery_Page;

   --  {"id": the post opened, "shown": [the posts on its page]}: they are
   --  read from now on.  Answers which of them were new until now.  The page
   --  may show only a part of the discussion: what was not new stays so.
   function Forum_Read
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Data   : Dasyure_JSON.Value) return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      Reader : Dasyure_Storage.User;
      Object : Dasyure_JSON.Value;

      function Shows (Item : Dasyure_JSON.Value) return Boolean is
        (Forum_Shows (Config, UID, Reader, Item));

      --  A post's id in the API ends with its md5.
      On_Page : String_Sets.Set;
      Fresh   : Dasyure_JSON.Value := Create_Array;
      Result  : Dasyure_JSON.Value := Create_Object;
   begin
      if not Is_Authenticated (UID)
        or else not Dasyure_Storage.Open_User (Config, UID, Reader)
      then
         return HTML_Unauthorized;
      elsif Kind (Data) /= Object_Value
        or else not Dasyure_Storage.Get_Object_By_MD5
          (Config, Masto_ID_MD5 (String_Field (Data, "id")), Object)
        or else not Shows (Object)
      then
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S404, "{}", "application/json");
      end if;

      declare
         List  : constant Dasyure_JSON.Value := Array_Field (Data, "shown");
         Lead  : constant String := Dasyure_Forum.Lead_Of
           (Config, String_Field (Object, "id"), Shows'Access);
         Known : constant Dasyure_Forum_Marks.ID_Vectors.Vector :=
           Dasyure_Forum.Replies_Of (Config, Lead, Shows'Access);
         Marks : constant Dasyure_Forum_Marks.Marks :=
           Dasyure_Forum_Marks.Load (Config, UID);
         Done  : Dasyure_Forum_Marks.ID_Vectors.Vector;
      begin
         for Index in 1 .. Length (List) loop
            if Kind (Get (List, Index)) = String_Value then
               On_Page.Include (Masto_ID_MD5 (As_String (Get (List, Index))));
            end if;
         end loop;
         for ID of Known loop
            declare
               On_It  : constant Boolean :=
                 On_Page.Contains (GNAT.MD5.Digest (To_String (ID)));
               Is_New : constant Boolean := Dasyure_Forum.Is_New_Reply
                 (Config, To_String (Reader.Actor), Lead, To_String (ID),
                  Marks);
            begin
               if On_It or else not Is_New then
                  Done.Append (ID);
               end if;
               if On_It and then Is_New then
                  Append
                    (Fresh, Create (Status_ID (Config, To_String (ID))));
               end if;
            end;
         end loop;
         Dasyure_Forum_Marks.Mark (Config, UID, Lead, Done, Known, Unix_Now);
      end;
      Set_Field (Result, "new", Fresh);
      return Dasyure_HTTP_Response.Build
        ("application/json", String'(Write (Result)));
   end Forum_Read;

   function Timeline
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      Path    : String;
      MD5_Refs : Boolean;
      Public_Only : Boolean := True;
      Viewer_UID  : String := "";
      Private_State : String := "";
      Filter_Mode : Timeline_Filter_Mode := Public_Filter) return String
   is
      Lines : constant String_Vectors.Vector :=
        Read_Trimmed_Lines (Path, Skip_Deleted => True);
      Limit_Text : constant String := Dasyure_HTTP_Request.Parameter (Request, "limit");
      Max_ID : constant String := Masto_ID_MD5 (Dasyure_HTTP_Request.Parameter (Request, "max_id"));
      Since_ID : constant String := Masto_ID_MD5 (Dasyure_HTTP_Request.Parameter (Request, "since_id"));
      Min_ID : constant String := Masto_ID_MD5 (Dasyure_HTTP_Request.Parameter (Request, "min_id"));
      Limit : Natural := 20;
      Count : Natural := 0;
      Scanned_Count : Natural := 0;
      Files_Read_Count : Natural := 0;
      Result : Unbounded_String := To_Unbounded_String ("[");
      Payloads : String_Vectors.Vector;
      Viewer : Dasyure_Storage.User;
      Viewer_Ready : constant Boolean :=
        Viewer_UID /= ""
        and then Dasyure_Storage.Open_User (Config, Viewer_UID, Viewer);
      Ascending : constant Boolean := Min_ID /= "";
      Started : Boolean := not Ascending;
      Before_Since : Boolean := Ascending and then Since_ID /= "";
      After_Max : Boolean := Max_ID = "";
      Stop : Boolean := False;
      Seen_References : String_Vectors.Vector;

      function Already_Seen (Ref_MD5 : String) return Boolean is
      begin
         if not Seen_References.Is_Empty then
            for Index in Seen_References.First_Index .. Seen_References.Last_Index loop
               if To_String (Seen_References.Element (Index)) = Ref_MD5 then
                  return True;
               end if;
            end loop;
         end if;

         Seen_References.Append (To_Unbounded_String (Ref_MD5));
         return False;
      end Already_Seen;

      procedure Process_Reference (Ref : String) is
         Ref_MD5 : constant String :=
           (if MD5_Refs then Lower (Ref) else GNAT.MD5.Digest (Ref));
         Object : Dasyure_JSON.Value;
         Loaded : Boolean;
      begin
         Scanned_Count := Scanned_Count + 1;

         if Ascending then
            if not Started then
               if Ref_MD5 = Min_ID then
                  Started := True;
               end if;
               return;
            end if;

            if Max_ID /= "" and then Ref_MD5 = Max_ID then
               Stop := True;
               return;
            end if;

            if Before_Since then
               if Ref_MD5 = Since_ID then
                  Before_Since := False;
               end if;
               return;
            end if;
         else
            if Max_ID /= "" and then not After_Max then
               if Ref_MD5 = Max_ID then
                  After_Max := True;
               end if;
               return;
            end if;

            if Since_ID /= "" and then Ref_MD5 = Since_ID then
               Stop := True;
               return;
            end if;
         end if;

         Loaded :=
           (if MD5_Refs
            then Dasyure_Storage.Get_Object_By_MD5 (Config, Ref_MD5, Object)
            else Dasyure_Storage.Get_Object (Config, Ref, Object));
         Files_Read_Count := Files_Read_Count + 1;

         if Loaded then
            declare
               ID : constant String := String_Field (Object, "id");
               Kind : constant String := String_Field (Object, "type");
               Name : constant String := String_Field (Object, "name");
               Public_OK : constant Boolean :=
                 (not Public_Only or else Is_Public (Object))
                 and then
                   (not Public_Only
                    or else not Is_From_Private_Local_User (Config, Object));
               Filter_OK : constant Boolean :=
                 Public_OK
                 and then Timeline_Filter_Allows
                   (Config, Object, Filter_Mode, Viewer_Ready, Viewer);
            begin
               if Public_OK
                 and then not Filter_OK
                 and then Is_Timeline_Status_Type (Kind)
               then
                  Dasyure_Log.Debug_XULF
                    (Context => "mastoapi.timeline",
                     Event   => "skip",
                     Reason  => "privacy-filtered",
                     File    => "src/http/dasyure_mastoapi.adb",
                     Line    => 7408,
                     Site    => "xulf-b39fd629-af2d-4327-b9be-4fa13b19cda1",
                     Extra   =>
                       Dasyure_Log.Field
                         ("filter", Timeline_Filter_Name (Filter_Mode))
                       & Dasyure_Log.Field
                         ("viewer",
                          (if Viewer_UID = "" then "n/a" else Viewer_UID))
                       & Dasyure_Log.Field ("object-id", ID)
                       & Dasyure_Log.Field ("actor", Actor_ID (Object))
                       & Dasyure_Log.Field ("retry", "false"),
                     Required_Fields =>
                       "filter,viewer,object-id,actor,retry");
               end if;

               if Filter_OK
                 and then Is_Timeline_Status_Type (Kind)
                 and then not Dasyure_Storage.Is_Instance_Blocked
                   (Config, ID)
                 and then
                   (Name = ""
                    or else Kind in "Page" | "Video" | "Audio" | "Event")
                 and then not Already_Seen (Ref_MD5)
               then
                  declare
                     Display_Object : constant Dasyure_JSON.Value := Object;
                  begin
                     declare
                        Payload : constant String :=
                          With_Private_State
                            (Status
                               (Config,
                                Display_Object,
                                Viewer_UID),
                             Private_State);
                     begin
                     if Payload /= "" then
                        Payloads.Append (To_Unbounded_String (Payload));
                        Count := Count + 1;
                     end if;
                     end;
                  end;
               end if;
            end;
         end if;
      end Process_Reference;
   begin
      if Limit_Text /= "" then
         Limit := Natural'Value (Limit_Text);
      end if;
      if Limit = 0 then
         Limit := 20;
      end if;

      if not Dasyure_FS.Exists (Path) then
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.timeline",
            Event   => "empty",
            Reason  => "missing-index",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 7064,
            Site    => "xulf-ceead66b-303c-40d1-82b6-1af19eaf92aa",
            Extra   =>
              Dasyure_Log.Field ("index_path", Path)
              & Dasyure_Log.Field
                ("public_only", (if Public_Only then "true" else "false"))
              & Dasyure_Log.Field
                ("md5_refs", (if MD5_Refs then "true" else "false"))
              & Dasyure_Log.Field
                ("viewer", (if Viewer_UID = "" then "(none)" else Viewer_UID)),
            Required_Fields =>
              "index_path,public_only,md5_refs,viewer");
         return "[]";
      end if;

      if not Lines.Is_Empty then
         if Ascending then
            for Cursor in Lines.First_Index .. Lines.Last_Index loop
               exit when Stop or else Count >= Limit;
               Process_Reference (To_String (Lines.Element (Cursor)));
            end loop;
         else
            for Cursor in reverse Lines.First_Index .. Lines.Last_Index loop
               exit when Stop or else Count >= Limit;
               Process_Reference (To_String (Lines.Element (Cursor)));
            end loop;
         end if;
      end if;

      if not Payloads.Is_Empty then
         if Ascending then
            for Cursor in reverse Payloads.First_Index .. Payloads.Last_Index loop
               if Length (Result) > 1 then
                  Append (Result, ",");
               end if;
               Append (Result, To_String (Payloads.Element (Cursor)));
            end loop;
         else
            for Cursor in Payloads.First_Index .. Payloads.Last_Index loop
               if Length (Result) > 1 then
                  Append (Result, ",");
               end if;
               Append (Result, To_String (Payloads.Element (Cursor)));
            end loop;
         end if;
      end if;

      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.timeline",
         Event   => "result",
         Reason  => "timeline-index-read",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 6956,
         Site    => "xulf-e70ab24a-e9fe-4b51-97bb-d438cc9431bb",
         Extra   =>
           Dasyure_Log.Field ("index-path", Path)
           & Dasyure_Log.Field ("index-lines", Natural (Lines.Length))
           & Dasyure_Log.Field ("scanned", Scanned_Count)
           & Dasyure_Log.Field ("files-read", Files_Read_Count)
           & Dasyure_Log.Field ("emitted", Count)
           & Dasyure_Log.Field ("limit", Limit)
           & Dasyure_Log.Field
             ("public-only", (if Public_Only then "true" else "false"))
           & Dasyure_Log.Field
             ("md5-refs", (if MD5_Refs then "true" else "false"))
           & Dasyure_Log.Field
             ("viewer", (if Viewer_UID = "" then "n/a" else Viewer_UID)),
         Required_Fields =>
           "index-path,index-lines,scanned,files-read,emitted,limit,"
           & "public-only,md5-refs,viewer");

      Append (Result, "]");
      return To_String (Result);
   exception
      when Error : others =>
         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.timeline",
            Event   => "failed",
            Reason  => "exception",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 6983,
            Site    => "xulf-348deada-e0c5-4573-89e9-5a0793da2e7c",
            Extra   =>
              Dasyure_Log.Field ("index-path", Path)
              & Dasyure_Log.Field ("scanned", Scanned_Count)
              & Dasyure_Log.Field ("files-read", Files_Read_Count)
              & Dasyure_Log.Field ("emitted", Count)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error)),
            Required_Fields =>
              "index-path,scanned,files-read,emitted,error");
         return "[]";
   end Timeline;

   function Conversations
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String) return String
   is
      User  : Dasyure_Storage.User;
      IDs : Dasyure_JSON.Value;
      Has_More : Boolean;
      Query_Status : Dasyure_Local_Timeline_Query.Query_Status;
      Limit_Text : constant String := Dasyure_HTTP_Request.Parameter (Request, "limit");
      Max_ID : constant String := Masto_ID_MD5 (Dasyure_HTTP_Request.Parameter (Request, "max_id"));
      Limit : Natural := 20;
      Count : Natural := 0;
      Direct_Count : Natural := 0;
      After_Max : Boolean := Max_ID = "";
      Result : Unbounded_String := To_Unbounded_String ("[");
      First : Boolean := True;

      procedure Set_Limit is
      begin
         if Limit_Text /= "" then
            Limit := Natural'Value (Limit_Text);
         end if;

         if Limit = 0 or else Limit > 80 then
            Limit := 20;
         end if;
      exception
         when others =>
            Limit := 20;
      end Set_Limit;

      procedure Add_Conversation (Object : Dasyure_JSON.Value) is
         ID : constant String := String_Field (Object, "id");
         MD5 : constant String := GNAT.MD5.Digest (ID);
         Actor : constant String := Actor_ID (Object);
         Account : constant String := Account_For_Actor (Config, Actor, UID);
         Last_Status : constant String := Status (Config, Object, UID);
      begin
         if ID = "" or else Last_Status = "" then
            return;
         end if;

         if not First then
            Append (Result, ",");
         end if;
         First := False;

         Append
           (Result,
            "{""id"":"
            & JSON_String (MD5)
            & ",""unread"":false,""accounts"":");

         if Account = "" then
            Append (Result, "[]");
         else
            Append (Result, "[");
            Append (Result, Account);
            Append (Result, "]");
         end if;

         Append (Result, ",""last_status"":");
         Append (Result, Last_Status);
         Append (Result, "}");
         Count := Count + 1;
      end Add_Conversation;
   begin
      Set_Limit;

      if not Dasyure_Storage.Open_User (Config, UID, User) then
         return "[]";
      end if;

      Dasyure_Local_Timeline_Query.Read_URIs
        (Target    => Dasyure_Local_Delivery.User_Target
           (User, Dasyure_Local_Delivery.Home_Timeline),
         Max_Items => Dasyure_Local_Timeline_Query.Max_Query_Items,
         URIs      => IDs,
         Has_More  => Has_More,
         Status    => Query_Status);
      if Query_Status not in Dasyure_Local_Timeline_Query.Query_Read
        | Dasyure_Local_Timeline_Query.Query_Empty
      then
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.conversations",
            Event   => "failed",
            Reason  => "materialized-home-read-failed",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 1,
            Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field
                ("query-status",
                 Dasyure_Local_Timeline_Query.Query_Status'Image
                   (Query_Status))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "uid,query-status,retry");
         return "[]";
      end if;

      if Dasyure_JSON.Length (IDs) > 0 then
         for Cursor in 1 .. Dasyure_JSON.Length (IDs) loop
            exit when Count >= Limit;
            declare
               Item : constant Dasyure_JSON.Value :=
                 Dasyure_JSON.Get (IDs, Cursor);
               Ref : constant String :=
                 (if Dasyure_JSON.Kind (Item) = Dasyure_JSON.String_Value
                  then String'(Dasyure_JSON.Get (Item)) else "");
               Ref_MD5 : constant String := GNAT.MD5.Digest (Ref);
               Object : Dasyure_JSON.Value;
            begin
               if Max_ID /= "" and then not After_Max then
                  if Ref_MD5 = Max_ID then
                     After_Max := True;
                  end if;
               elsif Dasyure_Storage.Get_Object (Config, Ref, Object)
                 and then Is_Timeline_Status_Type
                   (String_Field (Object, "type"))
                 and then Visibility (Object) = "direct"
                 and then Viewer_Allows_Timeline_Object
                   (Config, Object, True, User)
               then
                  Direct_Count := Direct_Count + 1;
                  Add_Conversation (Object);
               end if;
            end;
         end loop;
      end if;

      Append (Result, "]");

      Dasyure_Log.Debug_XULF
        (Context => "mastoapi.conversations",
         Event   => "result",
         Reason  => "materialized-home-read",
         File    => "src/http/dasyure_mastoapi.adb",
         Line    => 7685,
         Site    => "xulf-efa32da7-2d87-4f1b-a67d-12b86d5864ab",
         Extra   =>
           Dasyure_Log.Field ("uid", UID)
           & Dasyure_Log.Field
             ("home-items", Dasyure_JSON.Length (IDs))
           & Dasyure_Log.Field
             ("truncated", (if Has_More then "true" else "false"))
           & Dasyure_Log.Field ("direct", Integer (Direct_Count))
           & Dasyure_Log.Field ("emitted", Integer (Count))
           & Dasyure_Log.Field ("limit", Integer (Limit)),
         Required_Fields =>
           "uid,home-items,truncated,direct,emitted,limit");

      return To_String (Result);
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "mastoapi.conversations",
            Event   => "failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 7704,
         Extra   =>
              Dasyure_Log.Field ("uid", UID)
              & Dasyure_Log.Field
                ("error", Ada.Exceptions.Exception_Information (Error)));
         return "[]";
   end Conversations;

   function Account_Statuses
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config;
      UID     : String;
      Viewer_UID : String := "") return Dasyure_HTTP_Response.Data
   is
   begin
      return Materialized_Timeline_Response
        (Request    => Request,
         Config     => Config,
         UID        => UID,
         Timeline   => Dasyure_Local_Delivery.Authored_Timeline,
         Endpoint   => "/api/v1/accounts/" & UID & "/statuses",
         Reader_UID => (if Is_Authenticated (Viewer_UID) then Viewer_UID
                        else ""));
   end Account_Statuses;

   function Private_UI_Action_Post
     (Request  : Dasyure_HTTP_Request.Data;
      Payload  : String;
      Data     : Dasyure_JSON.Value;
      URI      : String;
      Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return Dasyure_HTTP_Response.Data
   is
      User : Dasyure_Storage.User;
   begin
      if not Is_Authenticated (Auth_UID)
        or else not Dasyure_Request_Auth.Is_Private_UI_Request (Request)
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return HTML_Unauthorized;
      end if;

      if URI = "/api/v1/dasyure/webfinger-aliases/create" then
         declare
            Alias : constant String :=
              Post_Parameter (Request, Payload, Data, "alias");
            Success : Boolean := False;
            Error   : Dasyure_Storage.Text;
         begin
            Dasyure_Webfinger_Aliases.Add
              (Config, User, Alias, Success, Error);
            if not Success then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S422,
                  "{""error"":" & JSON_String (To_String (Error)) & "}",
                  "application/json");
            end if;
            return Dasyure_HTTP_Response.Build
              ("application/json",
               String'(Dasyure_JSON.Write
                 (Dasyure_Webfinger_Aliases.List_JSON (User))));
         end;
      elsif URI = "/api/v1/dasyure/webfinger-aliases/delete" then
         declare
            Alias : constant String :=
              Post_Parameter (Request, Payload, Data, "alias");
            Success : Boolean := False;
            Error   : Dasyure_Storage.Text;
         begin
            Dasyure_Webfinger_Aliases.Remove
              (User, Alias, Success, Error);
            if not Success then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S422,
                  "{""error"":" & JSON_String (To_String (Error)) & "}",
                  "application/json");
            end if;
            return Dasyure_HTTP_Response.Build
              ("application/json",
               String'(Dasyure_JSON.Write
                 (Dasyure_Webfinger_Aliases.List_JSON (User))));
         end;
      elsif URI = "/api/v1/dasyure/settings" then
         return Dasyure_UI.Save_Settings
           (Request, User, Config, API_Mode => True);
      elsif URI = "/api/v1/dasyure/erase" then
         --  "Delete from the server": the administrator's alone.  The
         --  post is named by its status id; one no longer in object/
         --  (only its copies are left) by its uri, which must be the id's.
         if not Dasyure_Instance_Health_Helpers.Is_Instance_Admin
           (Auth_UID, To_String (Config.Admin_Account))
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S403,
               "{""error"":""forbidden""}", "application/json");
         end if;
         declare
            MD5 : constant String := Masto_ID_MD5
              (Post_Parameter (Request, Payload, Data, "id"));
            URI_Param : constant String :=
              Post_Parameter (Request, Payload, Data, "uri");
            Object : Dasyure_JSON.Value;
            ID : constant String :=
              (if MD5 = "" then ""
               elsif Dasyure_Storage.Get_Object_By_MD5
                 (Config, MD5, Object)
                 and then String_Field (Object, "id") /= ""
               then String_Field (Object, "id")
               elsif URI_Param /= "" and then GNAT.MD5.Digest (URI_Param) = MD5
               then URI_Param
               else "");
            Result : Dasyure_Queue.Erase_Result;
         begin
            if ID = "" then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404,
                  "{""error"":""not found""}", "application/json");
            end if;
            Result := Dasyure_Queue.Erase_Post (Config, ID, Auth_UID);
            if Result.Local then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S422,
                  "{""error"":""a post of this server is deleted by its author""}",
                  "application/json");
            end if;
            return Dasyure_HTTP_Response.Acknowledge
              ((if Result.Complete then Dasyure_HTTP_Messages.S200
                else Dasyure_HTTP_Messages.S500),
               "{""complete"":" & (if Result.Complete then "true" else "false")
               & (if Result.Complete then ""
                  else ",""error"":""not everything could be removed:"
                       & " the log says what; delete it again""")
               & ",""copies"":" & Natural'Image (Result.Copies)
               & ",""ignored"":" & Natural'Image (Result.Ignored) & "}",
               "application/json");
         end;
      end if;

      declare
         Masto_ID : constant String :=
           Post_Parameter (Request, Payload, Data, "id");
         MD5 : constant String := Masto_ID_MD5 (Masto_ID);
         Object : Dasyure_JSON.Value;
      begin
         if MD5 = ""
           or else not Dasyure_Storage.Get_Object_By_MD5
             (Config, MD5, Object)
         then
            return Dasyure_HTTP_Response.Acknowledge
              (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
         end if;

         declare
            ID : constant String := String_Field (Object, "id");
         begin
            if ID = "" then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
            end if;

            if URI = "/api/v1/dasyure/hide" then
               declare
                  Success : constant Boolean :=
                    (if Dasyure_Storage.Is_Draft_Object (User, ID)
                     then Dasyure_Storage.Delete_Draft_Object (User, ID)
                     elsif Dasyure_Storage.Is_Scheduled_Object (User, ID)
                     then Dasyure_Storage.Delete_Scheduled_Object (User, ID)
                     else Dasyure_Storage.Hide_Object
                       (Config, User, ID));
               begin
                  if not Success then
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S500,
                        "" & ASCII.LF,
                        "application/json");
                  end if;

                  return Dasyure_HTTP_Response.Build ("application/json", "{}");
               end;
            elsif URI = "/api/v1/dasyure/gallery/add"
              or else URI = "/api/v1/dasyure/gallery/remove"
            then
               declare
                  Adding : constant Boolean :=
                    URI = "/api/v1/dasyure/gallery/add";
                  Date : Long_Long_Integer := 0;
               begin
                  if Adding then
                     if not Forum_Shows
                       (Config, Auth_UID, User, Object, Hidden_Too => True)
                     then
                        return Dasyure_HTTP_Response.Acknowledge
                          (Dasyure_HTTP_Messages.S404,
                           "{""error"":""not found""}", "application/json");
                     elsif Image_Count
                       (Dasyure_JSON.Read
                          (Media_Attachments (Config, Object))) = 0
                     then
                        return Dasyure_HTTP_Response.Acknowledge
                          (Dasyure_HTTP_Messages.S422,
                           "{""error"":""this post has no pictures""}",
                           "application/json");
                     end if;
                     begin
                        Date := Long_Long_Integer
                          (Ada.Calendar.Conversions.To_Unix_Time
                             (Dasyure_Queue.Parse_ISO_UTC
                                (String_Field (Object, "published"))));
                     exception
                        --  Dasyure_Gallery takes the time of the choice.
                        when others => Date := 0;
                     end;
                  end if;
                  if not
                    (if Adding
                     then Dasyure_Gallery.Add
                       (Config, Auth_UID, ID, Date, Unix_Now)
                     else Dasyure_Gallery.Remove (Config, Auth_UID, ID))
                  then
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S503,
                        "{""error"":""not written: try again""}",
                        "application/json");
                  end if;
                  return Dasyure_HTTP_Response.Build
                    ("application/json",
                     "{""in_gallery"":" & (if Adding then "true" else "false")
                     & "}");
               end;
            elsif URI = "/api/v1/dasyure/publish-draft" then
               declare
                  Now : constant String := ISO_UTC (Ada.Calendar.Clock);
                  Published : constant String :=
                    String_Field (Object, "published");
                  Future : constant Boolean :=
                    Published /= "" and then Published > Now;
                  Success : Boolean := False;
               begin
                  if not Dasyure_Storage.Is_Draft_Object (User, ID)
                    or else not Dasyure_ActivityPub_Helpers.Owns_Object_ID
                      (To_String (User.Actor), ID)
                  then
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S404,
                        "" & ASCII.LF,
                        "application/json");
                  end if;

                  if Future then
                     Success :=
                       Dasyure_Storage.Schedule_Object
                         (Config, User, ID, Object)
                       and then
                         Dasyure_Storage.Delete_Draft_Object (User, ID);
                  else
                     Dasyure_JSON.Set_Field (Object, "published", Now);
                     Success :=
                       Dasyure_Storage.Overwrite_Object
                         (Config, ID, Object)
                       and then Dasyure_Queue.Enqueue_Note_Activity
                         (Config, User, Object, "Create")
                       and then
                         Dasyure_Storage.Delete_Draft_Object (User, ID);
                  end if;

                  if not Success then
                     return Dasyure_HTTP_Response.Acknowledge
                       (Dasyure_HTTP_Messages.S500,
                        "" & ASCII.LF,
                        "application/json");
                  end if;

                  return Dasyure_HTTP_Response.Build
                    ("application/json",
                     With_Private_State
                       (Status (Config, Object, Auth_UID),
                        (if Future then "scheduled" else "")));
               end;
            end if;
         end;
      end;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Private_UI_Action_Post;

   --  The account Auth_UID moved to, "" when it did not or nobody is
   --  signed in.
   function Moved_To_Of
     (Config   : Dasyure_Server_Config.Server_Config;
      Auth_UID : String) return String
   is
      User : Dasyure_Storage.User;
   begin
      if Auth_UID = ""
        or else not Dasyure_Storage.Open_User (Config, Auth_UID, User)
      then
         return "";
      end if;
      return To_String (User.Moved_To);
   exception
      when others =>
         return "";
   end Moved_To_Of;

   function Moved_Refusal (Moved_To : String)
     return Dasyure_HTTP_Response.Data
   is
      Body_JSON : Dasyure_JSON.Value := Dasyure_JSON.Create_Object;
   begin
      Dasyure_JSON.Set_Field
        (Body_JSON, "error",
         "This account has moved to " & Moved_To & " and is read-only.");
      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S403,
         Dasyure_JSON.Write (Body_JSON), "application/json");
   end Moved_Refusal;

   function Outside_Scopes return Dasyure_HTTP_Response.Data is
     (Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S403,
         "{""error"":""This action is outside the authorized scopes""}",
         "application/json"));

   function Handle_Get
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      URI : constant String := Canonical_API_URI (Request);
      Auth_UID : constant String :=
        Dasyure_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if Starts_With (URI, "/api/")
        and then Dasyure_Request_Auth.Scope_Refused
          (Request, Config, True, Strip_Query (URI))
      then
         return Outside_Scopes;
      end if;
      if Starts_With (Strip_Query (URI), "/oauth/") then
         return Dasyure_OAuth.Handle_Get (Request, Config);
      elsif URI = "/api/v1/accounts/verify_credentials" then
         if not Is_Authenticated (Auth_UID)
         then
            Dasyure_Log.Info_XULF
              (Context => "mastoapi.get",
               Event   => "reject",
               Reason  => "authentication-required",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 7474,
               Site    => "xulf-a9dcded7-9c7d-4672-8177-3922e4cf56b3",
               Extra   =>
                 Dasyure_Log.Field ("endpoint", "verify_credentials")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("uid", "n/a"),
               Required_Fields => "endpoint,uri,uid");
            return HTML_Unprocessable;
         end if;

         declare
            Payload : Unbounded_String :=
              To_Unbounded_String (Credentials (Config, Auth_UID));
         begin
            if Payload = Null_Unbounded_String then
               delay 0.05;
               Payload :=
                 To_Unbounded_String (Credentials (Config, Auth_UID));
            end if;

            if Payload /= Null_Unbounded_String then
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.get",
                  Event   => "ok",
                  Reason  => "credentials-found",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 7500,
                  Site    => "xulf-62890b25-7491-4ebd-ad7e-a05d41e7341e",
                  Extra   =>
                    Dasyure_Log.Field ("endpoint", "verify_credentials")
                    & Dasyure_Log.Field ("uri", URI)
                    & Dasyure_Log.Field ("uid", Auth_UID),
                  Required_Fields => "endpoint,uri,uid");
               return Dasyure_HTTP_Response.Build
                 ("application/json", To_String (Payload));
            end if;
         end;

         Dasyure_Log.Info_XULF
           (Context => "mastoapi.get",
            Event   => "reject",
            Reason  => "credentials-empty",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 7518,
            Site    => "xulf-a2ab0f7f-5141-43c7-b9e6-e4b02b39c33a",
            Extra   =>
              Dasyure_Log.Field ("endpoint", "verify_credentials")
              & Dasyure_Log.Field ("uri", URI)
              & Dasyure_Log.Field ("uid", Auth_UID),
            Required_Fields => "endpoint,uri,uid");
         return Dasyure_HTTP_Response.Acknowledge
           (Dasyure_HTTP_Messages.S422, "" & ASCII.LF, "application/json");
      elsif URI = "/api/v1/accounts/relationships" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unprocessable;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Relationships (Request, Config, Auth_UID));
      elsif URI = "/api/v1/timelines/home" then
         if not Is_Authenticated (Auth_UID) then
            Dasyure_Log.Info_XULF
              (Context => "mastoapi.get",
               Event   => "reject",
               Reason  => "authentication-required",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 7535,
               Site    => "xulf-4a34751f-cb7f-4446-b263-bdcac053a288",
               Extra   =>
                 Dasyure_Log.Field ("endpoint", "home")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("uid", "n/a"),
               Required_Fields => "endpoint,uri,uid");
            return HTML_Unauthorized;
         end if;

         return Materialized_Timeline_Response
           (Request  => Request,
            Config   => Config,
            UID      => Auth_UID,
            Timeline => Dasyure_Local_Delivery.Home_Timeline,
            Endpoint => "/api/v1/timelines/home",
            Home_Filtering => True);
      elsif Strip_Query (URI) in "/api/v1/dasyure/forum/home"
                               | "/api/v1/dasyure/forum/yours"
        or else Starts_With (URI, "/api/v1/dasyure/forum/tag/")
      then
         return Forum_Page (Request, Config, Auth_UID, Strip_Query (URI));
      elsif Strip_Query (URI) = "/api/v1/dasyure/gallery" then
         return Gallery_Page (Request, Config, Auth_UID);
      elsif Strip_Query (URI) = "/api/v1/dasyure/groups/followed" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         declare
            Reader : Dasyure_Storage.User;
         begin
            if not Dasyure_Storage.Open_User (Config, Auth_UID, Reader) then
               return HTML_Unauthorized;
            end if;
            return Dasyure_HTTP_Response.Build
              ("application/json",
               Dasyure_JSON.Write
                 (Dasyure_Queue.Followed_Group_Choices (Config, Reader)));
         end;
      elsif URI = "/api/v1/dasyure/groups" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Materialized_Timeline_Response
           (Request  => Request,
            Config   => Config,
            UID      => Auth_UID,
            Timeline => Dasyure_Local_Delivery.Groups_Timeline,
            Endpoint => "/api/v1/dasyure/groups");
      elsif URI = "/api/v1/lists" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Masto_Lists (Config, Auth_UID));
      elsif Starts_With (URI, "/api/v1/lists/") then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         declare
            Path : constant String := Strip_Query (URI);
            ID   : constant String :=
              Path (Path'First + 14 .. Path'Last);
            Slash : constant Natural := Ada.Strings.Fixed.Index (ID, "/");
         begin
            if Slash = 0 then
               return Dasyure_HTTP_Response.Build
                 ("application/json", Masto_Lists (Config, Auth_UID, ID));
            elsif ID (Slash + 1 .. ID'Last) = "accounts" then
               return Dasyure_HTTP_Response.Build
                 ("application/json",
                  List_Accounts
                    (Config, Auth_UID, ID (ID'First .. Slash - 1)));
            end if;
         end;
      elsif Strip_Query (URI) = "/api/v1/custom_emojis" then
         --  Handed on as it was built, on the heap: 1.5 MB as a String
         --  stayed on the HTTP task's secondary stack for good.
         return Dasyure_HTTP_Response.Build
           ("application/json",
            UString_Message => Custom_Emojis
              (Config, Query => Dasyure_HTTP_Request.Parameter (Request, "q")));
      elsif URI = "/api/v1/instance" then
         return Dasyure_HTTP_Response.Build ("application/json", Instance (Config));
      elsif URI = "/api/v2/instance" then
         return Dasyure_HTTP_Response.Build ("application/json", Instance_V2 (Config));
      elsif URI = "/api/v1/instance/peers" then
         return Dasyure_HTTP_Response.Build ("application/json", Peers (Config));
      elsif URI = "/api/v1/instance/extended_description" then
         return Dasyure_HTTP_Response.Build
           ("application/json", Extended_Description (Config));
      elsif Strip_Query (URI) = "/api/v1/conversations" then
         if not Is_Authenticated (Auth_UID) then
            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.conversations",
               Event   => "empty",
               Reason  => "unauthenticated",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 8168,
               Site    => "xulf-e0fd4278-8928-4822-88e7-1143801efa3f",
               Extra   => Dasyure_Log.Field ("uri", URI),
               Required_Fields => "uri");
            return Dasyure_HTTP_Response.Build ("application/json", "[]");
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Conversations (Request, Config, Auth_UID));
      elsif URI = "/api/v1/timelines/public" then
         if not Is_Authenticated (Auth_UID)
         then
            Dasyure_Log.Info_XULF
              (Context => "mastoapi.get",
               Event   => "reject",
               Reason  => "authentication-required",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 8496,
               Site    => "xulf-2df09f72-a3b6-4fd8-a387-8fa7dceda9f6",
               Extra   =>
                 Dasyure_Log.Field ("endpoint", "federated-timeline")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("uid", "n/a")
                 & Dasyure_Log.Field
                   ("authorization-header",
                    (if Dasyure_HTTP_Fields.Get_Values
                       (Dasyure_HTTP_Request.Header (Request), "authorization") = ""
                     then "absent"
                     else "present"))
                 & Dasyure_Log.Field
                   ("private-ui-request",
                    (if Dasyure_Request_Auth.Is_Private_UI_Request (Request)
                     then "true"
                     else "false")),
               Required_Fields =>
                 "endpoint,uri,uid,authorization-header,private-ui-request");
            return HTML_Unauthorized;
         end if;

         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.get",
            Event   => "dispatch",
            Reason  => "authenticated-federated-timeline",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 8523,
            Site    => "xulf-0ee08737-a6d9-4abd-aaba-7ec0c00714d7",
            Extra   =>
              Dasyure_Log.Field ("endpoint", "federated-timeline")
              & Dasyure_Log.Field ("uri", URI)
              & Dasyure_Log.Field ("viewer", Auth_UID),
            Required_Fields => "endpoint,uri,viewer");
         return Materialized_Timeline_Response
           (Request    => Request,
            Config     => Config,
            UID        => "",
            Timeline   => Dasyure_Local_Delivery.Federated_Timeline,
            Endpoint   => "/api/v1/timelines/public",
            Viewer_UID => Auth_UID);
      elsif Starts_With (URI, "/api/v1/timelines/tag/") then
         declare
            Path : constant String := Strip_Query (URI);
            Tag  : constant String :=
              Path (Path'First + 22 .. Path'Last);
         begin
            return Dasyure_HTTP_Response.Build
              ("application/json",
               Timeline
                 (Request, Config, Timeline_Index_Path (Config, Tag), True));
         end;
      elsif Starts_With (URI, "/api/v1/timelines/list/") then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Misdirected;
         end if;

         declare
            Path : constant String := Strip_Query (URI);
            ID   : constant String :=
              Path (Path'First + 23 .. Path'Last);
         begin
            if ID = "" or else not Is_Hex_String (ID) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S404, "{}", "application/json");
            end if;
            return Materialized_Timeline_Response
              (Request => Request,
               Config => Config,
               UID => Auth_UID,
               Timeline => Dasyure_Local_Delivery.Home_Timeline,
               Endpoint => "/api/v1/timelines/list/" & ID,
               List_ID => ID);
         end;
      elsif URI = "/api/v1/bookmarks" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         declare
            Bookmark_Index : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
                    Auth_UID),
                 "bookmark.idx");
         begin
            return Dasyure_HTTP_Response.Build
              ("application/json",
               Timeline (Request, Config, Bookmark_Index, False, False, Auth_UID));
         end;
      elsif URI = "/api/v1/dasyure/admirations"
        or else URI = "/api/v1/dasyure/drafts"
        or else URI = "/api/v1/dasyure/scheduled"
      then
         if not Is_Authenticated (Auth_UID)
           or else not Dasyure_Request_Auth.Is_Private_UI_Request (Request)
         then
            return HTML_Unauthorized;
         end if;

         declare
            Cache : constant String :=
              (if URI = "/api/v1/dasyure/admirations" then "admire"
               elsif URI = "/api/v1/dasyure/drafts" then "draft"
               else "sched");
            State : constant String :=
              (if Cache = "draft" then "draft"
               elsif Cache = "sched" then "scheduled"
               else "");
            Index_Path : constant String :=
              Ada.Directories.Compose
                (Ada.Directories.Compose
                   (Ada.Directories.Compose
                      (To_String (Config.Basedir), "user"),
                    Auth_UID),
                 Cache & ".idx");
         begin
            return Dasyure_HTTP_Response.Build
              ("application/json",
               Timeline
                 (Request,
                  Config,
                  Index_Path,
                  False,
                  False,
                  Auth_UID,
                  State));
         end;
      elsif URI = "/api/v1/follow_requests" then
         if Is_Authenticated (Auth_UID) then
            return Dasyure_HTTP_Response.Build
              ("application/json", Follow_Requests (Config, Auth_UID));
         end if;
      elsif URI = "/api/v1/announcements" then
         if Is_Authenticated (Auth_UID) then
            return Dasyure_HTTP_Response.Build
              ("application/json", Announcements (Config, Auth_UID));
         end if;
      elsif URI = "/api/v1/notifications" then
         if not Is_Authenticated (Auth_UID) then
            Dasyure_Log.Info_XULF
              (Context => "mastoapi.get",
               Event   => "reject",
               Reason  => "authentication-required",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 7775,
               Site    => "xulf-af022718-ffee-4c19-92ba-d005591cd3e2",
               Extra   =>
                 Dasyure_Log.Field ("endpoint", "notifications")
                 & Dasyure_Log.Field ("uri", URI)
                 & Dasyure_Log.Field ("uid", "n/a"),
               Required_Fields => "endpoint,uri,uid");
            return HTML_Unauthorized;
         end if;

         Dasyure_Log.Debug_XULF
           (Context => "mastoapi.get",
            Event   => "dispatch",
            Reason  => "notifications",
            File    => "src/http/dasyure_mastoapi.adb",
            Line    => 7788,
            Site    => "xulf-a7ebff79-e774-4cd2-a4df-20ba7048b0c4",
            Extra   =>
              Dasyure_Log.Field ("endpoint", "notifications")
              & Dasyure_Log.Field ("uri", URI)
              & Dasyure_Log.Field ("uid", Auth_UID),
            Required_Fields => "endpoint,uri,uid");
         return Materialized_Timeline_Response
           (Request             => Request,
            Config              => Config,
            UID                 => Auth_UID,
            Timeline            => Dasyure_Local_Delivery.Notifications_Timeline,
            Endpoint            => "/api/v1/notifications",
            Filter_Notifications => True);
      elsif Starts_With (URI, "/api/v1/statuses/") then
         return Status_By_Path (URI, Config, Auth_UID);
      elsif URI = "/api/v1/markers" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Markers_Get (Request, Config, Auth_UID));
      elsif URI = "/api/v1/followed_tags" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Followed_Tags (Config, Auth_UID));
      elsif URI = "/api/v2/search" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Search_Result (Request, Config, Auth_UID));
      elsif URI = "/api/v1/filters"
        or else URI = "/api/v2/filters"
        or else URI = "/api/v1/favourites"
        or else URI = "/api/v1/scheduled_statuses"
        or else URI = "/api/v1/trends/tags"
        or else URI = "/api/v1/trends/statuses"
      then
         return Dasyure_HTTP_Response.Build ("application/json", "[]");
      elsif URI = "/api/v1/mutes" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json", Account_Muted_List (Config, Auth_UID));
      elsif URI = "/api/v1/blocks" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Unauthorized;
         end if;

         return Dasyure_HTTP_Response.Build
           ("application/json",
            Account_Muted_List (Config, Auth_UID, Blocked => True));
      elsif URI = "/api/v1/preferences" then
         return Dasyure_HTTP_Response.Build ("application/json", "{}");
      elsif Strip_Query (URI) = "/api/v1/accounts/lookup" then
         return Lookup_Account (Request, Config, Auth_UID);
      elsif URI = "/api/v1/accounts/search" then
         return Account_Search (Request, Config, Auth_UID);
      elsif URI = "/api/v1/accounts/familiar_followers" then
         if not Is_Authenticated (Auth_UID) then
            return HTML_Not_Found;
         end if;

         return Dasyure_HTTP_Response.Build ("application/json", "[]");
      elsif URI'Length > 17
        and then URI (URI'First .. URI'First + 16) = "/api/v1/accounts/"
      then
         return Account_By_Path (URI, Request, Config, Auth_UID);
      end if;

      return HTML_Not_Found;
   end Handle_Get;

   function Handle_Post
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      URI : constant String := Canonical_API_URI (Request);
      Auth_UID : constant String :=
        Dasyure_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if Starts_With (URI, "/api/")
        and then Dasyure_Request_Auth.Scope_Refused
          (Request, Config, False, Strip_Query (URI))
      then
         return Outside_Scopes;
      end if;
      --  FEP-7628: a moved account is read-only.
      if Starts_With (URI, "/api/") and then Moved_To_Of (Config, Auth_UID) /= ""
      then
         return Moved_Refusal (Moved_To_Of (Config, Auth_UID));
      end if;
      if Dasyure_HTTP_Request.Content_Length (Request) > 0
        and then Dasyure_HTTP_Request.Binary_Size (Request) = 0
        and then not Dasyure_HTTP_Request.Is_Body_Uploaded (Request)
      then
         return Dasyure_HTTP_Response.Continue;
      end if;

      if Dasyure_HTTP_Request.Content_Length (Request) > 0 then
         declare
            Inbound_Check : constant Inbound_Check_Result :=
              Dasyure_HTTP_In_Boundary.Check_Request_Body
                (Request,
                 Dasyure_HTTP_In_Helpers.Mastodon_API_Request,
                 "mastoapi.post",
                 "presentation",
                 Allow_Empty => True);
         begin
            if not Dasyure_HTTP_In_Helpers.Inbound_Accepted
              (Inbound_Check)
            then
               return HTML_Bad_Request;
            end if;
         end;
      end if;

      declare
         --  AWS parses POST multipart file uploads into attachments.  Avoid
         --  materializing that body again when the attachment/parameter
         --  views already carry every field needed by the handlers.
         Payload : constant String :=
           (if Multipart_Boundary (Dasyure_HTTP_Request.Content_Type (Request)) /= ""
            then ""
            else Request_Body (Request));
         Data : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
         JSON_Parse_Failed : Boolean := False;
      begin
         if Dasyure_HTTP_In_Helpers.Is_JSON_Content_Type
           (Dasyure_HTTP_Request.Content_Type (Request))
           and then Payload /= ""
         then
            begin
               Data := Read (Payload);
            exception
               when others =>
                  Data := Dasyure_JSON.Create_Null;
                  JSON_Parse_Failed := True;
            end;
         end if;

         if JSON_Parse_Failed
           and then Starts_With (Strip_Query (URI), "/oauth/")
         then
            return HTML_Bad_Request;
         end if;

         if Strip_Query (URI) = "/api/v1/apps" then
            declare
               Name : constant String :=
                 Post_Parameter (Request, Payload, Data, "client_name");
               --  Mastodon takes redirect_uris as a list in JSON too; one
               --  is kept, as from a form.
               Redirect_List : constant Dasyure_JSON.Value :=
                 (if Dasyure_JSON.Kind (Data) = Dasyure_JSON.Object_Value
                  then Dasyure_JSON.Field (Data, "redirect_uris")
                  else Dasyure_JSON.Create_Null);
               Listed_Redirect : constant Boolean :=
                 Dasyure_JSON.Kind (Redirect_List) = Dasyure_JSON.Array_Value;
               Redirect_URI : constant String :=
                 (if Listed_Redirect
                  then (if Length (Redirect_List) = 1
                          and then Dasyure_JSON.Kind (Element (Redirect_List, 1))
                            = Dasyure_JSON.String_Value
                        then String'(Dasyure_JSON.Get (Element (Redirect_List, 1)))
                        else "")
                  else Post_Parameter (Request, Payload, Data, "redirect_uris"));
               --  Mastodon's name is scopes; scope is what this server read
               --  before.
               Scope : constant String :=
                 (if Post_Parameter (Request, Payload, Data, "scopes") /= ""
                  then Post_Parameter (Request, Payload, Data, "scopes")
                  else Post_Parameter (Request, Payload, Data, "scope"));
               Repeated_Redirect : constant Boolean :=
                 Dasyure_HTTP_In_Helpers.Is_Form_Content_Type
                   (Dasyure_HTTP_Request.Content_Type (Request))
                 and then Dasyure_Form_Boundary.Parameter_Count
                   (Payload, "redirect_uris") > 1;
               Client_ID : Unbounded_String;
               Client_Secret : constant String := Random_String ("secret");
               Config_VKey : constant String := To_String (Config.VKey);
               Vapid_Key : constant String :=
                 (if Config_VKey /= "" then Config_VKey
                  else Random_String ("vapid"));
               ID : constant String := Random_Name (16);
            begin
               if Name = "" or else Redirect_URI = "" or else Repeated_Redirect then
                  return HTML_Not_Found;
               end if;

               loop
                  Client_ID := To_Unbounded_String (Random_String ("client"));
                  exit when not App_Exists (Config, To_String (Client_ID));
               end loop;

               declare
                  CID : constant String := To_String (Client_ID);
                  Response_Payload : constant String :=
                    "{""name"":"
                    & JSON_String (Name)
                    & ",""redirect_uri"":"
                    & JSON_String (Redirect_URI)
                    & ",""client_id"":"
                    & JSON_String (CID)
                    & ",""client_secret"":"
                    & JSON_String (Client_Secret)
                    & ",""vapid_key"":"
                    & JSON_String (Vapid_Key)
                    & ",""id"":"
                    & JSON_String (ID)
                    & ",""client_secret_expires_at"":0}";
                  Stored_Payload : constant String :=
                    "{""name"":"
                    & JSON_String (Name)
                    & ",""redirect_uri"":"
                    & JSON_String (Redirect_URI)
                    & ",""client_id"":"
                    & JSON_String (CID)
                    & ",""client_secret"":"
                    & JSON_String (Client_Secret)
                    & ",""vapid_key"":"
                    & JSON_String (Vapid_Key)
                    & ",""id"":"
                    & JSON_String (ID)
                    & ",""client_secret_expires_at"":0,"
                    & """scope"":"
                    & JSON_String (if Scope /= "" then Scope else "read")
                    & "}";
               begin
                  if Write_File (App_Path (Config, CID), Stored_Payload) then
                     return Dasyure_HTTP_Response.Build
                       ("application/json", Response_Payload);
                  end if;

                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
               end;
            end;
         elsif URI = "/api/v1/media" or else URI = "/api/v2/media" then
            return Create_Media (Request, Payload, Data, Config, Auth_UID);
         elsif URI = "/api/v1/push/subscription" then
            return Push_Subscription_Post (Request, Payload, Data, Auth_UID);
         elsif URI = "/api/v1/dasyure/forum/read" then
            return Forum_Read (Config, Auth_UID, Data);
         elsif Starts_With
           (Strip_Query (URI), "/api/v1/dasyure/")
         then
            return Private_UI_Action_Post
              (Request, Payload, Data, URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/polls/") then
            return Poll_Vote_Post
              (Request, Payload, Data, URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/statuses/") then
            return Status_Action_Post (URI, Config, Auth_UID);
         elsif Starts_With
           (Strip_Query (URI), "/api/v1/follow_requests/")
         then
            return Follow_Request_Action_Post (URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/tags/") then
            return Tag_Action_Post (URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/accounts/") then
            return Account_Action_Post (URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/conversations/")
           and then Ends_With (Strip_Query (URI), "/read")
         then
            if not Is_Authenticated (Auth_UID) then
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.conversations",
                  Event   => "read-reject",
                  Reason  => "unauthorized",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 8530,
               Site    => "xulf-184378c2-f3fa-4861-ad62-fe9017ed4f80",
               Extra   => Dasyure_Log.Field ("uri", URI),
               Required_Fields => "uri");
               return HTML_Unauthorized;
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.conversations",
               Event   => "read",
               Reason  => "conversation-mark-read",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 8541,
               Site    => "xulf-d068ea49-8519-439e-9b10-b0c6fa28e3f6",
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("uri", URI),
               Required_Fields => "uid,uri");
            return Dasyure_HTTP_Response.Build ("application/json", "{}");
         elsif URI = "/api/v1/lists" then
            return Lists_Post (Request, Payload, Data, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/lists/") then
            return List_Accounts_Post
              (Request, Payload, Data, URI, Config, Auth_UID);
         elsif URI = "/api/v1/statuses" then
            return Create_Status (Request, Payload, Data, Config, Auth_UID);
         elsif URI = "/api/v1/reports" then
            return Report_Create (Request, Payload, Data, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/oauth/") then
            return Dasyure_OAuth.Handle_Post
              (Request, Payload, Data, Config);
         elsif URI = "/api/v1/markers" then
            if not Is_Authenticated (Auth_UID) then
               return Dasyure_HTTP_Response.Build ("application/json", "{}");
            end if;

            declare
               Home_Marker : constant String :=
                 Nested_Post_Parameter
                   (Request, Payload, Data, "home", "last_read_id");
               Notify_Marker : constant String :=
                 Nested_Post_Parameter
                   (Request, Payload, Data, "notifications", "last_read_id");
            begin
               return Dasyure_HTTP_Response.Build
                 ("application/json",
                  Markers_Set
                    (Config, Auth_UID, Home_Marker, Notify_Marker));
            end;
         elsif Starts_With (URI, "/api/v1/notifications/")
           and then URI'Length > 30
           and then URI (URI'Last - 7 .. URI'Last) = "/dismiss"
         then
            if not Is_Authenticated (Auth_UID) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
            end if;
            return Notification_Dismiss
              (Config, Auth_UID,
               URI (URI'First + 22 .. URI'Last - 8));
         elsif URI = "/api/v1/notifications/clear" then
            if not Is_Authenticated (Auth_UID) then
               return Dasyure_HTTP_Response.Acknowledge
                 (Dasyure_HTTP_Messages.S401, "" & ASCII.LF, "application/json");
            end if;

            declare
               User : Dasyure_Storage.User;
            begin
               if not Notifications_Clear (Config, Auth_UID) then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
               end if;

               if Dasyure_Storage.Open_User (Config, Auth_UID, User) then
                  declare
                     Ignored : constant Boolean :=
                       Dasyure_Storage.Timeline_Touch (User);
                  begin
                     null;
                  end;
               end if;

               return Dasyure_HTTP_Response.Build ("application/json", "{}");
            end;
         end if;
      end;

      if Starts_With (Strip_Query (URI), "/api/v1/")
        or else Starts_With (Strip_Query (URI), "/api/v2/")
      then
         return Dasyure_HTTP_Response.Build
           ("application/json", "", Dasyure_HTTP_Messages.S422);
      end if;

      return Dasyure_HTTP_Response.Acknowledge
        (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
   end Handle_Post;

   function Handle_Put
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      URI : constant String := Canonical_API_URI (Request);
      Auth_UID : constant String :=
        Dasyure_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if Starts_With (URI, "/api/")
        and then Dasyure_Request_Auth.Scope_Refused
          (Request, Config, False, Strip_Query (URI))
      then
         return Outside_Scopes;
      end if;
      --  FEP-7628: a moved account is read-only.
      if Starts_With (URI, "/api/") and then Moved_To_Of (Config, Auth_UID) /= ""
      then
         return Moved_Refusal (Moved_To_Of (Config, Auth_UID));
      end if;
      if Dasyure_HTTP_Request.Content_Length (Request) > 0
        and then Dasyure_HTTP_Request.Binary_Size (Request) = 0
        and then not Dasyure_HTTP_Request.Is_Body_Uploaded (Request)
      then
         return Dasyure_HTTP_Response.Continue;
      end if;

      if Dasyure_HTTP_Request.Content_Length (Request) > 0 then
         declare
            Inbound_Check : constant Inbound_Check_Result :=
              Dasyure_HTTP_In_Boundary.Check_Request_Body
                (Request,
                 Dasyure_HTTP_In_Helpers.Mastodon_API_Request,
                 "mastoapi.put",
                 "presentation",
                 Allow_Empty => True);
         begin
            if not Dasyure_HTTP_In_Helpers.Inbound_Accepted
              (Inbound_Check)
            then
               return HTML_Bad_Request;
            end if;
         end;
      end if;

      declare
         Payload : constant String := Request_Body (Request);
         Data : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      begin
         if Dasyure_HTTP_In_Helpers.Is_JSON_Content_Type
           (Dasyure_HTTP_Request.Content_Type (Request))
           and then Payload /= ""
         then
            begin
               Data := Read (Payload);
            exception
               when others =>
                  Data := Dasyure_JSON.Create_Null;
            end;
         end if;

         if Starts_With (URI, "/api/v1/media/")
           or else Starts_With (URI, "/api/v2/media/")
         then
            if not Is_Authenticated (Auth_UID) then
               return HTML_Unauthorized;
            end if;

            declare
               Prefix : constant String :=
                 (if Starts_With (URI, "/api/v1/media/")
                  then "/api/v1/media/"
                  else "/api/v2/media/");
               Media_ID : constant String :=
                 URI (URI'First + Prefix'Length .. URI'Last);
               Description : constant String :=
                 Post_Parameter (Request, Payload, Data, "description");
               User : Dasyure_Storage.User;
            begin
               if not Static_Name_OK (Media_ID) then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S404, "" & ASCII.LF, "application/json");
               end if;

               if not Dasyure_Storage.Open_User (Config, Auth_UID, User) then
                  return HTML_Unauthorized;
               end if;

               if not Write_Raw_File
                 (Static_Meta_Path (User, Media_ID), Metadata_Text (Description))
               then
                  return Dasyure_HTTP_Response.Acknowledge
                    (Dasyure_HTTP_Messages.S500, "" & ASCII.LF, "application/json");
               end if;

               return Media_Response (User, Media_ID, Description);
            end;
         elsif Starts_With (Strip_Query (URI), "/api/v1/statuses/") then
            return Status_Update_Put
              (Request, Payload, Data, URI, Config, Auth_UID);
         end if;
      end;

      return HTML_Not_Found;
   end Handle_Put;

   function Handle_Delete
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      URI : constant String := Canonical_API_URI (Request);
      Auth_UID : constant String :=
        Dasyure_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if Starts_With (URI, "/api/")
        and then Dasyure_Request_Auth.Scope_Refused
          (Request, Config, False, Strip_Query (URI))
      then
         return Outside_Scopes;
      end if;
      --  FEP-7628: a moved account is read-only.
      if Starts_With (URI, "/api/") and then Moved_To_Of (Config, Auth_UID) /= ""
      then
         return Moved_Refusal (Moved_To_Of (Config, Auth_UID));
      end if;
      if Dasyure_HTTP_Request.Content_Length (Request) > 0
        and then Dasyure_HTTP_Request.Binary_Size (Request) = 0
        and then not Dasyure_HTTP_Request.Is_Body_Uploaded (Request)
      then
         return Dasyure_HTTP_Response.Continue;
      end if;

      if Dasyure_HTTP_Request.Content_Length (Request) > 0 then
         declare
            Inbound_Check : constant Inbound_Check_Result :=
              Dasyure_HTTP_In_Boundary.Check_Request_Body
                (Request,
                 Dasyure_HTTP_In_Helpers.Mastodon_API_Request,
                 "mastoapi.delete",
                 "presentation",
                 Allow_Empty => True);
         begin
            if not Dasyure_HTTP_In_Helpers.Inbound_Accepted
              (Inbound_Check)
            then
               return HTML_Bad_Request;
            end if;
         end;
      end if;

      declare
         Payload : constant String := Request_Body (Request);
         Data : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
         JSON_Parse_Failed : Boolean := False;
      begin
         if Dasyure_HTTP_In_Helpers.Is_JSON_Content_Type
           (Dasyure_HTTP_Request.Content_Type (Request))
           and then Payload /= ""
         then
            begin
               Data := Read (Payload);
            exception
               when others =>
                  Data := Dasyure_JSON.Create_Null;
                  JSON_Parse_Failed := True;
            end;
         end if;

         if JSON_Parse_Failed then
            return HTML_Bad_Request;
         end if;

         if Starts_With (Strip_Query (URI), "/api/v1/push/subscription")
           or else Starts_With
             (Strip_Query (URI), "/api/v2/push/subscription")
         then
            return Dasyure_HTTP_Response.Build
              ("text/html; charset=utf-8", "", Dasyure_HTTP_Messages.S200);
         elsif Starts_With (Strip_Query (URI), "/api/v1/lists/") then
            return Lists_Delete
              (Request, Payload, Data, URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/conversations/") then
            if not Is_Authenticated (Auth_UID) then
               Dasyure_Log.Debug_XULF
                 (Context => "mastoapi.conversations",
                  Event   => "delete-reject",
                  Reason  => "unauthorized",
                  File    => "src/http/dasyure_mastoapi.adb",
                  Line    => 8751,
                  Site    => "xulf-b7272c25-8d71-4c15-87ff-c02bc4b3ed77",
                  Extra   => Dasyure_Log.Field ("uri", URI),
                  Required_Fields => "uri");
               return HTML_Unauthorized;
            end if;

            Dasyure_Log.Debug_XULF
              (Context => "mastoapi.conversations",
               Event   => "delete",
               Reason  => "not-persistent",
               File    => "src/http/dasyure_mastoapi.adb",
               Line    => 8762,
               Site    => "xulf-097639fe-311b-46e0-a3b4-bd62dafa262a",
               Extra   =>
                 Dasyure_Log.Field ("uid", Auth_UID)
                 & Dasyure_Log.Field ("uri", URI),
               Required_Fields => "uid,uri");
            return Dasyure_HTTP_Response.Build ("application/json", "{}");
         elsif Starts_With (Strip_Query (URI), "/api/v1/statuses/") then
            return Status_Delete (URI, Config, Auth_UID);
         elsif Starts_With (Strip_Query (URI), "/api/v1/profile/") then
            return Profile_Delete (URI, Config, Auth_UID);
         end if;
      end;

      return HTML_Not_Found;
   end Handle_Delete;

   function Handle_Patch
     (Request : Dasyure_HTTP_Request.Data;
      Config  : Dasyure_Server_Config.Server_Config)
      return Dasyure_HTTP_Response.Data
   is
      use Dasyure_JSON;
      URI : constant String := Canonical_API_URI (Request);
      Auth_UID : constant String :=
        Dasyure_Request_Auth.Authenticated_UID (Request, Config);
   begin
      if Starts_With (URI, "/api/")
        and then Dasyure_Request_Auth.Scope_Refused
          (Request, Config, False, Strip_Query (URI))
      then
         return Outside_Scopes;
      end if;
      --  FEP-7628: a moved account is read-only.
      if Starts_With (URI, "/api/") and then Moved_To_Of (Config, Auth_UID) /= ""
      then
         return Moved_Refusal (Moved_To_Of (Config, Auth_UID));
      end if;
      if Dasyure_HTTP_Request.Content_Length (Request) > 0
        and then Dasyure_HTTP_Request.Binary_Size (Request) = 0
        and then not Dasyure_HTTP_Request.Is_Body_Uploaded (Request)
      then
         return Dasyure_HTTP_Response.Continue;
      end if;

      if Dasyure_HTTP_Request.Content_Length (Request) > 0 then
         declare
            Inbound_Check : constant Inbound_Check_Result :=
              Dasyure_HTTP_In_Boundary.Check_Request_Body
                (Request,
                 Dasyure_HTTP_In_Helpers.Mastodon_API_Request,
                 "mastoapi.patch",
                 "presentation",
                 Allow_Empty => True);
         begin
            if not Dasyure_HTTP_In_Helpers.Inbound_Accepted
              (Inbound_Check)
            then
               return HTML_Bad_Request;
            end if;
         end;
      end if;

      declare
         --  AWS does not turn PATCH multipart bodies into attachments or
         --  parameters.  Keep the body for Dasyure's bounded multipart
         --  parser; image fields are range-written without String slices.
         Payload : constant String := Request_Body (Request);
         Data : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      begin
         if Dasyure_HTTP_In_Helpers.Is_JSON_Content_Type
           (Dasyure_HTTP_Request.Content_Type (Request))
           and then Payload /= ""
         then
            begin
               Data := Read (Payload);
            exception
               when others =>
                  Data := Dasyure_JSON.Create_Null;
            end;
         end if;

         if Starts_With (URI, "/api/v1/accounts/update_credentials") then
            return Update_Credentials
              (Request, Payload, Data, Config, Auth_UID);
         end if;
      end;

      return HTML_Not_Found;
   end Handle_Patch;
end Dasyure_MastoAPI;
