with Ada.Strings.Unbounded;

package Stabbypossum_HTTP_Signature_Boundary is
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Legacy_Signature_Parameters is record
      Key_ID    : Text;
      Algorithm : Text;
      Headers   : Text;
      Signature : Text;
      Created   : Text;
      Expires   : Text;
   end record;

   type Legacy_Parse_Status is
     (Legacy_Parse_OK,
      Legacy_Parse_Empty,
      Legacy_Parse_Malformed,
      Legacy_Parse_Duplicate,
      Legacy_Parse_Too_Large);

   Max_Legacy_Header_Length : constant := 65_536;
   Max_Legacy_Parameter_Length : constant := 16_384;

   procedure Parse_Legacy
     (Header : String;
      Value  : out Legacy_Signature_Parameters;
      Status : out Legacy_Parse_Status);

   --  Extract and parse the draft-Cavage Authorization form. Found is false
   --  for other Authorization schemes; malformed Signature forms are found
   --  and return their precise parse status.
   procedure Parse_Legacy_Authorization
     (Header : String;
      Value  : out Legacy_Signature_Parameters;
      Found  : out Boolean;
      Status : out Legacy_Parse_Status);
end Stabbypossum_HTTP_Signature_Boundary;
