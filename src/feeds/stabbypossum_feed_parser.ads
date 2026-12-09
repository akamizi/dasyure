with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with System;

with Native_HTTP_Client;
with Native_XML_SAX;
with Stabbypossum_Feed_Helpers;

package Stabbypossum_Feed_Parser is
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Feed_Entry is record
      Identity : Text;
      Title    : Text;
      URL      : Text;
      Summary  : Text;
      Content  : Text;
      --  As the feed writes it (RFC 822 or RFC 3339); "" when absent.
      Published : Text;
      Language : Text;
      --  Image URLs, one per line, at most Max_Entry_Images.
      Images   : Text;
   end record;

   Max_Entry_Images : constant := 4;

   package Entry_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Feed_Entry);

   type Parsed_Feed is record
      Kind    : Stabbypossum_Feed_Helpers.Feed_Kind :=
        Stabbypossum_Feed_Helpers.Unsupported_Feed;
      Title   : Text;
      --  RSS <description>, Atom <subtitle>.
      Description : Text;
      --  The site, not the feed.
      Link    : Text;
      Image   : Text;
      Language : Text;
      Entries : Entry_Vectors.Vector;
   end record;

   --  Parse a bounded UTF-8 RSS 2.0 or Atom document. External entities and
   --  all DTDs are rejected; linked article pages are never fetched here.
   procedure Parse
     (XML     : String;
      Result  : out Parsed_Feed;
      Success : out Boolean;
      Error   : out Text);

   --  Parse directly from an HTTP response body stream and stop after
   --  Max_Entries complete entries. This is the feed-worker entry point: a
   --  large RSS tail is never materialized and need not be transferred
   --  after the newest entries have been read.
   procedure Parse_Stream
     (Connection  : in out Native_HTTP_Client.Stream;
      Max_Entries : Positive;
      Result      : out Parsed_Feed;
      Success    : out Boolean;
      Error      : out Text);

private
   type Field_Kind is
     (No_Field, Feed_Title_Field, Feed_Description_Field, Feed_Link_Field,
      Feed_Image_Field, Feed_Language_Field,
      Entry_ID_Field, Entry_Title_Field,
      Entry_URL_Field, Entry_Summary_Field, Entry_Content_Field,
      Entry_Date_Field, Entry_Language_Field);

   type Stop_Reason is (No_Reason, Size_Rejected, DTD_Rejected, Snapshot_Complete);

   type Feed_Reader is new Native_XML_SAX.SAX_Handler with record
      Result        : Parsed_Feed;
      Depth         : Natural := 0;
      Entry_Depth   : Natural := 0;
      Field_Depth   : Natural := 0;
      Field         : Field_Kind := No_Field;
      Buffer        : Text;
      Current       : Feed_Entry;
      Root_Seen     : Boolean := False;
      RSS_Version_2 : Boolean := False;
      --  0: every entry, up to Max_Snapshot_Entries.
      Max_Entries   : Natural := 0;
      --  Depth of the channel's <image>, 0 outside it.
      Image_Depth   : Natural := 0;
      Image_Count   : Natural := 0;
      Consumed_Bytes : Natural := 0;
      Why_Stopped   : Stop_Reason := No_Reason;
   end record;

   overriding procedure Start_Element
     (Handler : in out Feed_Reader;
      Name    : String;
      Atts    : System.Address);

   overriding procedure Characters
     (Handler : in out Feed_Reader;
      Ch      : String);

   overriding procedure Ignorable_Whitespace
     (Handler : in out Feed_Reader;
      Ch      : String);

   overriding procedure Processing_Instruction
     (Handler : in out Feed_Reader;
      Target  : String;
      Data    : String);

   overriding procedure Comment
     (Handler : in out Feed_Reader;
      Ch      : String);

   overriding procedure End_Element
     (Handler : in out Feed_Reader;
      Name    : String);

   overriding procedure Start_DTD
     (Handler     : in out Feed_Reader;
      Name        : String;
      External_ID : String;
      System_ID   : String);
end Stabbypossum_Feed_Parser;
