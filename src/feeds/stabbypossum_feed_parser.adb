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
            | Entry_URL_Field =>
            return Stabbypossum_Feed_Helpers.Max_Title_Bytes;
         when Entry_Summary_Field =>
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
         Handler.Field := No_Field;
         return;
      end if;

      if Handler.Entry_Depth = 0 then
         if Lower_Name = "title"
           and then Handler.Result.Title = Null_Unbounded_String
         then
            Begin_Field (Handler, Feed_Title_Field);
         end if;
         return;
      end if;

      if Handler.Field /= No_Field then
         Append_Bounded (Handler.Buffer, " ", Field_Limit (Handler.Field));
         return;
      end if;

      if Handler.Depth /= Handler.Entry_Depth + 1 then
         return;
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
        Trimmed (Stabbypossum_Escaping_Helpers.Strip_HTML (Raw));
   begin
      case Handler.Field is
         when Feed_Title_Field =>
            Handler.Result.Title := To_Unbounded_String (Clean);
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

         if Handler.First_Only then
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

      Native_XML_SAX.Destroy (Reader);
   exception
      when others =>
         Native_XML_SAX.Destroy (Reader);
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

   procedure Parse_First
     (Connection : in out Native_HTTP_Client.Stream;
      Result     : out Parsed_Feed;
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
      Reader.First_Only := True;
      Parse_Chunks (Reader, Next_Chunk'Access, Result, Success, Error);
   end Parse_First;
end Stabbypossum_Feed_Parser;
