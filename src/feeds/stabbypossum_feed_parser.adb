with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Streams;

with Stabbypossum_Byte_Strings;
with Stabbypossum_Escaping_Helpers;
with Stabbypossum_HTTP_Out_Helpers;

package body Stabbypossum_Feed_Parser is
   use type Stabbypossum_Feed_Helpers.Feed_Kind;

   function Lower (Value : String) return String is
     (Ada.Characters.Handling.To_Lower (Value));

   function Trimmed (Value : String) return String is
     (Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both));

   function Attribute
     (Atts : System.Address;
      Name : String) return String
   is (Native_XML_SAX.Attribute_Value (Atts, Name));

   procedure Account
     (Handler : in out Feed_Reader;
      Amount  : Natural)
   is
      Limit : constant Natural :=
        Stabbypossum_HTTP_Out_Helpers.Max_RSS_Body_Length;
   begin
      if Handler.Why_Stopped /= No_Reason then
         return;
      elsif Amount > Limit - Handler.Consumed_Bytes then
         Handler.Why_Stopped := Size_Rejected;
         Native_XML_SAX.Stop (Handler);
      else
         Handler.Consumed_Bytes := Handler.Consumed_Bytes + Amount;
      end if;
   end Account;

   procedure Append_Bounded
     (Target : in out Text;
      Value  : String;
      Limit  : Positive)
   is
      Remaining : constant Natural :=
        (if Length (Target) >= Limit then 0 else Limit - Length (Target));
   begin
      if Remaining = 0 or else Value = "" then
         return;
      elsif Value'Length <= Remaining then
         Append (Target, Value);
      else
         Append (Target, Value (Value'First .. Value'First + Remaining - 1));
      end if;
   end Append_Bounded;

   function Field_Limit (Field : Field_Kind) return Positive is
   begin
      case Field is
         when Feed_Title_Field | Entry_ID_Field | Entry_Title_Field
            | Entry_URL_Field | Feed_Link_Field | Feed_Image_Field
            | Feed_Language_Field | Entry_Date_Field | Entry_Language_Field =>
            return Stabbypossum_Feed_Helpers.Max_Title_Bytes;
         when Entry_Summary_Field | Feed_Description_Field =>
            return Stabbypossum_Feed_Helpers.Max_Subtitle_Bytes;
         when Entry_Content_Field =>
            return Stabbypossum_Feed_Helpers.Max_Entry_Content_Bytes;
         when No_Field =>
            return 1;
      end case;
   end Field_Limit;

   procedure Begin_Field
     (Handler : in out Feed_Reader;
      Field   : Field_Kind)
   is
   begin
      Handler.Field := Field;
      Handler.Field_Depth := Handler.Depth;
      Handler.Buffer := Null_Unbounded_String;
   end Begin_Field;

   --  An image of the entry, when Atts say it is one.
   procedure Add_Image
     (Handler : in out Feed_Reader;
      Atts    : System.Address;
      Always  : Boolean)
   is
      URL    : constant String := Trimmed (Attribute (Atts, "url"));
      Kind   : constant String := Lower (Trimmed (Attribute (Atts, "type")));
      Medium : constant String := Lower (Trimmed (Attribute (Atts, "medium")));
   begin
      if URL = ""
        or else Handler.Image_Count >= Max_Entry_Images
        or else not (Always
                     or else Medium = "image"
                     or else (Kind'Length > 6
                              and then Kind (Kind'First .. Kind'First + 5)
                                = "image/"))
        or else Ada.Strings.Fixed.Index
          (To_String (Handler.Current.Images), URL) /= 0
      then
         return;
      end if;
      if Handler.Image_Count > 0 then
         Append (Handler.Current.Images, ASCII.LF);
      end if;
      Append (Handler.Current.Images, URL);
      Handler.Image_Count := Handler.Image_Count + 1;
   end Add_Image;

   overriding procedure Start_Element
     (Handler : in out Feed_Reader;
      Name    : String;
      Atts    : System.Address)
   is
      Lower_Name : constant String := Lower (Name);
   begin
      Account (Handler, Name'Length);
      Account (Handler, Native_XML_SAX.Attributes_Total_Bytes (Atts));
      if Handler.Why_Stopped /= No_Reason then
         return;
      end if;
      Handler.Depth := Handler.Depth + 1;

      if not Handler.Root_Seen then
         Handler.Root_Seen := True;
         if Lower_Name = "rss" then
            Handler.Result.Kind := Stabbypossum_Feed_Helpers.RSS_2_0_Feed;
            declare
               Version : constant String := Trimmed (Attribute (Atts, "version"));
            begin
               Handler.RSS_Version_2 :=
                 Version = "2" or else
                 (Version'Length >= 2
                  and then Version (Version'First .. Version'First + 1) = "2.");
            end;
         elsif Lower_Name = "feed" then
            Handler.Result.Kind := Stabbypossum_Feed_Helpers.Atom_Feed;
            Handler.Result.Language :=
              To_Unbounded_String (Lower (Trimmed (Attribute (Atts, "xml:lang"))));
         end if;
         return;
      end if;

      if Handler.Entry_Depth = 0
        and then
          ((Handler.Result.Kind = Stabbypossum_Feed_Helpers.RSS_2_0_Feed
            and then Lower_Name = "item")
           or else
             (Handler.Result.Kind = Stabbypossum_Feed_Helpers.Atom_Feed
              and then Lower_Name = "entry"))
      then
         Handler.Entry_Depth := Handler.Depth;
         Handler.Current := (others => Null_Unbounded_String);
         Handler.Current.Language :=
           To_Unbounded_String (Lower (Trimmed (Attribute (Atts, "xml:lang"))));
         Handler.Image_Count := 0;
         Handler.Field := No_Field;
         return;
      end if;

      if Handler.Entry_Depth = 0 then
         if Handler.Field /= No_Field then
            return;
         elsif Lower_Name = "image" and then Handler.Image_Depth = 0 then
            Handler.Image_Depth := Handler.Depth;
         elsif Handler.Image_Depth /= 0 then
            if Lower_Name = "url"
              and then Handler.Result.Image = Null_Unbounded_String
            then
               Begin_Field (Handler, Feed_Image_Field);
            end if;
         elsif Lower_Name = "title"
           and then Handler.Result.Title = Null_Unbounded_String
         then
            Begin_Field (Handler, Feed_Title_Field);
         elsif (Lower_Name = "description" or else Lower_Name = "subtitle")
           and then Handler.Result.Description = Null_Unbounded_String
         then
            Begin_Field (Handler, Feed_Description_Field);
         elsif (Lower_Name = "language" or else Lower_Name = "dc:language")
           and then Handler.Result.Language = Null_Unbounded_String
         then
            Begin_Field (Handler, Feed_Language_Field);
         elsif Lower_Name = "logo"
           or else (Lower_Name = "icon"
                    and then Handler.Result.Image = Null_Unbounded_String)
         then
            Begin_Field (Handler, Feed_Image_Field);
         elsif Lower_Name = "itunes:image"
           and then Handler.Result.Image = Null_Unbounded_String
         then
            Handler.Result.Image :=
              To_Unbounded_String (Trimmed (Attribute (Atts, "href")));
         elsif Lower_Name = "link"
           and then Handler.Result.Link = Null_Unbounded_String
         then
            if Handler.Result.Kind = Stabbypossum_Feed_Helpers.Atom_Feed then
               declare
                  Rel : constant String :=
                    Lower (Trimmed (Attribute (Atts, "rel")));
               begin
                  if Rel = "" or else Rel = "alternate" then
                     Handler.Result.Link :=
                       To_Unbounded_String (Trimmed (Attribute (Atts, "href")));
                  end if;
               end;
            else
               Begin_Field (Handler, Feed_Link_Field);
            end if;
         end if;
         return;
      end if;

      if Handler.Field /= No_Field then
         Append_Bounded (Handler.Buffer, " ", Field_Limit (Handler.Field));
         return;
      end if;

      --  Images may sit deeper, in a media:group.
      if Lower_Name = "media:thumbnail" then
         Add_Image (Handler, Atts, Always => True);
         return;
      elsif Lower_Name = "enclosure" or else Lower_Name = "media:content" then
         Add_Image (Handler, Atts, Always => False);
         return;
      end if;

      if Handler.Depth /= Handler.Entry_Depth + 1 then
         return;
      elsif Lower_Name = "pubdate"
        or else Lower_Name = "published"
        or else Lower_Name = "dc:date"
        or else (Lower_Name = "updated"
                 and then Handler.Current.Published = Null_Unbounded_String)
      then
         Begin_Field (Handler, Entry_Date_Field);
      elsif Lower_Name = "dc:language" or else Lower_Name = "language" then
         Begin_Field (Handler, Entry_Language_Field);
      elsif Lower_Name = "title" then
         Begin_Field (Handler, Entry_Title_Field);
      elsif Lower_Name = "guid"
        or else
          (Handler.Result.Kind = Stabbypossum_Feed_Helpers.Atom_Feed
           and then Lower_Name = "id")
      then
         Begin_Field (Handler, Entry_ID_Field);
      elsif Lower_Name = "description" or else Lower_Name = "summary" then
         Begin_Field (Handler, Entry_Summary_Field);
      elsif (Handler.Result.Kind = Stabbypossum_Feed_Helpers.Atom_Feed
             and then Lower_Name = "content")
        or else Lower_Name = "content:encoded"
        or else
          (Handler.Result.Kind = Stabbypossum_Feed_Helpers.RSS_2_0_Feed
           and then Lower_Name = "encoded")
      then
         Begin_Field (Handler, Entry_Content_Field);
      elsif Lower_Name = "link" then
         if Handler.Result.Kind = Stabbypossum_Feed_Helpers.Atom_Feed then
            declare
               Href : constant String := Trimmed (Attribute (Atts, "href"));
               Rel  : constant String := Lower (Trimmed (Attribute (Atts, "rel")));
            begin
               if Href /= ""
                 and then (Rel = "" or else Rel = "alternate")
                 and then Handler.Current.URL = Null_Unbounded_String
               then
                  Handler.Current.URL := To_Unbounded_String (Href);
               end if;
            end;
         else
            Begin_Field (Handler, Entry_URL_Field);
         end if;
      end if;
   end Start_Element;

   overriding procedure Characters
     (Handler : in out Feed_Reader;
      Ch      : String)
   is
   begin
      Account (Handler, Ch'Length);
      if Handler.Why_Stopped = No_Reason and then Handler.Field /= No_Field
      then
         Append_Bounded (Handler.Buffer, Ch, Field_Limit (Handler.Field));
      end if;
   end Characters;

   overriding procedure Ignorable_Whitespace
     (Handler : in out Feed_Reader;
      Ch      : String)
   is
   begin
      Account (Handler, Ch'Length);
   end Ignorable_Whitespace;

   overriding procedure Processing_Instruction
     (Handler : in out Feed_Reader;
      Target  : String;
      Data    : String)
   is
   begin
      Account (Handler, Target'Length);
      Account (Handler, Data'Length);
   end Processing_Instruction;

   overriding procedure Comment
     (Handler : in out Feed_Reader;
      Ch      : String)
   is
   begin
      Account (Handler, Ch'Length);
   end Comment;

   procedure Finish_Field (Handler : in out Feed_Reader) is
      Raw   : constant String := Trimmed (To_String (Handler.Buffer));
      Clean : constant String :=
        Trimmed
          (Stabbypossum_Escaping_Helpers.Decode_HTML_Entities
             (Stabbypossum_Escaping_Helpers.Strip_HTML (Raw)));
   begin
      case Handler.Field is
         when Feed_Title_Field =>
            Handler.Result.Title := To_Unbounded_String (Clean);
         when Feed_Description_Field =>
            Handler.Result.Description := To_Unbounded_String (Clean);
         when Feed_Link_Field =>
            Handler.Result.Link := To_Unbounded_String (Raw);
         when Feed_Image_Field =>
            Handler.Result.Image := To_Unbounded_String (Raw);
         when Feed_Language_Field =>
            Handler.Result.Language := To_Unbounded_String (Lower (Raw));
         when Entry_Date_Field =>
            Handler.Current.Published := To_Unbounded_String (Raw);
         when Entry_Language_Field =>
            Handler.Current.Language := To_Unbounded_String (Lower (Raw));
         when Entry_ID_Field =>
            Handler.Current.Identity := To_Unbounded_String (Raw);
         when Entry_Title_Field =>
            Handler.Current.Title := To_Unbounded_String (Clean);
         when Entry_URL_Field =>
            Handler.Current.URL := To_Unbounded_String (Raw);
         when Entry_Summary_Field =>
            Handler.Current.Summary := To_Unbounded_String (Clean);
         when Entry_Content_Field =>
            Handler.Current.Content := To_Unbounded_String (Clean);
         when No_Field =>
            null;
      end case;

      Handler.Field := No_Field;
      Handler.Field_Depth := 0;
      Handler.Buffer := Null_Unbounded_String;
   end Finish_Field;

   overriding procedure End_Element
     (Handler : in out Feed_Reader;
      Name    : String)
   is
   begin
      Account (Handler, Name'Length);
      if Handler.Why_Stopped /= No_Reason then
         return;
      end if;

      if Handler.Image_Depth /= 0 and then Handler.Depth = Handler.Image_Depth
      then
         Handler.Image_Depth := 0;
      end if;

      if Handler.Field /= No_Field
        and then Handler.Depth = Handler.Field_Depth
      then
         Finish_Field (Handler);
      end if;

      if Handler.Entry_Depth /= 0
        and then Handler.Depth = Handler.Entry_Depth
      then
         if Handler.Current.Identity = Null_Unbounded_String then
            Handler.Current.Identity := Handler.Current.URL;
         end if;

         if Natural (Handler.Result.Entries.Length)
           < Stabbypossum_Feed_Helpers.Max_Snapshot_Entries
         then
            Handler.Result.Entries.Append (Handler.Current);
         end if;

         if Handler.Max_Entries > 0
           and then Natural (Handler.Result.Entries.Length)
             >= Handler.Max_Entries
         then
            Handler.Why_Stopped := Snapshot_Complete;
            Native_XML_SAX.Stop (Handler);
            return;
         end if;

         Handler.Current := (others => Null_Unbounded_String);
         Handler.Entry_Depth := 0;
         Handler.Field := No_Field;
      end if;

      if Handler.Depth > 0 then
         Handler.Depth := Handler.Depth - 1;
      end if;
   end End_Element;

   overriding procedure Start_DTD
     (Handler     : in out Feed_Reader;
      Name        : String;
      External_ID : String;
      System_ID   : String)
   is
      pragma Unreferenced (Name, External_ID, System_ID);
   begin
      if Handler.Why_Stopped = No_Reason then
         Handler.Why_Stopped := DTD_Rejected;
         Native_XML_SAX.Stop (Handler);
      end if;
   end Start_DTD;

   procedure Parse_Chunks
     (Reader     : in out Feed_Reader;
      Next_Chunk : access procedure
        (Buffer : out String; Last : out Natural; Done : out Boolean);
      Result     : out Parsed_Feed;
      Success    : out Boolean;
      Error      : out Text)
   is
      Buffer : String (1 .. 8_192);
      Last   : Natural;
      Done   : Boolean;
      Continue_Feeding : Boolean := True;
   begin
      Result := (others => <>);
      Success := False;
      Error := Null_Unbounded_String;

      if not Native_XML_SAX.Create (Reader) then
         Error := To_Unbounded_String ("feed-xml-invalid");
         return;
      end if;

      while Continue_Feeding loop
         Next_Chunk (Buffer, Last, Done);
         if Last < Buffer'First then
            Continue_Feeding :=
              Native_XML_SAX.Feed (Reader, "", True);
            exit;
         end if;

         Continue_Feeding :=
           Native_XML_SAX.Feed (Reader, Buffer (1 .. Last), Done);
         exit when Done or else not Continue_Feeding;
      end loop;

      case Reader.Why_Stopped is
         when Size_Rejected =>
            Error := To_Unbounded_String ("feed-size-rejected");
         when DTD_Rejected =>
            Error := To_Unbounded_String ("feed-dtd-rejected");
         when Snapshot_Complete | No_Reason =>
            if not Native_XML_SAX.Well_Formed (Reader) then
               Error := To_Unbounded_String ("feed-xml-invalid");
            elsif Reader.Result.Kind = Stabbypossum_Feed_Helpers.Unsupported_Feed
            then
               Error := To_Unbounded_String ("unsupported-feed-format");
            elsif Reader.Result.Kind = Stabbypossum_Feed_Helpers.RSS_2_0_Feed
              and then not Reader.RSS_Version_2
            then
               Error := To_Unbounded_String ("unsupported-rss-version");
            elsif Reader.Result.Entries.Is_Empty then
               Error := To_Unbounded_String ("feed-has-no-entries");
            else
               Result := Reader.Result;
               Success := True;
            end if;
      end case;
   exception
      when others =>
         Error := To_Unbounded_String ("feed-xml-invalid");
   end Parse_Chunks;

   procedure Parse
     (XML     : String;
      Result  : out Parsed_Feed;
      Success : out Boolean;
      Error   : out Text)
   is
      Reader   : Feed_Reader;
      Position : Positive := XML'First;

      procedure Next_Chunk
        (Buffer : out String; Last : out Natural; Done : out Boolean)
      is
      begin
         if Position > XML'Last then
            Last := Buffer'First - 1;
            Done := True;
            return;
         end if;
         Last := Natural'Min (Buffer'Last, Buffer'First + (XML'Last - Position));
         Buffer (Buffer'First .. Last) :=
           XML (Position .. Position + (Last - Buffer'First));
         Position := Position + (Last - Buffer'First + 1);
         Done := Position > XML'Last;
      end Next_Chunk;
   begin
      Result := (others => <>);
      Success := False;
      Error := Null_Unbounded_String;

      if XML = ""
        or else XML'Length > Stabbypossum_HTTP_Out_Helpers.Max_RSS_Body_Length
      then
         Error := To_Unbounded_String ("feed-size-rejected");
         return;
      end if;

      Parse_Chunks (Reader, Next_Chunk'Access, Result, Success, Error);
   end Parse;

   procedure Parse_Stream
     (Connection  : in out Native_HTTP_Client.Stream;
      Max_Entries : Positive;
      Result      : out Parsed_Feed;
      Success    : out Boolean;
      Error      : out Text)
   is
      Reader : Feed_Reader;

      procedure Next_Chunk
        (Buffer : out String; Last : out Natural; Done : out Boolean)
      is
         use Ada.Streams;
         Raw  : Stream_Element_Array (1 .. Stream_Element_Offset (Buffer'Length));
         Raw_Last : Stream_Element_Offset;
      begin
         Native_HTTP_Client.Read_Some (Connection, Raw, Raw_Last);
         if Raw_Last < Raw'First then
            Last := Buffer'First - 1;
            Done := True;
            return;
         end if;
         declare
            Text_Chunk : constant String :=
              Stabbypossum_Byte_Strings.To_String (Raw (Raw'First .. Raw_Last));
         begin
            Last := Buffer'First + Text_Chunk'Length - 1;
            Buffer (Buffer'First .. Last) := Text_Chunk;
         end;
         Done := False;
      end Next_Chunk;
   begin
      Reader.Max_Entries := Max_Entries;
      Parse_Chunks (Reader, Next_Chunk'Access, Result, Success, Error);
   end Parse_Stream;
end Stabbypossum_Feed_Parser;
